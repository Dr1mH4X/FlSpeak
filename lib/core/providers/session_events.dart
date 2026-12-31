part of '../providers.dart';

mixin _SessionEventsMixin on _SessionControllerBase {
  void _onEvent(CoreEvent event) {
    final next = _applyEvent(state, event, allowSideEffects: true);
    if (!identical(next, state)) {
      state = next;
    }
  }

  SessionView _applyEvent(
    SessionView current,
    CoreEvent event, {
    required bool allowSideEffects,
  }) {
    switch (event) {
      case CoreEvent_Network(:final telemetry):
        return current.connected
            ? current.copyWith(network: telemetry)
            : current;
      case CoreEvent_AccessChanged():
        return current.copyWith(accessRevision: current.accessRevision + 1);
      case CoreEvent_State(state: final next, :final connectedIdentityId):
        if (next is CoreSessionState_Disconnected) {
          _awaitingDisconnect = false;
          _postHydrationTransferIds.clear();
          _activeDownloadCounts.clear();
          _inFlightDownloadKeys.clear();
          for (final reply in _transferReplies.values) {
            if (!reply.isCompleted) {
              reply.complete((ok: false, cancelled: false));
            }
          }
          _transferReplies.clear();
        }
        if (allowSideEffects) {
          if (next is! CoreSessionState_Connected) {
            _latestLevels = VoiceLevels.silent;
            _levels.add(_latestLevels);
            unawaited(ref.read(streamViewerProvider.notifier).closeSession());
            unawaited(
              ref
                  .read(streamPublisherProvider.notifier)
                  .stopScreenShare(notifyServer: false),
            );
          } else if (current.selfChannelId != null &&
              next.channelId != current.selfChannelId) {
            unawaited(ref.read(streamViewerProvider.notifier).closeSession());
            unawaited(
              ref
                  .read(streamPublisherProvider.notifier)
                  .stopScreenShare(notifyServer: false),
            );
          }
        }
        final nextView = switch (next) {
          CoreSessionState_Disconnected() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId: null,
            connectedIdentityId: null,
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
            channelDescriptionRevisions: const {},
            identityUpgradeTarget: null,
            identityUpgradeIdentityId: null,
            chatScope: ChatScope.server,
            directRecipientUid: null,
            directRecipientId: null,
            unreadChannelCounts: const {},
            hasMoreServerHistory: false,
            oldestServerHistoryCursor: null,
            conversationHistory: const {},
            activeFileDownloads: const {},
            channelTransferIds: const {},
            hydratedActiveTransferCount: 0,
            busy: _pendingActions != 0,
          ),
          CoreSessionState_Connecting() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId: _awaitingDisconnect
                ? current.activeServerId
                : _connectingServerId,
            connectedIdentityId: connectedIdentityId,
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            messages: const [],
            hasMoreServerHistory: false,
            oldestServerHistoryCursor: null,
            conversationHistory: const {},
            chatScope: ChatScope.server,
            directRecipientUid: null,
            directRecipientId: null,
            unreadScopes: const {},
            unreadPeers: const {},
            unreadChannelCounts: const {},
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
            channelDescriptionRevisions: const {},
          ),
          CoreSessionState_Reconnecting() => current.copyWith(
            network: null,
            networkPanelPinned: false,
            state: next,
            activeServerId:
                current.activeServerId ??
                (_awaitingDisconnect ? null : _connectingServerId),
            connectedIdentityId: connectedIdentityId,
            channels: const [],
            clients: const [],
            streams: const [],
            watchingStreamId: null,
            speaking: const {},
            selfSpeaking: false,
            typingPeers: const [],
          ),
          _ => current.copyWith(
            state: next,
            activeServerId: _awaitingDisconnect || current.connected
                ? current.activeServerId
                : _connectingServerId ?? current.activeServerId,
            connectedIdentityId: connectedIdentityId,
            chatScope: next is CoreSessionState_Connected && !current.connected
                ? ChatScope.server
                : current.chatScope,
            connectionEpoch:
                next is CoreSessionState_Connected && !current.connected
                ? current.connectionEpoch + 1
                : current.connectionEpoch,
          ),
        };
        if (next is CoreSessionState_Connected && !_awaitingDisconnect) {
          _connectingServerId = null;
        }
        return nextView;
      case CoreEvent_Servers(:final profiles):
        _serversRevision++;
        return current.copyWith(servers: profiles);
      case CoreEvent_Identities(:final list):
        _identitiesRevision++;
        if (allowSideEffects) {
          _syncMirroredNicknameFrom(list);
        }
        return current.copyWith(
          identities: List<IdentityView>.unmodifiable(list.identities),
          activeIdentityId: list.activeIdentityId.isNotEmpty
              ? list.activeIdentityId
              : null,
          identityStoreLocked: list.locked,
        );
      case CoreEvent_SecretsStoreState(:final locked):
        return current.copyWith(secretsLocked: locked);
      case CoreEvent_ConnectPasswordRequired(:final serverId, :final kind):
        return current.copyWith(
          pendingConnectPassword: (
            serverId: serverId,
            kind: kind,
            seq: _connectPasswordSeq++,
          ),
        );
      case CoreEvent_ServerIconUpdated(:final serverId, :final bytes):
        _serverIconsRevision++;
        final next = {...current.serverIconBytes};
        if (bytes != null) {
          next[serverId] = bytes;
        } else {
          next.remove(serverId);
        }
        return current.copyWith(serverIconBytes: Map.unmodifiable(next));
      case CoreEvent_AvatarUpdated(:final uid):
        if (allowSideEffects && current.connected && uid.isNotEmpty) {
          _avatarUpdates.add(uid);
        }
        return current;
      case CoreEvent_Snapshot(:final channels, :final clients):
        return current.copyWith(
          channels: channels,
          clients: sortClients(clients),
          accessRevision: current.accessRevision + 1,
        );
      case CoreEvent_Channels(:final channels):
        // 纯频道目录变更不推进 accessRevision，避免无关权限探针缓存失效。
        return current.copyWith(channels: channels);
      case CoreEvent_ChannelDescriptionsInvalidated(:final channelIds):
        if (channelIds.isEmpty) return current;
        final nextRevisions = {...current.channelDescriptionRevisions};
        for (final id in channelIds) {
          nextRevisions[id] = (nextRevisions[id] ?? 0) + 1;
        }
        return current.copyWith(
          channelDescriptionRevisions: Map.unmodifiable(nextRevisions),
        );
      case CoreEvent_Typing(:final peers):
        return current.copyWith(
          typingPeers: List<TypingPeerView>.unmodifiable(peers),
        );
      case CoreEvent_History(
        :final messages,
        :final hasMore,
        :final oldestCursor,
      ):
        for (final message in messages) {
          if (message.seq > _lastSeenMessageSeq) {
            _lastSeenMessageSeq = message.seq;
          }
        }
        return current.copyWith(
          messages: messages.map(ChatMessage.fromCore).toList(),
          hasMoreServerHistory: hasMore,
          oldestServerHistoryCursor: oldestCursor,
          conversationHistory: const {},
          unreadScopes: const {},
          unreadPeers: const {},
          unreadChannelCounts: const {},
        );
      case CoreEvent_TextMessage(
        :final seq,
        :final historyCursor,
        :final from,
        :final fromUid,
        :final fromId,
        :final message,
        :final targetMode,
        :final targetId,
        :final peerUid,
        :final fromSelf,
        :final at,
      ):
        if (seq > 0 && seq <= _lastSeenMessageSeq) {
          return current;
        }
        if (seq > _lastSeenMessageSeq) {
          _lastSeenMessageSeq = seq;
        }
        final received = ChatMessage(
          seq: seq,
          historyCursor: historyCursor,
          from: from,
          fromUid: fromUid,
          fromId: fromId,
          text: message,
          at: DateTime.fromMillisecondsSinceEpoch(at),
          scope: ChatScope.fromProtocol(targetMode),
          targetId: targetId,
          peerUid: peerUid,
          fromSelf: fromSelf,
        );
        final unread = _unreadFor(
          current,
          received,
          viewingChannelId: _viewingChannelId == null
              ? null
              : (_viewingChatActive ? _viewingChannelId : -1),
        );
        final appended = [...current.messages, received];
        final limit = historyLimit();
        final trimmed = appended.length > limit
            ? appended.sublist(appended.length - limit)
            : appended;
        final evicted = appended.length > limit;
        int? nextOldestCursor = current.oldestServerHistoryCursor;
        if (evicted) {
          nextOldestCursor = null;
          for (final item in trimmed) {
            if (item.historyCursor > 0) {
              nextOldestCursor = item.historyCursor;
              break;
            }
          }
        } else if (nextOldestCursor == null && historyCursor > 0) {
          nextOldestCursor = historyCursor;
        }
        return current.copyWith(
          messages: trimmed,
          hasMoreServerHistory: current.hasMoreServerHistory || evicted,
          oldestServerHistoryCursor: nextOldestCursor,
          unreadScopes: unread.scopes,
          unreadPeers: unread.peers,
          unreadChannelCounts: unread.channelCounts,
        );
      case CoreEvent_Poked(:final from, :final message):
        if (allowSideEffects) {
          final l10n = ref.read(appLocalizationsProvider);
          final trimmed = message.trim();
          _notify(
            trimmed.isEmpty
                ? l10n.pokeReceivedEmpty(from)
                : l10n.pokeReceived(from, trimmed),
            tone: NoticeTone.info,
          );
        }
        return current;
      case CoreEvent_ClientJoined(:final client):
        return current.copyWith(
          clients: sortClients([
            ...current.clients.where((existing) => existing.id != client.id),
            client,
          ]),
        );
      case CoreEvent_ClientLeft(:final id):
        return current.copyWith(
          clients: current.clients.where((client) => client.id != id).toList(),
        );
      case CoreEvent_ClientMoved(:final client):
        if (allowSideEffects &&
            client.id == current.selfClientId &&
            client.channelId != current.selfChannelId) {
          unawaited(ref.read(streamViewerProvider.notifier).closeSession());
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .stopScreenShare(notifyServer: false),
          );
        }
        return current.copyWith(
          clients: sortClients([
            for (final existing in current.clients)
              if (existing.id == client.id) client else existing,
          ]),
        );
      case CoreEvent_ClientUpdated(:final client):
        return current.copyWith(
          clients: sortClients([
            for (final existing in current.clients)
              if (existing.id == client.id) client else existing,
          ]),
        );
      case CoreEvent_Kicked(
        :final kind,
        :final invokerName,
        :final reason,
        :final banDurationMs,
      ):
        if (allowSideEffects) {
          final text = describeKickedNotice(
            kind: kind,
            invokerName: invokerName,
            reason: reason,
            banDurationMs: banDurationMs,
            l10n: ref.read(appLocalizationsProvider),
          );
          _notify(text);
        }
        if (kind == CoreKickKind.channel) {
          return current;
        }
        return current.copyWith(
          identityUpgradeTarget: null,
          identityUpgradeIdentityId: null,
          failureSeq: current.failureSeq + 1,
        );
      case CoreEvent_Voice(state: final voice):
        final nextView = current.copyWith(
          muted: voice.muted,
          deafened: voice.deafened,
          away: voice.away,
          pttMode: voice.pttMode,
          testingMic: voice.testingMic,
          micGainDb: voice.micGainDb,
          voiceInputReady: voice.inputReady,
          voiceOutputReady: voice.outputReady,
        );
        // 未连接时停止测试麦克风，电平立即归零。
        if (allowSideEffects &&
            current.testingMic &&
            !voice.testingMic &&
            !current.connected) {
          _latestLevels = VoiceLevels.silent;
          _levels.add(_latestLevels);
        }
        final message = voice.message;
        if (message == null) {
          _lastVoiceNotice = null;
        } else if (message != _lastVoiceNotice) {
          _lastVoiceNotice = message;
          if (allowSideEffects) {
            _notify(
              describeBackendNotice(
                message,
                ref.read(appLocalizationsProvider),
              ),
            );
          }
        }
        return nextView;
      case CoreEvent_MemberAudioChanged(:final overrides):
        return current.copyWith(
          memberAudioByUid: Map<String, CoreMemberAudioOverride>.unmodifiable({
            for (final override in overrides) override.uid: override,
          }),
        );
      case CoreEvent_SoundCuesChanged(:final settings):
        return current.copyWith(soundCues: settings);
      case CoreEvent_AudioDevicesReset(:final input, :final output):
        if (allowSideEffects) {
          ref.read(audioDeviceResetBusProvider).add((
            input: input,
            output: output,
          ));
          _handleAndroidAudioDevicesReset(input: input, output: output);
        }
        return current;
      case CoreEvent_AudioDevicesChanged():
        if (allowSideEffects) {
          ref.read(audioDeviceChangeBusProvider).add(null);
        }
        return current;
      case CoreEvent_Speaking(:final clientIds):
        return current.copyWith(speaking: clientIds.toSet());
      case CoreEvent_SelfSpeaking(:final speaking):
        return current.copyWith(selfSpeaking: speaking);
      case CoreEvent_Levels(:final mic, :final received):
        // 断开后或非前台休眠期间可能仍有在途的轻量指标，避免重新点亮电平条。
        if (!allowSideEffects ||
            (!current.connected && !current.testingMic) ||
            ref.read(appPowerModeProvider) != AppPowerMode.foreground) {
          return current;
        }
        _latestLevels = VoiceLevels(mic: mic, received: received);
        _levels.add(_latestLevels);
        return current;
      case CoreEvent_IdentityUpgrade(:final identityId, :final to):
        if (allowSideEffects) {
          _notify(
            ref.read(appLocalizationsProvider).identityUpgrading(to),
            tone: NoticeTone.info,
          );
        }
        return current.copyWith(
          identityUpgradeTarget: to,
          identityUpgradeIdentityId: identityId.isNotEmpty ? identityId : null,
        );
      case CoreEvent_IdentityUpgraded(:final level):
        if (allowSideEffects) {
          _notify(
            ref.read(appLocalizationsProvider).identityUpgraded(level),
            tone: NoticeTone.info,
          );
        }
        return current.copyWith(
          identityUpgradeTarget: null,
          identityUpgradeIdentityId: null,
        );
      case CoreEvent_TransferStarted(
        :final id,
        :final direction,
        :final remotePath,
        :final total,
      ):
        if (allowSideEffects) {
          _postHydrationTransferIds.add(id);
        }
        final transfers = {...current.transfers};
        if (transfers.length >= 32) {
          final old = transfers.keys
              .where((key) => transfers[key]!.finished)
              .firstOrNull;
          if (old != null) transfers.remove(old);
        }
        transfers[id] = FileTransfer(
          direction: direction,
          remotePath: remotePath,
          total: total,
        );
        return current.copyWith(transfers: transfers);
      case CoreEvent_TransferProgress(
        :final id,
        :final transferred,
        :final total,
      ):
        final transfer = current.transfers[id];
        if (transfer != null) {
          return current.copyWith(
            transfers: {
              ...current.transfers,
              id: FileTransfer(
                direction: transfer.direction,
                remotePath: transfer.remotePath,
                total: total > 0 ? total : transfer.total,
                transferred: transferred,
              ),
            },
          );
        }
        return current;
      case CoreEvent_TransferFinished(
        :final id,
        :final error,
        :final cancelled,
      ):
        final isPostHydration = _postHydrationTransferIds.remove(id);
        final transfer =
            current.transfers[id] ??
            const FileTransfer(remotePath: '', total: 0);
        final nextHydratedActiveCount =
            !isPostHydration && current.hydratedActiveTransferCount > 0
            ? current.hydratedActiveTransferCount - 1
            : current.hydratedActiveTransferCount;
        final nextView = current.copyWith(
          transfers: {
            ...current.transfers,
            id: FileTransfer(
              direction: transfer.direction,
              remotePath: transfer.remotePath,
              total: transfer.total,
              transferred: error == null && !cancelled
                  ? transfer.total
                  : transfer.transferred,
              finished: true,
              cancelled: cancelled,
              error: error,
            ),
          },
          channelTransferIds: _withoutChannelTransfer(
            current.channelTransferIds,
            id,
          ),
          hydratedActiveTransferCount: nextHydratedActiveCount,
        );
        if (allowSideEffects) {
          _transferReplies.remove(id)?.complete((
            ok: error == null && !cancelled,
            cancelled: cancelled,
          ));
        }
        return nextView;
      case CoreEvent_Streams(:final streams, :final watching):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .syncStreams(streams: streams, watchingStreamId: watching),
          );
        }
        return current.copyWith(streams: streams, watchingStreamId: watching);
      case CoreEvent_StreamOffer(
        :final streamId,
        :final sourceClientId,
        :final sdp,
      ):
        if (current.watchingStreamId == null ||
            current.watchingStreamId == streamId) {
          if (allowSideEffects) {
            unawaited(
              ref
                  .read(streamViewerProvider.notifier)
                  .handleOffer(
                    streamId: streamId,
                    sourceClientId: sourceClientId,
                    sdp: sdp,
                  ),
            );
          }
          return current.copyWith(watchingStreamId: streamId);
        }
        return current;
      case CoreEvent_StreamIceCandidate(
        :final streamId,
        :final sourceClientId,
        :final sdp,
        :final mid,
        :final mLine,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .handleRemoteIceCandidate(
                  streamId: streamId,
                  sourceClientId: sourceClientId,
                  sdp: sdp,
                  mid: mid,
                  mLine: mLine,
                ),
          );
        }
        return current;
      case CoreEvent_StreamEnded(:final streamId, :final reason):
        final nextView = current.watchingStreamId == streamId
            ? current.copyWith(watchingStreamId: null)
            : current;
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamViewerProvider.notifier)
                .handleStreamEnded(streamId: streamId, reason: reason),
          );
          final l10n = ref.read(appLocalizationsProvider);
          switch (reason) {
            case StreamEndReason.sourceStopped:
              _notify(l10n.streamEndedStopped, tone: NoticeTone.info);
            case StreamEndReason.rejected:
              _notify(l10n.streamEndedRejected);
            case StreamEndReason.removed:
              _notify(l10n.streamEndedRemoved, tone: NoticeTone.info);
            case StreamEndReason.sourceLeft:
            case StreamEndReason.sourceMoved:
            case StreamEndReason.selfMoved:
            case StreamEndReason.disconnected:
            case StreamEndReason.left:
              break;
          }
        }
        return nextView;
      case CoreEvent_ScreenSharePublished(:final streamId):
        if (allowSideEffects) {
          ref
              .read(streamPublisherProvider.notifier)
              .handlePublished(streamId: streamId);
        }
        return current;
      case CoreEvent_ScreenShareStopped():
        if (allowSideEffects) {
          unawaited(ref.read(streamPublisherProvider.notifier).handleStopped());
        }
        return current;
      case CoreEvent_StreamViewerJoinRequested(
        :final streamId,
        :final viewerClid,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handleViewerJoinRequested(
                  streamId: streamId,
                  viewerClid: viewerClid,
                ),
          );
        }
        return current;
      case CoreEvent_PublisherSignalReceived(
        :final streamId,
        :final viewerClid,
        :final signal,
      ):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handlePublisherSignal(
                  streamId: streamId,
                  viewerClid: viewerClid,
                  signal: signal,
                ),
          );
        }
        return current;
      case CoreEvent_StreamViewerLeft(:final streamId, :final viewerClid):
        if (allowSideEffects) {
          unawaited(
            ref
                .read(streamPublisherProvider.notifier)
                .handleViewerLeft(streamId: streamId, viewerClid: viewerClid),
          );
        }
        return current;
      case CoreEvent_Log(:final level, :final message):
        // 协议日志不进界面，避免刷屏；调试模式输出以便排查。
        if (allowSideEffects && kDebugMode) {
          debugPrint('[Backend/$level] $message');
        }
        return current;
      case CoreEvent_Denied(:final message):
        if (allowSideEffects) {
          _notify(
            describeBackendNotice(message, ref.read(appLocalizationsProvider)),
          );
        }
        return current.copyWith(failureSeq: current.failureSeq + 1);
      case CoreEvent_Failed(:final message):
        if (allowSideEffects) {
          _notify(
            describeBackendNotice(message, ref.read(appLocalizationsProvider)),
          );
        }
        if (current.connected) {
          return current;
        }
        return current.copyWith(
          identityUpgradeTarget: null,
          identityUpgradeIdentityId: null,
          failureSeq: current.failureSeq + 1,
        );
    }
  }
}
