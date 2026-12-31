part of 'stream_publisher.dart';

/// Why a viewer's screen-share negotiation ended without a connected peer.
enum _ViewerFailureReason {
  /// No Answer (or no usable Answer) arrived before `defaultStreamNegotiationTimeout`.
  answerTimeout,

  /// Applying the viewer's Answer or its ICE candidates failed.
  answerRejected,

  /// The peer connection reported `failed`/`closed` before media flowed.
  connectionFailed,
}

class _ViewerPeerSession {
  _ViewerPeerSession({required this.viewerClid, required this.peerGeneration});

  final int viewerClid;
  final int peerGeneration;
  RTCPeerConnection? peer;
  bool remoteDescriptionSet = false;
  bool failureReported = false;
  final List<RTCIceCandidate> pendingLocalCandidates = [];
  final List<RTCIceCandidate> pendingRemoteCandidates = [];

  /// Serializes Answer/ICE handling so a candidate can never be added before the
  /// Answer that established the remote description.
  Future<void> signalingTail = Future<void>.value();
  Timer? negotiationTimer;
  Timer? diagnosticsTimer;
  Stopwatch? diagnosticsClock;
  WebRtcDiagnosticsSample? diagnosticsSample;
}

/// Records a benign, intentionally ignored publisher failure at debug level.

