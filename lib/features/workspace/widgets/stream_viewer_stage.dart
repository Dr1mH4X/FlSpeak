part of 'stream_viewer_pane.dart';

class _StreamVideoCanvas extends StatelessWidget {
  const _StreamVideoCanvas({
    required this.renderer,
    required this.viewer,
    required this.connectingLabel,
    required this.onToggleQualityOverlay,
  });

  final RTCVideoRenderer? renderer;
  final StreamViewerState viewer;
  final String connectingLabel;
  final VoidCallback onToggleQualityOverlay;

  @override
  Widget build(BuildContext context) {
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
  });

  final StreamViewerState viewer;
  final bool hasAudio;
  final String publisherName;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleQualityOverlay;
  final VoidCallback onExitFullScreen;
  final VoidCallback onCloseStream;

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
                                  child: compact
                                      ? Text(
                                          publisherName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.texts.bodyMedium
                                              ?.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        )
                                      : Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                publisherName,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: context.texts.bodyMedium
                                                    ?.copyWith(
                                                      color: Colors.white,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              l10n.streamWatching,
                                              maxLines: 1,
                                              style: context.texts.bodySmall
                                                  ?.copyWith(
                                                    color: Colors.white70,
                                                  ),
                                            ),
                                          ],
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
