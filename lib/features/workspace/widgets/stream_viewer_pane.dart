import 'dart:async';
import 'dart:math' as math;

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../core/models.dart';
import '../../../core/notices.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../core/stream_publisher.dart';
import '../../../core/stream_viewer.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/pane_resizer.dart';
import '../../../widgets/prism.dart';
import 'member_avatar.dart';

/// Top workspace section displaying active channel screen shares, the active
/// publisher status banner, and the embedded WebRTC video viewer when watching.
class StreamViewerSection extends ConsumerWidget {
  const StreamViewerSection({
    this.view,
    @visibleForTesting this.onVideoCanvasBuild,
    super.key,
  });

  final SessionView? view;

  /// 测试探针：记录视频画布重建次数，验证 1 Hz 质量统计刷新不引起视频区域重建。
  @visibleForTesting
  final VoidCallback? onVideoCanvasBuild;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 观看端协商超时是一次瞬时失败；被拒、停止与移除由会话事件统一提示。
    ref.listen<StreamEndNotice?>(
      streamViewerProvider.select((state) => state.endNotice),
      (previous, next) {
        if (next != StreamEndNotice.negotiationFailed) {
          return;
        }
        ref
            .read(noticeCenterProvider.notifier)
            .show(AppLocalizations.of(context).streamNegotiationFailed);
        ref.read(streamViewerProvider.notifier).clearEndNotice();
      },
    );

    final explicitView = view;
    final (
      :connected,
      :selfClientId,
      :watchingStreamId,
      :streams,
    ) = explicitView != null
        ? (
            connected: explicitView.connected,
            selfClientId: explicitView.selfClientId,
            watchingStreamId: explicitView.watchingStreamId,
            streams: explicitView.streams,
          )
        : ref.watch(
            sessionViewProvider.select(
              (v) => (
                connected: v.connected,
                selfClientId: v.selfClientId,
                watchingStreamId: v.watchingStreamId,
                streams: v.streams,
              ),
            ),
          );

    if (!connected) {
      return const SizedBox.shrink();
    }

    final publisher = ref.watch(streamPublisherProvider);
    final viewer = ref.watch(streamViewerProvider);
    final activeStreamId = viewer.streamId ?? watchingStreamId;

    final remoteStreams = streams
        .where(
          (s) =>
              (!publisher.isActive || s.id != publisher.streamId) &&
              (selfClientId == null || s.clientId != selfClientId),
        )
        .toList(growable: false);

    final hasActiveRemoteInList =
        activeStreamId != null &&
        remoteStreams.any((s) => s.id == activeStreamId);

    final hasRemoteWatching = viewer.isActive || activeStreamId != null;
    final hasPublisherExpanded =
        publisher.isActive &&
        publisher.isPreviewExpanded &&
        publisher.renderer != null;
    final hasExpandedVideo = hasRemoteWatching || hasPublisherExpanded;

    final hasAnyStream =
        publisher.isActive ||
        remoteStreams.isNotEmpty ||
        (hasRemoteWatching && !hasActiveRemoteInList);
    if (!hasAnyStream) {
      return const SizedBox.shrink();
    }

    final viewportHeight = MediaQuery.sizeOf(context).height;
    const reservedWorkspaceSpace = 220.0;
    const minStageHeight = 100.0;
    const cardOverhead = 86.0;
    const handleThickness = 8.0;

    final maxSectionHeight = math.max(
      minStageHeight + cardOverhead + handleThickness,
      viewportHeight - reservedWorkspaceSpace,
    );
    final maxStageHeight = math.max(
      minStageHeight,
      maxSectionHeight - cardOverhead - handleThickness,
    );
    final defaultStageHeight = math.min(
      216.0,
      math.max(minStageHeight, (viewportHeight - 290.0) * 0.45),
    );

    final storedHeight = ref.watch(
      preferencesProvider.select((p) => p.streamViewerHeight),
    );
    final effectiveStageHeight = storedHeight != null
        ? storedHeight.clamp(minStageHeight, maxStageHeight)
        : defaultStageHeight;