mixin _StreamPublisherPeersMixin on _StreamPublisherControllerBase {
  ///   calls `setLocalDescription`, and sends via FFI `respondStreamJoinRequest`.
  Future<void> handleViewerJoinRequested({
    required String streamId,
    required int viewerClid,
  }) async {
    final localStream = _localStream;
    if (!state.isActive || localStream == null) return;
    if (state.streamId != null && state.streamId != streamId) return;

    final videoTracks = localStream.getVideoTracks();
    if (videoTracks.isEmpty) return;

    final coreSession = ref.read(coreSessionProvider);
    final currentGeneration = _generation;

    logInfo(
      'Received join request for viewer $viewerClid (streamId=$streamId)',
      target: 'stream',
    );

    // If this viewer already had an existing session, clean it up before
    // re-negotiating so they don't consume two slots.
    if (_viewerSessions.containsKey(viewerClid)) {
      await _closeViewerSession(viewerClid);
      if (!_isCurrentGeneration(currentGeneration) ||
          !state.isActive ||
          _localStream == null) {
        return;
      }
    }

    final peerGeneration = ++_peerGenerationCounter;
    final viewerSession = _ViewerPeerSession(
      viewerClid: viewerClid,
      peerGeneration: peerGeneration,
    );
    _viewerSessions[viewerClid] = viewerSession;
    _syncViewerIds();

    final bindings = ref.read(webRtcBindingsProvider);
    final prefs = ref.read(preferencesProvider);
    final preferredCodec =
        prefs.screenShareCodec == ScreenShareCodecPreference.h264
        ? 'H264'
        : 'VP8';
    final preferredMime =
        prefs.screenShareCodec == ScreenShareCodecPreference.h264
        ? 'video/h264'
        : 'video/vp8';

    try {
      final peer = await bindings.createPeer({
        'iceServers': defaultStreamIceServers,
        'sdpSemantics': 'unified-plan',
      });
      viewerSession.peer = peer;
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        await _safeDisposePeer(peer);
        return;
      }

      // 1. Strict MID order: add video transceiver FIRST (MID 0, SendOnly).
      // Setting SendOnly in addTransceiver avoids calling setDirection before
      // negotiation (where Darwin maps blank MIDs to index 0).
      final videoTrack = videoTracks.first;
      final videoTransceiver = await peer.addTransceiver(
        track: videoTrack,
        init: RTCRtpTransceiverInit(
          direction: TransceiverDirection.SendOnly,
          streams: [localStream],
        ),
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // 2. Add audio track or trackless SendOnly audio transceiver SECOND (MID 1).
      // Never omit m=audio or TS6 official clients will reject the Offer.
      final audioTracks = localStream.getAudioTracks();
      if (state.hasAudio && !state.isAudioEnded && audioTracks.isNotEmpty) {
        await peer.addTransceiver(
          track: audioTracks.first,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: [localStream],
          ),
        );
      } else {
        await peer.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendOnly),
        );
      }
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // Configure preferred video codecs directly on the video transceiver.
      final videoCapabilities = await bindings.getVideoSenderCapabilities();
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }
      await _preferPrimaryVideoCodecs(
        capabilities: videoCapabilities,
        transceiver: videoTransceiver,
        preferredMimeType: preferredMime,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      // Configure video RtpSender degradationPreference & encoding limits.
      await _configureVideoSenderParameters(
        videoSender: videoTransceiver.sender,
        resolution: state.resolution,
        frameRate: state.frameRate,
        degradationPreference: prefs.screenShareDegradation,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      peer.onIceCandidate = (candidate) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        final candidateSdp = candidate.candidate;
        if (candidateSdp == null || candidateSdp.isEmpty) return;
        // Trickle candidates only after the viewer's Answer established the remote
        // description; the official client otherwise receives a burst of signals
        // before it has a peer to apply them to.
        if (!viewerSession.remoteDescriptionSet) {
          viewerSession.pendingLocalCandidates.add(candidate);
          return;
        }
        unawaited(
          _sendLocalViewerCandidate(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
            candidate: candidate,
          ),
        );
      };

      peer.onConnectionState = (connectionState) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        if (kDebugMode) {
          logDebug(
            'viewer $viewerClid connection state: $connectionState',
            target: 'stream',
          );
        }
        if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _clearViewerNegotiationTimer(viewerSession);
        } else if (connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          unawaited(
            _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.connectionFailed,
            ),
          );
        }
      };

      peer.onIceConnectionState = (iceState) {
        if (!_isViewerSessionValid(
          currentGeneration,
          viewerClid,
          peerGeneration,
        )) {
          return;
        }
        if (kDebugMode) {
          logDebug('viewer $viewerClid ICE state: $iceState', target: 'stream');
        }
        if (iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _clearViewerNegotiationTimer(viewerSession);
          _schedulePublisherDiagnostics(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
          );
        } else if (iceState ==
                RTCIceConnectionState.RTCIceConnectionStateFailed ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateClosed) {
          unawaited(
            _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.connectionFailed,
            ),
          );
        }
      };

      _armViewerNegotiationTimer(
        currentGeneration: currentGeneration,
        viewerSession: viewerSession,
      );

      // Never ask libwebrtc to "receive" audio/video implicitly: flutter_webrtc's
      // default SDP constraints add a recvonly audio and a recvonly video section,
      // so the offer would carry four m-lines. The TS6 client expects exactly the
      // two transceivers the publisher created (video, then audio) and does not
      // answer the four-section offer.
      final rawOffer = await peer.createOffer(<String, dynamic>{
        'mandatory': <String, dynamic>{},
        'optional': <dynamic>[],
      });
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      final rawSdp = rawOffer.sdp ?? '';
      // Keep libwebrtc's own offer intact when it fits the command budget,
      // fixing trackless a=inactive -> a=sendonly (required by TS6) and
      // enabling stereo Opus parameters when audio is active.
      var candidateSdp = ensureAudioDirectionInSdp(rawSdp, 'sendonly');
      if (_enableStereoOpus && state.hasAudio && !state.isAudioEnded) {
        candidateSdp = enableStereoOpusInSdp(candidateSdp);
      }
      var appliedSdp = streamOfferFitsCommand(sdp: candidateSdp)
          ? candidateSdp
          : normalizeSdpForTs6(
              candidateSdp,
              preferredVideoCodec: preferredCodec,
              fallbackAudioDirection: 'sendonly',
            );
      try {
        await peer.setLocalDescription(
          RTCSessionDescription(appliedSdp, rawOffer.type ?? 'offer'),
        );
      } catch (e) {
        logWarn(
          'setLocalDescription with the rewritten offer failed, falling back to raw offer',
          target: 'stream',
          error: e,
        );
        await peer.setLocalDescription(rawOffer);
        appliedSdp = rawSdp;
      }
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }

      logInfo(
        'Sending respondjoinstreamrequest for viewer $viewerClid '
        '(offer_sdp_len=${appliedSdp.length}, raw_len=${rawSdp.length})',
        target: 'stream',
      );

      await coreSession.respondStreamJoinRequest(
        viewerClid: viewerClid,
        accept: true,
        offerSdp: appliedSdp,
      );
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        return;
      }
    } catch (e, st) {
      logError(
        'Error negotiating stream with viewer $viewerClid',
        target: 'stream',
        error: e,
        stackTrace: st,
      );
      if (_isViewerSessionValid(
        currentGeneration,
        viewerClid,
        peerGeneration,
      )) {
        await _failViewerSession(
          viewerClid,
          reason: _ViewerFailureReason.answerRejected,
        );
      }
    }
  }

  /// Handles `CoreEvent_PublisherSignalReceived` (viewer Answer or ICE candidate).
  Future<void> handlePublisherSignal({
    required String streamId,
    required int viewerClid,
    required PublisherSignal signal,
  }) async {
    if (!state.isActive) return;
    if (state.streamId != null && state.streamId != streamId) return;

    final viewerSession = _viewerSessions[viewerClid];
    if (viewerSession == null) return;

    // Signals arrive from the actor as separate unawaited calls. Chain them per
    // viewer so the Answer always establishes the remote description before its
    // ICE candidates are added, regardless of event ordering.
    final previous = viewerSession.signalingTail;
    final done = Completer<void>();
    viewerSession.signalingTail = done.future;
    try {
      await previous;
      if (!_isViewerSessionValid(
        _generation,
        viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      try {
        await _applyPublisherSignal(
          viewerSession: viewerSession,
          signal: signal,
        );
      } catch (e, st) {
        // Signaling is delivered fire-and-forget; never let one bad payload
        // surface as an unhandled async error.
        logWarn(
          'Failed to apply signal for viewer $viewerClid',
          target: 'stream',
          error: e,
          stackTrace: st,
        );
      }
    } finally {
      done.complete();
    }
  }

  Future<void> _applyPublisherSignal({
    required _ViewerPeerSession viewerSession,
    required PublisherSignal signal,
  }) async {
    final viewerClid = viewerSession.viewerClid;
    final currentGeneration = _generation;
    final peerGeneration = viewerSession.peerGeneration;

    switch (signal) {
      case PublisherSignal_Answer(:final sdp):
        if (sdp.trim().isEmpty) {
          logWarn(
            'Ignoring empty Answer for viewer $viewerClid',
            target: 'stream',
          );
          return;
        }
        if (viewerSession.remoteDescriptionSet) {
          logWarn(
            'Ignoring duplicate Answer for viewer $viewerClid',
            target: 'stream',
          );
          return;
        }
        final peer = viewerSession.peer;
        if (peer == null) return;
        logInfo(
          'Received Answer for viewer $viewerClid (sdp_len=${sdp.length})',
          target: 'stream',
        );
        try {
          // Pass the answer SDP directly without normalization; normalizing or
          // altering an answer SDP violates RFC 3264 / JSEP and corrupts payload
          // type mappings.
          await peer.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          viewerSession.remoteDescriptionSet = true;
          await _flushPendingViewerCandidates(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
          );
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          // Safely reapply video sender parameters after answer negotiation.
          await _reapplyViewerVideoSenderParameters(
            generation: currentGeneration,
            viewerSession: viewerSession,
          );
          if (!_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            return;
          }
          // Flush local candidates asynchronously so slow server command round-trips
          // do not block incoming remote ICE candidates on `signalingTail`.
          unawaited(
            _flushPendingLocalViewerCandidates(
              currentGeneration: currentGeneration,
              viewerSession: viewerSession,
            ),
          );
        } catch (e, st) {
          logError(
            'Failed to set remote answer for viewer $viewerClid',
            target: 'stream',
            error: e,
            stackTrace: st,
          );
          if (_isViewerSessionValid(
            currentGeneration,
            viewerClid,
            peerGeneration,
          )) {
            await _failViewerSession(
              viewerClid,
              reason: _ViewerFailureReason.answerRejected,
            );
          }
        }
      case PublisherSignal_IceCandidate(:final sdp, :final mid, :final mLine):
        if (sdp.trim().isEmpty) return;
        logInfo(
          'Received iceCandidate for viewer $viewerClid '
          '(mid=${mid ?? '-'}, mLine=${mLine ?? '-'})',
          target: 'stream',
        );
        final candidate = RTCIceCandidate(sdp, mid, mLine);
        final peer = viewerSession.peer;
        if (peer == null || !viewerSession.remoteDescriptionSet) {
          viewerSession.pendingRemoteCandidates.add(candidate);
          return;
        }
        try {
          await peer.addCandidate(candidate);
        } catch (e) {
          logWarn(
            'Failed to apply remote iceCandidate for viewer $viewerClid',
            target: 'stream',
            error: e,
          );
        }
    }
  }

  /// Handles `CoreEvent_StreamViewerLeft` by closing only that viewer's peer.
  Future<void> handleViewerLeft({
    required String streamId,
    required int viewerClid,
  }) async {
    if (state.streamId != null && state.streamId != streamId) return;
    await _closeViewerSession(viewerClid);
  }

  bool _isViewerSessionValid(
    int generation,
    int viewerClid,
    int peerGeneration,
  ) {
    if (_generation != generation) return false;
    final current = _viewerSessions[viewerClid];
    return current != null && current.peerGeneration == peerGeneration;
  }

  /// Restricts the publisher's offer to H.264 and VP8 with the configured codec
  /// ordered first. libwebrtc then writes the offer itself, so no SDP rewriting
  /// is needed to stay inside the command line limit.
  Future<void> _preferPrimaryVideoCodecs({
    required RTCRtpCapabilities? capabilities,
    required RTCRtpTransceiver transceiver,
    required String preferredMimeType,
  }) async {
    await preferVideoCodecOnTransceiver(
      capabilities: capabilities,
      transceiver: transceiver,
      preferredMimeType: preferredMimeType,
      onError: (e) =>
          logWarn('setCodecPreferences failed', target: 'stream', error: e),
    );
  }

  Future<void> _reapplyAllViewerVideoSenderParameters(int generation) async {
    if (!_isCurrentGeneration(generation) || !state.isActive) return;
    final sessions = _viewerSessions.values.toList(growable: false);
    if (sessions.isEmpty) return;
    final degradationPreference = ref
        .read(preferencesProvider)
        .screenShareDegradation;
    for (final viewerSession in sessions) {
      await _reapplyViewerVideoSenderParameters(
        generation: generation,
        viewerSession: viewerSession,
        degradationPreference: degradationPreference,
      );
    }
  }

  Future<void> _reapplyViewerVideoSenderParameters({
    required int generation,
    required _ViewerPeerSession viewerSession,
    ScreenShareDegradationPreference? degradationPreference,
  }) async {
    if (!_isViewerSessionValid(
      generation,
      viewerSession.viewerClid,
      viewerSession.peerGeneration,
    )) {
      return;
    }
    final peer = viewerSession.peer;
    if (peer == null) return;
    try {
      final senders = await peer.getSenders();
      final videoSender = senders
          .where((s) => s.track?.kind == 'video')
          .firstOrNull;
      if (videoSender != null &&
          _isViewerSessionValid(
            generation,
            viewerSession.viewerClid,
            viewerSession.peerGeneration,
          )) {
        await _configureVideoSenderParameters(
          videoSender: videoSender,
          resolution: state.resolution,
          frameRate: state.frameRate,
          degradationPreference:
              degradationPreference ??
              ref.read(preferencesProvider).screenShareDegradation,
        );
      }
    } catch (e) {
      // Updating sender parameters is best-effort and must never trigger
      // viewer session teardown.
      _logIgnoredPublisherError('update_sender_parameters', e);
    }
  }

  (int, int)? _readVideoTrackDimensions(MediaStreamTrack? track) {
    if (track == null) return null;
    try {
      final settings = track.getSettings();
      final rawWidth = settings['width'];
      final rawHeight = settings['height'];
      if (rawWidth is num && rawHeight is num) {
        final width = rawWidth.round();
        final height = rawHeight.round();
        if (width > 0 && height > 0) {
          return (width, height);
        }
      }
    } catch (_) {
      // Ignore platforms or fakes that do not expose track settings.
    }
    return null;
  }

  Future<void> _configureVideoSenderParameters({
    required RTCRtpSender videoSender,
    required ScreenShareResolutionPreset resolution,
    required ScreenShareFrameRatePreset frameRate,
    required ScreenShareDegradationPreference degradationPreference,
  }) async {
    try {
      var sourceWidth = _previewRenderer?.videoWidth ?? 0;
      var sourceHeight = _previewRenderer?.videoHeight ?? 0;
      if (sourceWidth > 0 && sourceHeight > 0) {
        _lastKnownSourceWidth = sourceWidth;
        _lastKnownSourceHeight = sourceHeight;
      } else if (_hasKnownSourceDimensions) {
        sourceWidth = _lastKnownSourceWidth;
        sourceHeight = _lastKnownSourceHeight;
      } else {
        final fromTrack =
            _readVideoTrackDimensions(videoSender.track) ??
            _readVideoTrackDimensions(
              _localStream?.getVideoTracks().firstOrNull,
            );
        if (fromTrack != null) {
          sourceWidth = fromTrack.$1;
          sourceHeight = fromTrack.$2;
          _lastKnownSourceWidth = sourceWidth;
          _lastKnownSourceHeight = sourceHeight;
        }
      }
      final scaleResolutionDownBy = computeScaleResolutionDownBy(
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
        resolution: resolution,
      );

      final params = videoSender.parameters;
      params.degradationPreference =
          degradationPreference ==
              ScreenShareDegradationPreference.maintainFramerate
          ? RTCDegradationPreference.MAINTAIN_FRAMERATE
          : RTCDegradationPreference.MAINTAIN_RESOLUTION;

      final encodings = params.encodings;
      if (encodings == null || encodings.isEmpty) {
        params.encodings = [
          RTCRtpEncoding(
            active: true,
            maxBitrate: resolution.maxBitrateBps,
            maxFramerate: frameRate.fps,
            scaleResolutionDownBy: scaleResolutionDownBy,
          ),
        ];
      } else {
        for (final encoding in encodings) {
          encoding.maxBitrate = resolution.maxBitrateBps;
          encoding.maxFramerate = frameRate.fps;
          encoding.scaleResolutionDownBy = scaleResolutionDownBy;
        }
      }
      await videoSender.setParameters(params);
      logDebug(
        'Configured video sender parameters',
        target: 'stream',
        fields: <String, dynamic>{
          'source_width': sourceWidth,
          'source_height': sourceHeight,
          'resolution': resolution.id,
          'max_bitrate': resolution.maxBitrateBps,
          'max_framerate': frameRate.fps,
          'scale_resolution_down_by': scaleResolutionDownBy,
        },
      );
    } catch (e) {
      // Ignore platforms where sender.parameters is not mutable prior to negotiation.
      _logIgnoredPublisherError('set_sender_parameters', e);
    }
  }

  Future<void> _sendLocalViewerCandidate({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
    required RTCIceCandidate candidate,
  }) async {
    if (!_isViewerSessionValid(
      currentGeneration,
      viewerSession.viewerClid,
      viewerSession.peerGeneration,
    )) {
      return;
    }
    final candidateSdp = candidate.candidate;
    if (candidateSdp == null || candidateSdp.isEmpty) return;
    logInfo(
      'Sending iceCandidate for viewer ${viewerSession.viewerClid} '
      '(mid=${candidate.sdpMid ?? '-'}, mLine=${candidate.sdpMLineIndex ?? '-'})',
      target: 'stream',
    );
    try {
      await ref
          .read(coreSessionProvider)
          .sendPublisherIceCandidate(
            viewerClid: viewerSession.viewerClid,
            sdp: candidateSdp,
            mid: candidate.sdpMid,
            mLine: candidate.sdpMLineIndex,
          );
    } catch (e) {
      logWarn(
        'Failed to send iceCandidate for viewer ${viewerSession.viewerClid}',
        target: 'stream',
        error: e,
      );
    }
  }

  Future<void> _flushPendingLocalViewerCandidates({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) async {
    if (viewerSession.pendingLocalCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(
      viewerSession.pendingLocalCandidates,
    );
    viewerSession.pendingLocalCandidates.clear();
    for (final candidate in pending) {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      await _sendLocalViewerCandidate(
        currentGeneration: currentGeneration,
        viewerSession: viewerSession,
        candidate: candidate,
      );
    }
  }

  Future<void> _flushPendingViewerCandidates({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) async {
    final peer = viewerSession.peer;
    if (peer == null || viewerSession.pendingRemoteCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(
      viewerSession.pendingRemoteCandidates,
    );
    viewerSession.pendingRemoteCandidates.clear();
    for (final candidate in pending) {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      try {
        await peer.addCandidate(candidate);
      } catch (e) {
        logWarn(
          'Failed to apply queued remote iceCandidate for viewer ${viewerSession.viewerClid}',
          target: 'stream',
          error: e,
        );
      }
    }
  }

  void _armViewerNegotiationTimer({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) {
    _clearViewerNegotiationTimer(viewerSession);
    viewerSession.negotiationTimer = Timer(defaultStreamNegotiationTimeout, () {
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      unawaited(
        _failViewerSession(
          viewerSession.viewerClid,
          reason: _ViewerFailureReason.answerTimeout,
        ),
      );
    });
  }

  /// Ends a viewer session that never reached `connected`, logs the reason, and
  /// releases the viewer on the server so the official client stops waiting on a
  /// stream that will not arrive.
  Future<void> _failViewerSession(
    int viewerClid, {
    required _ViewerFailureReason reason,
  }) async {
    final session = _viewerSessions[viewerClid];
    if (session == null || session.failureReported) return;
    session.failureReported = true;
    logWarn(
      'viewer $viewerClid negotiation failed: ${reason.name}',
      target: 'stream',
    );
    await _closeViewerSession(viewerClid);
    try {
      await ref
          .read(coreSessionProvider)
          .kickStreamViewer(viewerClid: viewerClid);
    } catch (e) {
      // The viewer may already have left or the stream may be stopping.
      _logIgnoredPublisherError('kick_stream_viewer', e);
    }
  }

  void _clearViewerNegotiationTimer(_ViewerPeerSession viewerSession) {
    viewerSession.negotiationTimer?.cancel();
    viewerSession.negotiationTimer = null;
  }

  void _clearViewerDiagnosticsTimer(_ViewerPeerSession viewerSession) {
    viewerSession.diagnosticsTimer?.cancel();
    viewerSession.diagnosticsTimer = null;
    viewerSession.diagnosticsClock = null;
    viewerSession.diagnosticsSample = null;
  }

  void _schedulePublisherDiagnostics({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
  }) {
    if (!kDebugMode || viewerSession.diagnosticsClock != null) {
      return;
    }
    viewerSession.diagnosticsClock = Stopwatch()..start();
    _schedulePublisherDiagnosticsCheckpoint(
      currentGeneration: currentGeneration,
      viewerSession: viewerSession,
      index: 0,
    );
  }

  void _schedulePublisherDiagnosticsCheckpoint({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
    required int index,
  }) {
    final clock = viewerSession.diagnosticsClock;
    if (clock == null || index >= webRtcDiagnosticsCheckpoints.length) return;
    final wait = webRtcDiagnosticsCheckpoints[index] - clock.elapsed;
    viewerSession.diagnosticsTimer = Timer(
      wait.isNegative ? Duration.zero : wait,
      () {
        unawaited(
          _logPublisherDiagnostics(
            currentGeneration: currentGeneration,
            viewerSession: viewerSession,
            index: index,
          ),
        );
      },
    );
  }

  Future<void> _logPublisherDiagnostics({
    required int currentGeneration,
    required _ViewerPeerSession viewerSession,
    required int index,
  }) async {
    if (!_isViewerSessionValid(
      currentGeneration,
      viewerSession.viewerClid,
      viewerSession.peerGeneration,
    )) {
      return;
    }
    final peer = viewerSession.peer;
    final clock = viewerSession.diagnosticsClock;
    if (peer == null || clock == null) return;
    try {
      final reports = await peer.getStats();
      if (!_isViewerSessionValid(
        currentGeneration,
        viewerSession.viewerClid,
        viewerSession.peerGeneration,
      )) {
        return;
      }
      final diagnostics = parsePublisherDiagnostics(
        reports,
        previous: viewerSession.diagnosticsSample,
      );
      viewerSession.diagnosticsSample = diagnostics.sample;
      final fields = diagnostics.fields;
      fields['elapsed_ms'] = clock.elapsedMilliseconds;
      fields['viewer_clid'] = viewerSession.viewerClid;
      if (state.streamId != null) {
        fields['stream_id'] = state.streamId;
      }
      logDebug(
        'Publisher WebRTC diagnostics',
        target: 'stream',
        fields: fields,
      );
    } catch (e) {
      _logIgnoredPublisherError('publisher_diagnostics_stats', e);
    }
    _schedulePublisherDiagnosticsCheckpoint(
      currentGeneration: currentGeneration,
      viewerSession: viewerSession,
      index: index + 1,
    );
  }

  void _syncViewerIds() {
    if (!ref.mounted) return;
    final activeIds = Set<int>.unmodifiable(_viewerSessions.keys);
    final remainingKicking = state.kickingViewerIds.intersection(activeIds);
    state = state.copyWith(
      viewerIds: activeIds,
      kickingViewerIds: Set<int>.unmodifiable(remainingKicking),
    );
  }

  /// Removes a viewer from the active screen share with per-viewer debounce.
  Future<bool> kickViewer(int viewerClid) async {
    if (!state.isActive ||
        !state.viewerIds.contains(viewerClid) ||
        state.kickingViewerIds.contains(viewerClid)) {
      return false;
    }
    state = state.copyWith(
      kickingViewerIds: Set<int>.unmodifiable({
        ...state.kickingViewerIds,
        viewerClid,
      }),
    );
    try {
      await ref
          .read(coreSessionProvider)
          .kickStreamViewer(viewerClid: viewerClid);
      if (!ref.mounted) return false;
      await _closeViewerSession(viewerClid);
      return true;
    } on CoreError catch (error) {
      if (ref.mounted) {
        ref
            .read(noticeCenterProvider.notifier)
            .show(describeCoreError(error, ref.read(appLocalizationsProvider)));
      }
      return false;
    } catch (error) {
      logWarn(
        'Failed to kick screen-share viewer $viewerClid',
        target: 'stream',
        error: error,
      );
      return false;
    } finally {
      if (ref.mounted && state.kickingViewerIds.contains(viewerClid)) {
        final next = {...state.kickingViewerIds}..remove(viewerClid);
        state = state.copyWith(kickingViewerIds: Set<int>.unmodifiable(next));
      }
    }
  }

  Future<void> _closeViewerSession(int viewerClid) async {
    final session = _viewerSessions.remove(viewerClid);
    if (session == null) return;
    _clearViewerNegotiationTimer(session);
    _clearViewerDiagnosticsTimer(session);
    session.pendingLocalCandidates.clear();
    session.pendingRemoteCandidates.clear();
    _syncViewerIds();

    final peer = session.peer;
    session.peer = null;
    if (peer != null) {
      await _safeDisposePeer(peer);
    }
  }

  Future<void> _safeDisposePeer(RTCPeerConnection peer) async {
    peer.onIceCandidate = null;
    peer.onTrack = null;
    peer.onAddStream = null;
    peer.onConnectionState = null;
    peer.onIceConnectionState = null;
    // Upstream flutter_webrtc C++ erases `peerconnections_` on `close()` and
    // looks it up before erasing `peerconnection_observers_` in `dispose()`.
    // Disposing first then closing clears both maps cleanly across Windows,
    // Linux, macOS, and Android.
    try {
      await peer.dispose();
    } catch (e) {
      _logIgnoredPublisherError('dispose_peer', e);
    }
    try {
      await peer.close();
    } catch (e) {
      _logIgnoredPublisherError('close_peer', e);
    }
  }
}
