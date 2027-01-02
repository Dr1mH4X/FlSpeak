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
import '../../../core/platform/desktop_window.dart';
import '../../../core/power_mode.dart';
import '../../../core/preferences.dart';
import '../../../core/providers.dart';
import '../../../core/stream_publisher.dart';
import '../../../core/stream_viewer.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_motion.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/pane_resizer.dart';
import '../../../widgets/prism.dart';
import 'member_avatar.dart';

part 'stream_viewer_stage.dart';

/// Top workspace section displaying active channel screen shares, the active
/// publisher status banner, and the embedded WebRTC video viewer when watching.
class StreamViewerSection extends ConsumerWidget {
  const StreamViewerSection({this.view, super.key});

  final SessionView? view;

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
    this.leadingSemanticLabel,
    required this.actions,
    this.content,
    this.contentHeight,
  });

  final Key? containerKey;
  final String title;
  final String? leadingSemanticLabel;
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
                  Icon(
                    Icons.screen_share_rounded,
                    size: IconSizes.medium,
                    color: scheme.primary,
                    semanticLabel: leadingSemanticLabel,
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

    final publisherActions = <Widget>[
      _PublisherViewerCountTrigger(
        viewerCount: publisher.viewerCount,
        explicitView: explicitView,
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
            semanticLabel: publisher.isPreviewExpanded
                ? l10n.streamPreviewHide
                : l10n.streamPreviewShow,
          ),
        ),
    ];

    return _StreamBanner(
      containerKey: const ValueKey('stream-publisher-banner'),
      title: sourceLabel,
      leadingSemanticLabel: sourceLabel == l10n.streamSharing
          ? null
          : l10n.streamSharing,
      actions: [
        TonalButtonGroup(
          size: TonalButtonSize.compact,
          children: publisherActions,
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
  });

  final SessionView? view;
  final StreamView stream;
  final StreamViewerState viewer;
  final bool isWatching;
  final double? stageHeight;

  @override
  ConsumerState<_RemoteStreamBanner> createState() =>
      _RemoteStreamBannerState();
}

class _RemoteStreamBannerState extends ConsumerState<_RemoteStreamBanner> {
  final OverlayPortalController _overlayController = OverlayPortalController();
  late final StreamViewerController _viewerController;

  @override
  void initState() {
    super.initState();
    _viewerController = ref.read(streamViewerProvider.notifier);
    if (widget.isWatching) {
      _viewerController.attachVideoSurface();
    }
    _syncOverlay(widget.isWatching && widget.viewer.isFullScreen);
  }

  @override
  void didUpdateWidget(covariant _RemoteStreamBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isWatching != oldWidget.isWatching) {
      if (widget.isWatching) {
        _viewerController.attachVideoSurface();
      } else {
        _viewerController.detachVideoSurface();
      }
    }
    final fullScreen = widget.isWatching && widget.viewer.isFullScreen;
    final oldFullScreen = oldWidget.isWatching && oldWidget.viewer.isFullScreen;
    if (fullScreen != oldFullScreen) {
      _syncOverlay(fullScreen);
    }
  }

  @override
  void dispose() {
    if (widget.isWatching) {
      _viewerController.detachVideoSurface();
    }
    super.dispose();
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
    final isDesktop = isDesktopWindowPlatform();
    final stageHeight =
        widget.stageHeight ??
        math.min(216.0, math.max(100.0, (viewportHeight - 290.0) * 0.45));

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
            TonalButtonGroup(
              size: TonalButtonSize.compact,
              children: [
                if (isDesktop)
                  IconButton(
                    key: const ValueKey('stream-window-fullscreen-toggle'),
                    onPressed: viewerController.toggleWindowFullScreen,
                    icon: Icon(
                      viewer.isWindowFullScreen
                          ? Icons.close_fullscreen_rounded
                          : Icons.fit_screen_rounded,
                      size: IconSizes.medium,
                      semanticLabel: viewer.isWindowFullScreen
                          ? l10n.streamExitWindowFullscreen
                          : l10n.streamWindowFullscreen,
                    ),
                  ),
                IconButton(
                  key: const ValueKey('stream-fullscreen-toggle'),
                  onPressed: viewerController.toggleSystemFullScreen,
                  icon: Icon(
                    viewer.isSystemFullScreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    size: IconSizes.medium,
                    semanticLabel: viewer.isSystemFullScreen
                        ? l10n.streamExitFullscreen
                        : l10n.streamFullscreen,
                  ),
                ),
                IconButton(
                  key: const ValueKey('stream-close-button'),
                  onPressed: () => sessionController.leaveStream(
                    viewer.streamId ?? stream.id,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: IconSizes.medium,
                    semanticLabel: l10n.streamStopWatching,
                  ),
                ),
              ],
            ),
          ]
        : <Widget>[
            TonalButtonTheme(
              size: TonalButtonSize.compact,
              child: ElasticPress(
                child: IconButton(
                  key: ValueKey('stream-watch-${stream.id}'),
                  onPressed: () => sessionController.watchStream(stream),
                  icon: Icon(
                    Icons.visibility_rounded,
                    size: IconSizes.medium,
                    semanticLabel: l10n.streamWatchMember(publisherName),
                  ),
                ),
              ),
            ),
          ];

    final banner = _StreamBanner(
      containerKey: isWatching
          ? const ValueKey('stream-viewer-stage')
          : ValueKey('stream-banner-${stream.id}'),
      title: publisherName,
      actions: actions,
      contentHeight: isWatching && !viewer.isFullScreen ? stageHeight : null,
      content: isWatching && !viewer.isFullScreen
          ? _StreamVideoCanvas(
              renderer: viewer.renderer,
              viewer: viewer,
              connectingLabel: l10n.streamConnecting,
              onToggleQualityOverlay: viewerController.toggleQualityOverlay,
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
        onSetFullScreenMode: isDesktop
            ? (mode) => unawaited(viewerController.setFullScreenMode(mode))
            : null,
        onExitFullScreen: () => unawaited(
          viewerController.setFullScreenMode(StreamFullScreenMode.none),
        ),
        onCloseStream: () => unawaited(
          sessionController.leaveStream(viewer.streamId ?? stream.id),
        ),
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

  Widget _buildTrigger(BuildContext context, VoidCallback onTap) {
    final l10n = AppLocalizations.of(context);
    final label = l10n.streamViewerCount(viewerCount);
    return FilledButton(
      key: const ValueKey('stream-publisher-viewer-count'),
      style: ButtonStyle(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: context.texts.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      onPressed: onTap,
      child: Semantics(
        label: '${l10n.streamViewersTitle}: $label',
        excludeSemantics: true,
        child: Text('$viewerCount', maxLines: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (context.isCompact) {
      return _buildTrigger(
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
      targetBuilder: (open) => _buildTrigger(context, open),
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