    List<Widget> buildStreamChildren(double currentStageHeight) {
      final children = <Widget>[];

      if (publisher.isActive) {
        children.add(
          _StreamPublisherBanner(
            publisher: publisher,
            explicitView: explicitView,
            stageHeight: currentStageHeight,
          ),
        );
      }

      if (hasRemoteWatching && !hasActiveRemoteInList) {
        StreamView? knownStream;
        if (activeStreamId != null) {
          for (final stream in streams) {
            if (stream.id == activeStreamId) {
              knownStream = stream;
              break;
            }
          }
        }
        final fallbackStream =
            knownStream ??
            StreamView(
              id: activeStreamId ?? viewer.streamId ?? '',
              clientId: viewer.sourceClientId ?? 0,
              name: '',
              hasAudio: false,
            );
        children.add(
          _RemoteStreamBanner(
            key: ValueKey('stream-remote-${fallbackStream.id}'),
            view: explicitView,
            stream: fallbackStream,
            viewer: viewer,
            isWatching: true,
            stageHeight: currentStageHeight,
            onVideoCanvasBuild: onVideoCanvasBuild,
          ),
        );
      }

      for (final stream in remoteStreams) {
        final isWatching = hasRemoteWatching && stream.id == activeStreamId;
        children.add(
          _RemoteStreamBanner(
            key: ValueKey('stream-remote-${stream.id}'),
            view: explicitView,
            stream: stream,
            viewer: viewer,
            isWatching: isWatching,
            stageHeight: currentStageHeight,
            onVideoCanvasBuild: onVideoCanvasBuild,
          ),
        );
      }

      return children;
    }

    if (!hasExpandedVideo) {
      final children = buildStreamChildren(effectiveStageHeight);
      final Widget content = children.length == 1
          ? children.single
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            );
      return SingleChildScrollView(clipBehavior: Clip.hardEdge, child: content);
    }

    final l10n = AppLocalizations.of(context);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxSectionHeight),
      child: PaneResizer(
        axis: Axis.vertical,
        size: effectiveStageHeight,
        minSize: minStageHeight,
        maxSize: maxStageHeight,
        defaultSize: defaultStageHeight,
        handleThickness: handleThickness,
        handleKey: const ValueKey('stream-viewer-resize-handle'),
        gripKey: const ValueKey('stream-viewer-resize-grip'),
        semanticLabel: l10n.streamViewerResize,
        onSizeChanged: (height) {
          ref.read(preferencesProvider.notifier).setStreamViewerHeight(height);
        },
        onReset: () {
          ref.read(preferencesProvider.notifier).setStreamViewerHeight(null);
        },
        builder: (context, currentHeight) {
          final children = buildStreamChildren(currentHeight);
          if (children.isEmpty) {
            return const SizedBox.shrink();
          }
          final Widget content = children.length == 1
              ? children.single
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                );
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.max(64.0, maxSectionHeight - handleThickness),
            ),
            child: SingleChildScrollView(
              clipBehavior: Clip.hardEdge,
              child: content,
            ),
          );
        },
      ),
    );
  }
}

/// Common banner container reused for both self-screen-share (publisher)
/// and remote-screen-share (viewer / subscriber).
class _StreamBanner extends StatelessWidget {
  const _StreamBanner({
    this.containerKey,
    required this.title,
    this.badge,
    required this.actions,
    this.content,
    this.contentHeight,
  });

