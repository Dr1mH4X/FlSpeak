part of 'stream_viewer.dart';

mixin _StreamViewerWebRtcMixin on _StreamViewerControllerBase {
  /// Handles an incoming `CoreEvent_StreamOffer` from the publisher:
  /// - Creates `RTCPeerConnection` with STUN servers.
  /// - Adds `RecvOnly` video (MID 0) and `RecvOnly` audio (MID 1) transceivers.
  /// - Prioritizes `VP8` codec and preserves `m=audio`.
  /// - Sets remote description and flushes any cached early ICE candidates.
  /// - Creates SDP Answer, sets local description, and sends via FFI `sendStreamAnswer`.
  Future<void> handleOffer({
    required String streamId,
    required int sourceClientId,
    required String sdp,
  }) async {
    if (sdp.trim().isEmpty) return;

    logInfo(
      'Received stream offer',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': streamId,
        'source_client_id': sourceClientId,
        'sdp_length': sdp.length,
      },
    );
    final currentGeneration = ++_generation;
    await _disposeResources(bumpGeneration: false);
    if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;

    final bindings = ref.read(webRtcBindingsProvider);
    final coreSession = ref.read(coreSessionProvider);

    state = StreamViewerState(
      streamId: streamId,
      sourceClientId: sourceClientId,
      isConnecting: true,
      hasVideo: false,
      volume: state.volume,
      fullScreenMode: state.fullScreenMode,
    );
    _syncKeepScreenOn();

    try {
      await bindings.ensureInitialized();
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) return;

      final renderer = bindings.createVideoRenderer();
      try {
        await renderer.initialize();
      } catch (_) {
        await _disposeRendererQuietly(renderer);
        rethrow;
      }
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) {
        await _disposeRendererQuietly(renderer);
        return;
      }
      _renderer = renderer;
      _rendererInitialized = true;
      state = state.copyWith(renderer: renderer);

      final peer = await bindings.createPeer({
        'iceServers': defaultStreamIceServers,
        'sdpSemantics': 'unified-plan',
      });
      if (!_isCurrentGeneration(currentGeneration) || !ref.mounted) {
        await _disposePeerQuietly(peer);
        return;
      }
      _peer = peer;

      // TS6 native compatibility: MID 0 = video, MID 1 = audio.
      // Never omit or strip the audio transceiver even for video-only shares.
      final videoTransceiver = await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      final codecPreference = ref.read(preferencesProvider).screenShareCodec;
      final preferredCodec = codecPreference == ScreenShareCodecPreference.h264
          ? 'H264'
          : 'VP8';
      final preferredMime = codecPreference == ScreenShareCodecPreference.h264
          ? 'video/h264'
          : 'video/vp8';

      await _preferCodecOnTransceiver(
        bindings,
        videoTransceiver,
        preferredMimeType: preferredMime,
      );
      if (!_isCurrentGeneration(currentGeneration)) return;

      peer.onIceCandidate = (candidate) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        final candidateSdp = candidate.candidate;
        if (candidateSdp == null || candidateSdp.isEmpty) return;
        if (!_answerSent) {
          _pendingLocalCandidates.add(candidate);
          return;
        }
        unawaited(
          _sendLocalIceCandidate(
            generation: currentGeneration,
            streamId: streamId,
            targetClid: sourceClientId,
            candidate: candidate,
          ),
        );
      };

      peer.onTrack = (event) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        unawaited(_handleRemoteTrack(currentGeneration, event));
      };

      peer.onAddStream = (stream) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        unawaited(_handleRemoteStream(currentGeneration, stream));
      };

      peer.onConnectionState = (connectionState) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        logDebug(
          'Viewer peer connection state: ${connectionState.name}',
          target: 'stream',
        );
        if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _clearNegotiationTimer();
        } else if (connectionState ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(
            _failNegotiation(currentGeneration, reason: 'connection_failed'),
          );
        }
      };

      peer.onIceConnectionState = (iceState) {
        if (!_isCurrentGeneration(currentGeneration)) return;
        logDebug('Viewer ICE state: ${iceState.name}', target: 'stream');
        if (iceState == RTCIceConnectionState.RTCIceConnectionStateConnected ||
            iceState == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          _clearNegotiationTimer();
          _scheduleViewerDiagnostics(currentGeneration);
        } else if (iceState ==
            RTCIceConnectionState.RTCIceConnectionStateFailed) {
          unawaited(_failNegotiation(currentGeneration, reason: 'ice_failed'));
        }
      };

      _armNegotiationTimer(currentGeneration);

      // Pass the publisher's Offer SDP untouched to setRemoteDescription:
      // mutating remote payload types or rewriting a=sendonly to a=recvonly
      // violates RFC 3264 / JSEP and negotiates a=inactive audio.
      await peer.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      if (!_isCurrentGeneration(currentGeneration)) return;

      _remoteDescriptionSet = true;
      await _flushPendingRemoteCandidates(currentGeneration, peer);
      if (!_isCurrentGeneration(currentGeneration)) return;

      final rawAnswer = await peer.createAnswer();
      if (!_isCurrentGeneration(currentGeneration)) return;

      final rawAnswerSdp = rawAnswer.sdp ?? '';
      final offerLayout = inspectSdpMediaLayout(sdp);
      final remoteAudioDirection = inspectAudioDirectionInSdp(sdp);
      final expectedAnswerAudioDirection =
          remoteAudioDirection == 'inactive' ||
              remoteAudioDirection == 'recvonly'
          ? 'inactive'
          : 'recvonly';
      var appliedAnswerSdp = offerLayout.hasAudio
          ? normalizeSdpForTs6(
              rawAnswerSdp,
              preferredVideoCodec: preferredCodec,
              fallbackAudioDirection: expectedAnswerAudioDirection,
            )
          : pruneSdpCodecsForTs6(
              rawAnswerSdp,
              targetVideoCodec: preferredCodec,
              fallbackVideoCodec: preferredCodec.toUpperCase() == 'VP8'
                  ? 'H264'
                  : 'VP8',
            );
      if (offerLayout.hasAudio && expectedAnswerAudioDirection == 'recvonly') {
        appliedAnswerSdp = enableStereoOpusInSdp(
          appliedAnswerSdp,
          includeSpropStereo: false,
        );
      }
      try {
        await peer.setLocalDescription(
          RTCSessionDescription(appliedAnswerSdp, rawAnswer.type ?? 'answer'),
        );
      } catch (e) {
        logWarn(
          'setLocalDescription with the rewritten answer failed, falling back to raw answer',
          target: 'stream',
          fields: <String, dynamic>{
            'rewritten_sdp_length': appliedAnswerSdp.length,
            'raw_sdp_length': rawAnswerSdp.length,
          },
          error: e,
        );
        await peer.setLocalDescription(rawAnswer);
        appliedAnswerSdp = rawAnswerSdp;
      }
      if (!_isCurrentGeneration(currentGeneration)) return;

      await coreSession.sendStreamAnswer(
        streamId: streamId,
        targetClid: sourceClientId,
        sdp: appliedAnswerSdp,
      );
      if (!_isCurrentGeneration(currentGeneration)) return;
      _answerSent = true;
      logInfo(
        'Stream answer sent',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': streamId,
          'source_client_id': sourceClientId,
          'sdp_length': appliedAnswerSdp.length,
        },
      );
      await _flushPendingLocalCandidates(
        generation: currentGeneration,
        streamId: streamId,
        targetClid: sourceClientId,
      );
    } catch (e, st) {
      logError(
        'Error negotiating stream offer',
        target: 'stream',
        fields: <String, dynamic>{
          'stream_id': streamId,
          'source_client_id': sourceClientId,
        },
        error: e,
        stackTrace: st,
      );
      if (_isCurrentGeneration(currentGeneration)) {
        await _failNegotiation(currentGeneration, reason: 'exception');
      }
    }
  }

  /// Handles an incoming `CoreEvent_StreamIceCandidate` from the publisher.
  /// Caches candidates that arrive before `setRemoteDescription` completes.
  Future<void> handleRemoteIceCandidate({
    required String streamId,
    required int sourceClientId,
    required String sdp,
    String? mid,
    int? mLine,
  }) async {
    if (sdp.trim().isEmpty) return;
    if (state.streamId != null && state.streamId != streamId) return;
    if (state.sourceClientId != null &&
        state.sourceClientId != sourceClientId) {
      return;
    }

    final candidate = RTCIceCandidate(sdp, mid, mLine);
    final peer = _peer;
    if (peer == null || !_remoteDescriptionSet) {
      _pendingRemoteCandidates.add(candidate);
      return;
    }

    try {
      await peer.addCandidate(candidate);
    } catch (e) {
      // Stale or duplicate ICE candidates are harmless.
      logDebug(
        'Failed to add remote ICE candidate',
        target: 'stream',
        error: e,
      );
    }
  }

  Future<void> _sendLocalIceCandidate({
    required int generation,
    required String streamId,
    required int targetClid,
    required RTCIceCandidate candidate,
  }) async {
    if (!_isCurrentGeneration(generation)) return;
    final candidateSdp = candidate.candidate;
    if (candidateSdp == null || candidateSdp.isEmpty) return;
    try {
      await ref
          .read(coreSessionProvider)
          .sendStreamIceCandidate(
            streamId: streamId,
            targetClid: targetClid,
            sdp: candidateSdp,
            mid: candidate.sdpMid,
            mLine: candidate.sdpMLineIndex,
          );
    } catch (e) {
      // Ignore late ICE candidate signaling errors if the stream already ended.
      _logIgnoredViewerError('send_local_ice_candidate', e);
    }
  }

  Future<void> _flushPendingLocalCandidates({
    required int generation,
    required String streamId,
    required int targetClid,
  }) async {
    if (_pendingLocalCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(_pendingLocalCandidates);
    _pendingLocalCandidates.clear();
    for (final candidate in pending) {
      if (!_isCurrentGeneration(generation)) return;
      await _sendLocalIceCandidate(
        generation: generation,
        streamId: streamId,
        targetClid: targetClid,
        candidate: candidate,
      );
    }
  }

  Future<void> _preferCodecOnTransceiver(
    WebRtcBindings bindings,
    RTCRtpTransceiver transceiver, {
    required String preferredMimeType,
  }) async {
    final capabilities = await bindings.getVideoReceiverCapabilities();
    await preferVideoCodecOnTransceiver(
      capabilities: capabilities,
      transceiver: transceiver,
      preferredMimeType: preferredMimeType,
      onError: (e) =>
          logWarn('setCodecPreferences failed', target: 'stream', error: e),
    );
  }

  Future<void> _flushPendingRemoteCandidates(
    int generation,
    RTCPeerConnection peer,
  ) async {
    if (_pendingRemoteCandidates.isEmpty) return;
    final pending = List<RTCIceCandidate>.of(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in pending) {
      if (!_isCurrentGeneration(generation)) return;
      try {
        await peer.addCandidate(candidate);
      } catch (e) {
        // Ignore obsolete ICE candidates.
        _logIgnoredViewerError('add_pending_remote_candidate', e);
      }
    }
  }

  Future<void> _registerRemoteAudioTrack(
    int generation,
    MediaStreamTrack track,
  ) async {
    if (!_isCurrentGeneration(generation)) return;
    if (!_remoteAudioTracks.any((existing) => existing.id == track.id)) {
      if (_remoteAudioTracks.isEmpty) {
        logInfo('Remote audio track attached', target: 'stream');
      }
      _remoteAudioTracks.add(track);
    }
    await _syncRemoteAudioVolume();
    if (!_isCurrentGeneration(generation)) return;
  }

  Future<void> _handleRemoteStream(int generation, MediaStream stream) async {
    _clearNegotiationTimer();
    for (final audioTrack in stream.getAudioTracks()) {
      await _registerRemoteAudioTrack(generation, audioTrack);
      if (!_isCurrentGeneration(generation)) return;
    }
    _attachStreamToRenderer(
      generation,
      stream,
      hasVideo: stream.getVideoTracks().isNotEmpty,
    );
  }

  Future<void> _handleRemoteTrack(int generation, RTCTrackEvent event) async {
    _clearNegotiationTimer();
    final track = event.track;
    final isVideoTrack = track.kind == 'video';
    if (track.kind == 'audio') {
      await _registerRemoteAudioTrack(generation, track);
      if (!_isCurrentGeneration(generation)) return;
    }

    if (event.streams.isNotEmpty) {
      final remoteStream = event.streams.first;
      for (final audioTrack in remoteStream.getAudioTracks()) {
        await _registerRemoteAudioTrack(generation, audioTrack);
        if (!_isCurrentGeneration(generation)) return;
      }
      _attachStreamToRenderer(
        generation,
        remoteStream,
        hasVideo: isVideoTrack || remoteStream.getVideoTracks().isNotEmpty,
      );
      return;
    }

    // Fallback when remote peer sends tracks without an MSID stream container.
    var fallback = _fallbackStream;
    if (fallback == null) {
      final created = await ref
          .read(webRtcBindingsProvider)
          .createMediaStream('flspeak-remote-${state.streamId ?? "stream"}');
      if (!_isCurrentGeneration(generation) || !ref.mounted) {
        try {
          await created.dispose();
        } catch (e) {
          _logIgnoredViewerError('dispose_fallback_stream', e);
        }
        return;
      }
      if (_fallbackStream != null) {
        try {
          await created.dispose();
        } catch (e) {
          _logIgnoredViewerError('dispose_fallback_stream', e);
        }
        fallback = _fallbackStream!;
      } else {
        _fallbackStream = created;
        fallback = created;
      }
    }
    await fallback.addTrack(track, addToNative: true);
    if (!_isCurrentGeneration(generation)) return;
    _attachStreamToRenderer(
      generation,
      fallback,
      hasVideo: isVideoTrack || fallback.getVideoTracks().isNotEmpty,
    );
  }

  void _attachStreamToRenderer(
    int generation,
    MediaStream stream, {
    required bool hasVideo,
  }) {
    if (!_isCurrentGeneration(generation)) return;
    final renderer = _renderer;
    if (renderer == null) return;
    _clearNegotiationTimer();
    if (!hasVideo) return;
    if (!state.hasVideo) {
      logInfo(
        'Remote video attached',
        target: 'stream',
        fields: <String, dynamic>{'stream_id': state.streamId},
      );
    }
    _remoteVideoStream = stream;
    if ((!_backgroundVideoSuspended || kIsWeb) &&
        _rendererInitialized &&
        (renderer.srcObject?.id != stream.id || !state.hasVideo)) {
      renderer.srcObject = stream;
    }
    state = state.copyWith(
      isConnecting: false,
      hasVideo: true,
      clearEndNotice: true,
    );
    _syncQualityStatsPolling();
  }

  void _armNegotiationTimer(int generation) {
    _clearNegotiationTimer();
    _negotiationTimer = Timer(defaultStreamNegotiationTimeout, () {
      if (!_isCurrentGeneration(generation)) return;
      unawaited(_failNegotiation(generation, reason: 'timeout'));
    });
  }

  void _clearNegotiationTimer() {
    _negotiationTimer?.cancel();
    _negotiationTimer = null;
  }

  Future<void> _failNegotiation(
    int generation, {
    String reason = 'unknown',
  }) async {
    if (!_isCurrentGeneration(generation)) return;
    final activeStreamId = state.streamId;
    logWarn(
      'Stream negotiation failed',
      target: 'stream',
      fields: <String, dynamic>{
        'stream_id': activeStreamId,
        'reason': reason,
        if (reason == 'timeout')
          'timeout_seconds': defaultStreamNegotiationTimeout.inSeconds,
      },
    );
    await closeSession(endNotice: StreamEndNotice.negotiationFailed);
    if (activeStreamId != null) {
      try {
        await ref
            .read(coreSessionProvider)
            .leaveStream(streamId: activeStreamId);
      } catch (e) {
        // Ignore FFI error if already disconnected.
        logWarn(
          'Failed to leave stream after negotiation failure',
          target: 'stream',
          fields: <String, dynamic>{'stream_id': activeStreamId},
          error: e,
        );
      }
    }
  }

  Future<void> _disposeRendererQuietly(RTCVideoRenderer renderer) async {
    try {
      if (renderer.textureId != null && renderer.srcObject != null) {
        renderer.srcObject = null;
      }
    } catch (e) {
      // Ignore if renderer was not initialized.
      _logIgnoredViewerError('detach_renderer_source', e);
    }
    try {
      await renderer.dispose();
    } catch (e) {
      // Ignore platform disposal errors.
      _logIgnoredViewerError('dispose_renderer', e);
    }
  }

  void _scheduleViewerDiagnostics(int generation) {
    if (!kDebugMode || _diagnosticsClock != null) return;
    _diagnosticsClock = Stopwatch()..start();
    _diagnosticsSample = null;
    _scheduleViewerDiagnosticsCheckpoint(generation, 0);
  }

  void _scheduleViewerDiagnosticsCheckpoint(int generation, int index) {
    final clock = _diagnosticsClock;
    if (clock == null || index >= webRtcDiagnosticsCheckpoints.length) return;
    final wait = webRtcDiagnosticsCheckpoints[index] - clock.elapsed;
    _diagnosticsTimer = Timer(wait.isNegative ? Duration.zero : wait, () {
      unawaited(_logViewerDiagnostics(generation, index));
    });
  }

  Future<void> _logViewerDiagnostics(int generation, int index) async {
    if (!_isCurrentGeneration(generation) || !ref.mounted) {
      return;
    }
    final peer = _peer;
    final clock = _diagnosticsClock;
    if (peer == null || clock == null) return;
    try {
      final reports = await peer.getStats();
      if (!_isCurrentGeneration(generation) || !ref.mounted) return;
      final diagnostics = parseViewerDiagnostics(
        reports,
        previous: _diagnosticsSample,
      );
      _diagnosticsSample = diagnostics.sample;
      final fields = diagnostics.fields;
      fields['elapsed_ms'] = clock.elapsedMilliseconds;
      if (state.streamId != null) {
        fields['stream_id'] = state.streamId;
      }
      logDebug('Viewer WebRTC diagnostics', target: 'stream', fields: fields);
    } catch (e) {
      _logIgnoredViewerError('viewer_diagnostics_stats', e);
    }
    _scheduleViewerDiagnosticsCheckpoint(generation, index + 1);
  }

  Future<void> _disposePeerQuietly(RTCPeerConnection peer) async {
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
      // Ignore peer disposal errors.
      _logIgnoredViewerError('dispose_peer', e);
    }
    try {
      await peer.close();
    } catch (e) {
      // Closing an already disposed peer is harmless.
      _logIgnoredViewerError('close_peer', e);
    }
  }

  Future<void> _disposeResources({
    bool updateState = true,
    bool bumpGeneration = true,
  }) async {
    if (bumpGeneration) {
      _generation++;
    }
    _clearNegotiationTimer();
    _diagnosticsTimer?.cancel();
    _diagnosticsTimer = null;
    _diagnosticsClock = null;
    _diagnosticsSample = null;
    _qualityStatsTimer?.cancel();
    _qualityStatsTimer = null;
    _lastVideoStatsSample = null;
    _qualityStatsSampling = false;
    if (updateState && ref.mounted) {
      ref.read(streamQualityStatsProvider.notifier).clear();
    }
    _rendererInitialized = false;
    _remoteDescriptionSet = false;
    _answerSent = false;
    final remoteAudioTracks = List<MediaStreamTrack>.of(_remoteAudioTracks);
    _pendingLocalCandidates.clear();
    _pendingRemoteCandidates.clear();
    _remoteAudioTracks.clear();

    final peer = _peer;
    final renderer = _renderer;
    final fallbackStream = _fallbackStream;
    _peer = null;
    _renderer = null;
    _remoteVideoStream = null;
    _fallbackStream = null;

    // Synchronously detach the renderer from state before disposing it so
    // `RTCVideoView` unmounts immediately and never touches a disposed notifier.
    if (updateState &&
        ref.mounted &&
        (state.renderer != null || state.hasVideo || state.isConnecting)) {
      state = state.copyWith(
        clearRenderer: true,
        hasVideo: false,
        isConnecting: false,
      );
    }

    if (remoteAudioTracks.isNotEmpty) {
      final bindings = ref.mounted ? ref.read(webRtcBindingsProvider) : null;
      for (final track in remoteAudioTracks) {
        try {
          track.enabled = false;
        } catch (e) {
          _logIgnoredViewerError('disable_remote_audio_track', e);
        }
        if (bindings != null) {
          try {
            await bindings.setTrackVolume(0.0, track);
          } catch (e) {
            _logIgnoredViewerError('mute_remote_audio_track', e);
          }
        }
        try {
          await track.stop();
        } catch (e) {
          _logIgnoredViewerError('stop_remote_audio_track', e);
        }
      }
    }

    if (peer != null) {
      peer.onIceCandidate = null;
      peer.onTrack = null;
      peer.onAddStream = null;
      peer.onConnectionState = null;
      peer.onIceConnectionState = null;
    }

    if (renderer != null) {
      await _disposeRendererQuietly(renderer);
    }

    if (fallbackStream != null) {
      try {
        for (final track in fallbackStream.getTracks()) {
          await track.stop();
        }
        await fallbackStream.dispose();
      } catch (e) {
        // Ignore fallback stream disposal errors.
        _logIgnoredViewerError('dispose_fallback_stream', e);
      }
    }

    if (peer != null) {
      await _disposePeerQuietly(peer);
    }
  }
}