  final Key? containerKey;
  final String title;
  final Widget? badge;
  final List<Widget> actions;
  final Widget? content;
  final double? contentHeight;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: SurfaceCard(
        key: containerKey,
        shape: AppShape.md,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: ShapeDecoration(
                      color: scheme.primaryContainer,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: Radii.smallAll,
                      ),
                    ),
                    child: Icon(
                      Icons.screen_share_rounded,
                      size: IconSizes.state,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (badge != null) ...[const SizedBox(width: 8), badge!],
                  for (final action in actions) ...[
                    const SizedBox(width: 4),
                    action,
                  ],
                ],
              ),
            ),
            if (content != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: ClipRSuperellipse(
                  borderRadius: AppRadius.md,
                  child: SizedBox(height: contentHeight, child: content!),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StreamPublisherBanner extends ConsumerWidget {
  const _StreamPublisherBanner({
    required this.publisher,
    this.explicitView,
    this.stageHeight,
  });

  final StreamPublisherState publisher;
  final SessionView? explicitView;
  final double? stageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final publisherController = ref.read(streamPublisherProvider.notifier);
    final renderer = publisher.renderer;
    final sourceLabel =
        publisher.sourceName != null && publisher.sourceName!.trim().isNotEmpty
        ? publisher.sourceName!
        : l10n.streamSharing;

    final viewportHeight = MediaQuery.sizeOf(context).height;
    final previewHeight =
        stageHeight ??
        math.min(216.0, math.max(100.0, (viewportHeight - 290.0) * 0.45));

    return _StreamBanner(
      containerKey: const ValueKey('stream-publisher-banner'),
      title: '${l10n.streamPublishing} · $sourceLabel',
      badge: _PublisherViewerCountTrigger(
        viewerCount: publisher.viewerCount,
        explicitView: explicitView,
      ),
      actions: [
        if (publisher.isSharing &&
            publisher.hasAudio &&
            !publisher.isAudioEnded)
          ElasticButton(
            child: IconButton(
              key: const ValueKey('stream-publisher-audio-mute-toggle'),
              onPressed: publisherController.toggleAudioMute,
              icon: Icon(
                publisher.isAudioMuted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                size: IconSizes.medium,
                color: publisher.isAudioMuted
                    ? scheme.error
                    : scheme.onSurfaceVariant,
                semanticLabel: publisher.isAudioMuted
                    ? l10n.streamPublisherUnmuteAudio
                    : l10n.streamPublisherMuteAudio,
              ),
            ),
          ),
        if (renderer != null)
          IconButton(
            key: const ValueKey('stream-publisher-preview-toggle'),
            onPressed: publisherController.togglePreviewExpanded,
            icon: Icon(
              publisher.isPreviewExpanded
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded,
              size: IconSizes.medium,
              color: scheme.onSurfaceVariant,
              semanticLabel: publisher.isPreviewExpanded
                  ? l10n.streamPreviewHide
                  : l10n.streamPreviewShow,
            ),
          ),
      ],
      contentHeight: previewHeight,
      content: publisher.isPreviewExpanded && renderer != null
          ? DecoratedBox(
              key: const ValueKey('stream-publisher-preview-stage'),
              decoration: const BoxDecoration(color: Color(0xFF0A0D12)),
              child: ValueListenableBuilder<RTCVideoValue>(
                valueListenable: renderer,
                builder: (context, videoValue, _) {
                  return RTCVideoView(
                    renderer,
                    key: ValueKey((
                      renderer.textureId,
                      renderer.renderVideo,
                      videoValue.width,
                      videoValue.height,
                    )),
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                  );
                },
              ),
            )
          : null,
    );
  }
}

class _RemoteStreamBanner extends ConsumerStatefulWidget {
  const _RemoteStreamBanner({
    super.key,
    required this.view,
    required this.stream,
    required this.viewer,
    required this.isWatching,
    this.stageHeight,
    this.onVideoCanvasBuild,
  });

  final SessionView? view;
  final StreamView stream;
  final StreamViewerState viewer;
  final bool isWatching;
  final double? stageHeight;
  final VoidCallback? onVideoCanvasBuild;

  @override
  ConsumerState<_RemoteStreamBanner> createState() =>
      _RemoteStreamBannerState();
}

class _RemoteStreamBannerState extends ConsumerState<_RemoteStreamBanner> {
  final OverlayPortalController _overlayController = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    _syncOverlay(widget.isWatching && widget.viewer.isFullScreen);
  }

  @override
  void didUpdateWidget(covariant _RemoteStreamBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    final fullScreen = widget.isWatching && widget.viewer.isFullScreen;
    final oldFullScreen = oldWidget.isWatching && oldWidget.viewer.isFullScreen;
    if (fullScreen != oldFullScreen) {
      _syncOverlay(fullScreen);
    }
  }

  void _syncOverlay(bool fullScreen) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (fullScreen && !_overlayController.isShowing) {
        _overlayController.show();
      } else if (!fullScreen && _overlayController.isShowing) {
        _overlayController.hide();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final sessionController = ref.read(sessionViewProvider.notifier);
    final viewerController = ref.read(streamViewerProvider.notifier);
    final stream = widget.stream;
    final viewer = widget.viewer;
    final isWatching = widget.isWatching;
    final clientId = stream.clientId != 0
        ? stream.clientId
        : viewer.sourceClientId;
    final explicitView = widget.view;
    final nickname = explicitView != null
        ? _lookupClientNickname(explicitView.clients, clientId)
        : (clientId != null && clientId != 0
              ? ref.watch(
                  sessionViewProvider.select(
                    (v) => _lookupClientNickname(v.clients, clientId),
                  ),
                )
              : null);
    final publisherName = _formatPublisherName(
      nickname: nickname,
      stream: stream,
      clientId: clientId,
    );

    final viewportSize = MediaQuery.sizeOf(context);
    final viewportHeight = viewportSize.height;
    final compact = viewportSize.width < Breakpoints.compact;
    final stageHeight =
        widget.stageHeight ??
        math.min(216.0, math.max(100.0, (viewportHeight - 290.0) * 0.45));

    final title = isWatching
        ? '${l10n.streamWatching} · $publisherName'
        : '$publisherName · ${l10n.streamSharing}';

    final actions = isWatching
        ? <Widget>[
            if (stream.hasAudio)
              _StreamVolumeControl(
                muteButtonKey: const ValueKey('stream-mute-toggle'),
                sliderKey: const ValueKey('stream-volume-slider'),
                volume: viewer.volume,
                isMuted: viewer.isMuted,
                sliderWidth: compact ? 64.0 : 88.0,
                useElasticMuteButton: true,
                onToggleMute: () => unawaited(viewerController.toggleMute()),
                onVolumeChanged: (value) =>
                    unawaited(viewerController.setVolume(value)),
              ),
            ElasticButton(
              child: IconButton(
                key: const ValueKey('stream-fullscreen-toggle'),
                onPressed: viewerController.toggleFullScreen,
                icon: Icon(
                  viewer.isFullScreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  size: IconSizes.medium,
                  color: scheme.onSurfaceVariant,
                  semanticLabel: viewer.isFullScreen
                      ? l10n.streamExitFullscreen
                      : l10n.streamFullscreen,
                ),
              ),
            ),
            ElasticButton(
              child: IconButton(
                key: const ValueKey('stream-close-button'),
                onPressed: () =>
                    sessionController.leaveStream(viewer.streamId ?? stream.id),
                icon: Icon(
                  Icons.close_rounded,
                  size: IconSizes.medium,
                  color: scheme.onSurfaceVariant,
                  semanticLabel: l10n.streamStopWatching,
                ),
              ),
            ),
          ]
        : <Widget>[
            ElasticButton(
              child: IconButton(
                key: ValueKey('stream-watch-${stream.id}'),
                onPressed: () => sessionController.watchStream(stream),
                icon: Icon(
                  Icons.visibility_rounded,
                  size: IconSizes.medium,
                  color: scheme.onSurfaceVariant,
                  semanticLabel: l10n.streamWatch,
                ),
              ),
            ),
          ];

    final banner = _StreamBanner(
      containerKey: isWatching
          ? const ValueKey('stream-viewer-stage')
          : ValueKey('stream-banner-${stream.id}'),
      title: title,
      actions: actions,
      contentHeight: isWatching && !viewer.isFullScreen ? stageHeight : null,
      content: isWatching && !viewer.isFullScreen
          ? _StreamVideoCanvas(
              renderer: viewer.renderer,
              viewer: viewer,
              connectingLabel: l10n.streamConnecting,
              onToggleQualityOverlay: viewerController.toggleQualityOverlay,
              onBuildProbe: widget.onVideoCanvasBuild,
            )
          : null,
    );

    return OverlayPortal(
      controller: _overlayController,
      overlayLocation: OverlayChildLocation.rootOverlay,
      overlayChildBuilder: (overlayContext) => _StreamFullscreenStage(
        viewer: viewer,
        hasAudio: stream.hasAudio,
        publisherName: publisherName,
        onToggleMute: () => unawaited(viewerController.toggleMute()),
        onVolumeChanged: (value) =>
            unawaited(viewerController.setVolume(value)),
        onToggleQualityOverlay: viewerController.toggleQualityOverlay,
        onExitFullScreen: () =>
            unawaited(viewerController.setFullScreen(false)),
        onCloseStream: () => unawaited(
          sessionController.leaveStream(viewer.streamId ?? stream.id),
        ),
        onVideoCanvasBuild: widget.onVideoCanvasBuild,
      ),
      child: banner,
    );
  }

  static String? _lookupClientNickname(
    List<ClientView> clients,
    int? clientId,
  ) {
    if (clientId == null || clientId == 0) {
      return null;
    }
    for (final client in clients) {
      if (client.id == clientId && client.nickname.trim().isNotEmpty) {
        return client.nickname;
      }
    }
    return null;
  }

  static String _formatPublisherName({
    required String? nickname,
    required StreamView? stream,
    required int? clientId,
  }) {
    if (nickname != null && nickname.trim().isNotEmpty) {
      return nickname;
    }
    if (stream != null && stream.name.trim().isNotEmpty) {
      return stream.name;
    }
    return '#${clientId ?? 0}';
  }
}

class _PublisherViewerCountTrigger extends StatelessWidget {
  const _PublisherViewerCountTrigger({
    required this.viewerCount,
    this.explicitView,
  });

  final int viewerCount;
  final SessionView? explicitView;

  Widget _buildChip(BuildContext context, VoidCallback onTap) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.streamViewerCount(viewerCount);
    return Semantics(
      button: true,
      label: '${l10n.streamViewersTitle}: $label',
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.full,
        look: PressLook.tint,
        onPressed: onTap,
        child: MetaChip(
          key: const ValueKey('stream-publisher-viewer-count'),
          label: label,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (context.isCompact) {
      return _buildChip(
        context,
        () => unawaited(
          showAppModal<void>(
            context,
            title: l10n.streamViewersTitle,
            builder: (modalContext) => _PublisherViewerListBody(
              explicitView: explicitView,
              onAutoClose: () => Navigator.of(modalContext).maybePop(),
            ),
          ),
        ),
      );
    }
    return PopupAnchor(
      bare: true,
      targetBuilder: (open) => _buildChip(context, open),
      popupBuilder: (popupContext) => SurfaceCard(
        key: const ValueKey('stream-publisher-viewer-list'),
        shape: AppShape.md,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: 240,
            maxWidth: 300,
            maxHeight: 320,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: _PublisherViewerListBody(
              explicitView: explicitView,
              showHeader: true,
              onAutoClose: () => Navigator.of(popupContext).maybePop(),
            ),
          ),
        ),
      ),
    );
  }
}

class _PublisherViewerListBody extends ConsumerStatefulWidget {
  const _PublisherViewerListBody({
    this.explicitView,
    this.showHeader = false,
    required this.onAutoClose,
  });

  final SessionView? explicitView;
  final bool showHeader;
  final VoidCallback onAutoClose;

  @override
  ConsumerState<_PublisherViewerListBody> createState() =>
      _PublisherViewerListBodyState();
}

class _PublisherViewerListBodyState
    extends ConsumerState<_PublisherViewerListBody> {
  bool _autoClosed = false;

  void _triggerAutoClose() {
    if (_autoClosed || !mounted) return;
    _autoClosed = true;
    widget.onAutoClose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<({bool isActive, int count})>(
      streamPublisherProvider.select(
        (s) => (isActive: s.isActive, count: s.viewerCount),
      ),
      (previous, next) {
        if (!next.isActive ||
            (previous != null && previous.count > 0 && next.count == 0)) {
          _triggerAutoClose();
        }
      },
    );

    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final (:viewerIds, :kickingViewerIds) = ref.watch(
      streamPublisherProvider.select(
        (s) => (viewerIds: s.viewerIds, kickingViewerIds: s.kickingViewerIds),
      ),
    );
    final explicitView = widget.explicitView;
    final List<ClientView> clients = explicitView != null
        ? explicitView.clients
        : ref.watch(sessionViewProvider.select((v) => v.clients));
    final sortedIds = viewerIds.toList()..sort();

    final clientById = <int, ClientView>{
      for (final client in clients) client.id: client,
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
            child: Text(
              '${l10n.streamViewersTitle} (${sortedIds.length})',
              style: context.texts.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (sortedIds.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: Text(
              l10n.streamViewersEmpty,
              textAlign: TextAlign.center,
              style: context.texts.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else
          Flexible(
            child: PrismListView(
              shrinkWrap: true,
              estimatedItemExtent: 48,
              itemCount: sortedIds.length,
              itemBuilder: (context, index) {
                final clid = sortedIds[index];
                final client = clientById[clid];
                final nickname =
                    client != null && client.nickname.trim().isNotEmpty
                    ? client.nickname
                    : '#$clid';
                final uid = client?.uid ?? '';
                final kicking = kickingViewerIds.contains(clid);
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: ListRow(
                    leading: widget.explicitView != null
                        ? ClientAvatar(
                            nickname: nickname,
                            size: AvatarSize.small,
                          )
                        : SessionMemberAvatar(
                            uid: uid,
                            nickname: nickname,
                            size: AvatarSize.small,
                          ),
                    title: Text(
                      nickname,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: kicking
                        ? const SizedBox(
                            width: Sizes.touch,
                            height: Sizes.touch,
                            child: Center(child: ActivityIndicator(size: 16)),
                          )
                        : IconButton(
                            key: ValueKey('stream-viewer-kick-$clid'),
                            onPressed: () => unawaited(
                              ref
                                  .read(streamPublisherProvider.notifier)
                                  .kickViewer(clid),
                            ),
                            icon: Icon(
                              Icons.person_remove_rounded,
                              size: IconSizes.medium,
                              color: scheme.onSurfaceVariant,
                              semanticLabel: l10n.streamViewerKick,
                            ),
                          ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _StreamVideoCanvas extends StatelessWidget {
  const _StreamVideoCanvas({
    required this.renderer,
    required this.viewer,
    required this.connectingLabel,
    required this.onToggleQualityOverlay,
    this.onBuildProbe,
  });

  final RTCVideoRenderer? renderer;
  final StreamViewerState viewer;
  final String connectingLabel;
  final VoidCallback onToggleQualityOverlay;
  final VoidCallback? onBuildProbe;

  @override
  Widget build(BuildContext context) {
    onBuildProbe?.call();
    final l10n = AppLocalizations.of(context);
    final activeRenderer = renderer;
    final videoSurface = DecoratedBox(
      decoration: const BoxDecoration(color: Color(0xFF0A0D12)),
      child: activeRenderer != null
          ? ValueListenableBuilder<RTCVideoValue>(
              valueListenable: activeRenderer,
              builder: (context, videoValue, _) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    RTCVideoView(
                      activeRenderer,
                      key: ValueKey((
                        activeRenderer.textureId,
                        activeRenderer.renderVideo,
                        videoValue.width,
                        videoValue.height,
                      )),
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                      placeholderBuilder: (_) =>
                          _ConnectingPlaceholder(label: connectingLabel),
                    ),
                    if (viewer.isConnecting && !viewer.hasVideo)
                      _ConnectingPlaceholder(label: connectingLabel),
                  ],
                );
              },
            )
          : _ConnectingPlaceholder(label: connectingLabel),
    );

    return ContextMenuRegion(
      menuItems: [
        PopupMenuItem(
          label: l10n.streamQualityStats,
          checked: viewer.showQualityOverlay,
          onPressed: onToggleQualityOverlay,
        ),
      ],
      child: Stack(
        fit: StackFit.expand,
        children: [
          videoSurface,
          if (viewer.showQualityOverlay)
            const Positioned(top: 10, left: 10, child: _StreamQualityOverlay()),
        ],
      ),
    );
  }
}

/// 隔离于视频画布之外的 1 Hz 流质量信息叶节点：仅订阅 `streamQualityStatsProvider`，
/// 且包裹 `IgnorePointer` 以免遮挡右键菜单与全屏手势。
class _StreamQualityOverlay extends ConsumerStatefulWidget {
  const _StreamQualityOverlay();

  @override
  ConsumerState<_StreamQualityOverlay> createState() =>
      _StreamQualityOverlayState();
}

class _StreamQualityOverlayState extends ConsumerState<_StreamQualityOverlay> {
  bool? _lastTickerEnabled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (_lastTickerEnabled != enabled) {
      _lastTickerEnabled = enabled;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref
            .read(streamViewerProvider.notifier)
            .setQualityOverlayTickerEnabled(enabled);
      });
    }
  }

  static String _formatBitrate(double kbps) {
    if (kbps >= 1000.0) {
      return '${(kbps / 1000.0).toStringAsFixed(1)} Mbps';
    }
    return '${kbps.round()} kbps';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final stats = ref.watch(streamQualityStatsProvider);
    final resolution = stats?.width != null && stats?.height != null
        ? '${stats!.width}×${stats.height}'
        : '—';
    final fps = stats?.fps != null ? '${stats!.fps!.round()} fps' : '—';
    final bitrate = stats?.bitrateKbps != null
        ? _formatBitrate(stats!.bitrateKbps!)
        : '—';
    final packetLoss = stats?.packetLossPercent != null
        ? '${stats!.packetLossPercent!.toStringAsFixed(1)}%'
        : '—';
    final codec = stats?.codec ?? '—';

    final labelStyle = context.texts.labelSmall?.copyWith(
      color: Colors.white70,
      fontSize: 11,
    );
    final valueStyle = context.texts.labelSmall?.copyWith(
      color: Colors.white,
      fontSize: 11,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget statRow(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 68, child: Text(label, style: labelStyle)),
          Text(value, style: valueStyle),
        ],
      ),
    );

    return RepaintBoundary(
      child: IgnorePointer(
        child: Semantics(
          liveRegion: false,
          label: l10n.streamQualityStats,
          child: DecoratedBox(
            key: const ValueKey('stream-quality-overlay'),
            decoration: ShapeDecoration(
              color: const Color(0xCC0D1117),
              shape: RoundedSuperellipseBorder(
                borderRadius: Radii.smallAll,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  statRow(l10n.streamQualityResolution, resolution),
                  statRow(l10n.streamQualityFps, fps),
                  statRow(l10n.streamQualityBitrate, bitrate),
                  statRow(l10n.streamQualityPacketLoss, packetLoss),
                  statRow(l10n.streamQualityCodec, codec),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StreamFullscreenStage extends StatelessWidget {
  const _StreamFullscreenStage({
    required this.viewer,
    required this.hasAudio,
    required this.publisherName,
    required this.onToggleMute,
    required this.onVolumeChanged,
    required this.onToggleQualityOverlay,
    required this.onExitFullScreen,
    required this.onCloseStream,
    this.onVideoCanvasBuild,
  });

  final StreamViewerState viewer;
  final bool hasAudio;
  final String publisherName;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleQualityOverlay;
  final VoidCallback onExitFullScreen;
  final VoidCallback onCloseStream;
  final VoidCallback? onVideoCanvasBuild;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.compact;

    return Positioned.fill(
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): onExitFullScreen,
        },
        child: Focus(
          autofocus: true,
          child: Material(
            key: const ValueKey('stream-fullscreen-stage'),
            color: const Color(0xFF0A0D12),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _StreamVideoCanvas(
                  renderer: viewer.renderer,
                  viewer: viewer,
                  connectingLabel: l10n.streamConnecting,
                  onToggleQualityOverlay: onToggleQualityOverlay,
                  onBuildProbe: onVideoCanvasBuild,
                ),
                SafeArea(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 12 : 24,
                        0,
                        compact ? 12 : 24,
                        24,
                      ),
                      child: DecoratedBox(
                        key: const ValueKey('stream-fullscreen-controls'),
                        decoration: ShapeDecoration(
                          color: const Color(0xD914181F),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: Radii.pillAll,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 8 : 14,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.screen_share_rounded,
                                size: IconSizes.medium,
                                color: scheme.primary,
                              ),
                              SizedBox(width: compact ? 6 : 8),
                              Flexible(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 280,
                                  ),
                                  child: Text(
                                    '${l10n.streamWatching} · $publisherName',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.texts.bodyMedium?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              SizedBox(width: compact ? 6 : 12),
                              Container(
                                width: 1,
                                height: 18,
                                color: Colors.white24,
                              ),
                              const SizedBox(width: 4),
                              if (hasAudio)
                                _StreamVolumeControl(
                                  muteButtonKey: const ValueKey(
                                    'stream-fullscreen-mute-toggle',
                                  ),
                                  sliderKey: const ValueKey(
                                    'stream-fullscreen-volume-slider',
                                  ),
                                  volume: viewer.volume,
                                  isMuted: viewer.isMuted,
                                  sliderWidth: compact ? 48.0 : 96.0,
                                  onDarkOverlay: true,
                                  onToggleMute: onToggleMute,
                                  onVolumeChanged: onVolumeChanged,
                                ),
                              IconButton(
                                key: const ValueKey(
                                  'stream-fullscreen-stats-toggle',
                                ),
                                onPressed: onToggleQualityOverlay,
                                icon: Icon(
                                  Icons.query_stats_rounded,
                                  size: IconSizes.medium,
                                  color: viewer.showQualityOverlay
                                      ? scheme.primary
                                      : Colors.white70,
                                  semanticLabel: viewer.showQualityOverlay
                                      ? l10n.streamQualityStatsHide
                                      : l10n.streamQualityStatsShow,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey(
                                  'stream-fullscreen-exit-button',
                                ),
                                onPressed: onExitFullScreen,
                                icon: Icon(
                                  Icons.fullscreen_exit_rounded,
                                  size: IconSizes.medium,
                                  color: Colors.white70,
                                  semanticLabel: l10n.streamExitFullscreen,
                                ),
                              ),
                              IconButton(
                                key: const ValueKey(
                                  'stream-fullscreen-close-button',
                                ),
                                onPressed: onCloseStream,
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: IconSizes.medium,
                                  color: Colors.white70,
                                  semanticLabel: l10n.streamStopWatching,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StreamVolumeControl extends StatelessWidget {
  const _StreamVolumeControl({
    required this.muteButtonKey,
    required this.sliderKey,
    required this.volume,
    required this.isMuted,
    required this.sliderWidth,
    required this.onToggleMute,
    required this.onVolumeChanged,
    this.useElasticMuteButton = false,
    this.onDarkOverlay = false,
  });

  final Key muteButtonKey;
  final Key sliderKey;
  final double volume;
  final bool isMuted;
  final double sliderWidth;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final bool useElasticMuteButton;
  final bool onDarkOverlay;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final clampedVolume = volume.clamp(0.0, 1.0).toDouble();
    final volumeIcon = isMuted
        ? Icons.volume_off_rounded
        : clampedVolume < 0.5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;

    Widget muteButton = IconButton(
      key: muteButtonKey,
      onPressed: onToggleMute,
      icon: Icon(
        volumeIcon,
        size: IconSizes.medium,
        color: isMuted
            ? scheme.error
            : onDarkOverlay
            ? Colors.white70
            : scheme.onSurfaceVariant,
        semanticLabel: isMuted ? l10n.streamUnmute : l10n.streamMute,
      ),
    );
    if (useElasticMuteButton) {
      muteButton = ElasticButton(child: muteButton);
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        muteButton,
        const SizedBox(width: 2),
        SizedBox(
          width: sliderWidth,
          child: MergeSemantics(
            child: Semantics(
              label: l10n.streamVolume,
              child: Slider(
                key: sliderKey,
                value: clampedVolume,
                min: 0.0,
                max: 1.0,
                shape: _CompactVolumeSliderShape(
                  activeColor: onDarkOverlay ? Colors.white : scheme.primary,
                  inactiveColor: onDarkOverlay
                      ? Colors.white.withValues(alpha: 0.24)
                      : scheme.onSurface.withValues(alpha: 0.16),
                  mutedThumbColor: onDarkOverlay
                      ? Colors.white60
                      : scheme.onSurfaceVariant,
                ),
                onChanged: onVolumeChanged,
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

class _CompactVolumeSliderShape extends SliderShape {
  const _CompactVolumeSliderShape({
    required this.activeColor,
    required this.inactiveColor,
    required this.mutedThumbColor,
  });

  final Color activeColor;
  final Color inactiveColor;
  final Color mutedThumbColor;

  static const _trackHeight = 4.0;
  static const _restThumb = 10.0;
  static const _activeThumb = 12.0;

  @override
  double get height => 28.0;

  @override
  double get thumbInset => _activeThumb / 2;

  @override
  void paint(
    Canvas canvas,
    Size size, {
    required double value,
    required double activation,
    required bool enabled,
    required int? divisions,
    required TextDirection textDirection,
  }) {
    final ltr = textDirection == TextDirection.ltr;
    final centerY = size.height / 2;
    final trackLeft = thumbInset;
    final trackRight = size.width - thumbInset;
    final travel = math.max(0.0, trackRight - trackLeft);
    final thumbX = trackLeft + travel * (ltr ? value : 1.0 - value);

    final trackRect = Rect.fromLTRB(
      trackLeft,
      centerY - _trackHeight / 2,
      trackRight,
      centerY + _trackHeight / 2,
    );
    const pillRadius = Radius.circular(AppCorner.full);
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(trackRect, pillRadius),
      Paint()..color = inactiveColor,
    );

    final activeRect = ltr
        ? Rect.fromLTRB(
            trackLeft,
            centerY - _trackHeight / 2,
            thumbX,
            centerY + _trackHeight / 2,
          )
        : Rect.fromLTRB(
            thumbX,
            centerY - _trackHeight / 2,
            trackRight,
            centerY + _trackHeight / 2,
          );
    if (activeRect.width > 0.0) {
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(activeRect, pillRadius),
        Paint()..color = activeColor,
      );
    }

    final thumbSize = _restThumb + (_activeThumb - _restThumb) * activation;
    final thumbRect = Rect.fromCenter(
      center: Offset(thumbX, centerY),
      width: thumbSize,
      height: thumbSize,
    );
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(thumbRect, pillRadius),
      Paint()..color = value <= 0.0 ? mutedThumbColor : activeColor,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CompactVolumeSliderShape &&
          other.activeColor == activeColor &&
          other.inactiveColor == inactiveColor &&
          other.mutedThumbColor == mutedThumbColor;

  @override
  int get hashCode => Object.hash(activeColor, inactiveColor, mutedThumbColor);
}

class _ConnectingPlaceholder extends StatelessWidget {
  const _ConnectingPlaceholder({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 24,
            height: 24,
            child: ActivityIndicator(size: 24),
          ),
          const SizedBox(height: 10),
          Text(
            label,
            style: context.texts.bodySmall?.copyWith(color: Colors.white70),
          ),
        ],
      ),
    );
  }
}
