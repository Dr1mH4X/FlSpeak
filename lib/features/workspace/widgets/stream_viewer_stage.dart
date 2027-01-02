part of 'stream_viewer_pane.dart';

class _StreamVideoCanvas extends StatelessWidget {
  const _StreamVideoCanvas({
    required this.renderer,
    required this.viewer,
    required this.connectingLabel,
    required this.onToggleQualityOverlay,
    this.qualityOverlayTopInset = 10.0,
  });

  final RTCVideoRenderer? renderer;
  final StreamViewerState viewer;
  final String connectingLabel;
  final VoidCallback onToggleQualityOverlay;
  final double qualityOverlayTopInset;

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
            Positioned(
              top: qualityOverlayTopInset,
              left: 10,
              child: const _StreamQualityOverlay(),
            ),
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

/// Delay before hiding fullscreen stream viewer controls after inactivity.
const Duration _fullscreenControlsAutoHideDelay = Duration(seconds: 3);

/// Modifier-only keys that should not wake hidden fullscreen controls (e.g.
/// when switching windows with Cmd+Tab / Alt+Tab).
final Set<LogicalKeyboardKey> _fullscreenModifierKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight,
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.altLeft,
  LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.metaLeft,
  LogicalKeyboardKey.metaRight,
};

class _StreamFullscreenStage extends ConsumerStatefulWidget {
  const _StreamFullscreenStage({
    required this.viewer,
    required this.hasAudio,
    required this.publisherName,
    required this.onToggleMute,
    required this.onVolumeChanged,
    required this.onToggleQualityOverlay,
    this.onSetFullScreenMode,
    required this.onExitFullScreen,
    required this.onCloseStream,
  });

  final StreamViewerState viewer;
  final bool hasAudio;
  final String publisherName;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleQualityOverlay;
  final ValueChanged<StreamFullScreenMode>? onSetFullScreenMode;
  final VoidCallback onExitFullScreen;
  final VoidCallback onCloseStream;

  @override
  ConsumerState<_StreamFullscreenStage> createState() =>
      _StreamFullscreenStageState();
}

class _StreamFullscreenStageState
    extends ConsumerState<_StreamFullscreenStage> {
  final ValueNotifier<bool> _controlsVisible = ValueNotifier<bool>(true);
  final Set<int> _activeControlPointers = <int>{};
  ProviderSubscription<AppPowerMode>? _powerModeSubscription;
  Timer? _hideTimer;
  Offset? _lastHoverPosition;
  bool _pointerOverControls = false;
  bool _isForeground = true;
  bool _tickerEnabled = false;

  bool get _isActiveForAutoHide => _isForeground && _tickerEnabled;

  @override
  void initState() {
    super.initState();
    _isForeground = ref.read(appPowerModeProvider) == AppPowerMode.foreground;
    _powerModeSubscription = ref.listenManual<AppPowerMode>(
      appPowerModeProvider,
      (previous, next) {
        final foreground = next == AppPowerMode.foreground;
        if (_isForeground == foreground) return;
        _isForeground = foreground;
        if (!foreground) {
          _cancelHideTimer();
        } else {
          _scheduleHideIfAllowed();
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (_tickerEnabled == enabled) return;
    _tickerEnabled = enabled;
    if (!enabled) {
      _cancelHideTimer();
    } else {
      _scheduleHideIfAllowed();
    }
  }

  @override
  void dispose() {
    _cancelHideTimer();
    _powerModeSubscription?.close();
    _powerModeSubscription = null;
    _controlsVisible.dispose();
    super.dispose();
  }

  void _cancelHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  void _scheduleHideIfAllowed() {
    _cancelHideTimer();
    if (!_controlsVisible.value ||
        _pointerOverControls ||
        _activeControlPointers.isNotEmpty ||
        !_isActiveForAutoHide) {
      return;
    }
    _hideTimer = Timer(_fullscreenControlsAutoHideDelay, _hideControls);
  }

  void _showControlsAndScheduleHide() {
    if (!_controlsVisible.value) {
      _controlsVisible.value = true;
    }
    _scheduleHideIfAllowed();
  }

  void _hideControls() {
    _cancelHideTimer();
    if (!mounted) return;
    if (_pointerOverControls || _activeControlPointers.isNotEmpty) {
      return;
    }
    if (_controlsVisible.value) {
      _controlsVisible.value = false;
    }
  }

  void _handleCanvasTap() {
    if (_controlsVisible.value) {
      _cancelHideTimer();
      _controlsVisible.value = false;
    } else {
      _showControlsAndScheduleHide();
    }
  }

  void _handleStagePointerEnter(PointerEnterEvent event) {
    _lastHoverPosition = event.position;
    _showControlsAndScheduleHide();
  }

  void _handleStagePointerHover(PointerHoverEvent event) {
    final previous = _lastHoverPosition;
    // Ignore synthetic zero-delta hover events emitted when the cursor hides.
    if (previous != null && (event.position - previous).distanceSquared < 1.0) {
      return;
    }
    _lastHoverPosition = event.position;
    _showControlsAndScheduleHide();
  }

  void _handleStagePointerExit(PointerExitEvent event) {
    _lastHoverPosition = null;
    _pointerOverControls = false;
    _scheduleHideIfAllowed();
  }

  void _handleControlsPointerEnter() {
    _pointerOverControls = true;
    _cancelHideTimer();
  }

  void _handleControlsPointerExit() {
    _pointerOverControls = false;
    _scheduleHideIfAllowed();
  }

  void _handleControlsPointerDown(PointerDownEvent event) {
    _activeControlPointers.add(event.pointer);
    _cancelHideTimer();
    if (!_controlsVisible.value) {
      _controlsVisible.value = true;
    }
  }

  void _handleControlsPointerEnd(PointerEvent event) {
    _activeControlPointers.remove(event.pointer);
    _scheduleHideIfAllowed();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey != LogicalKeyboardKey.escape &&
        !_fullscreenModifierKeys.contains(event.logicalKey)) {
      _showControlsAndScheduleHide();
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.compact;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final animationDuration = reducedMotion
        ? Duration.zero
        : Motion.effectsDefault;
    final isWindowFullScreen = widget.viewer.isWindowFullScreen;
    final onSetFullScreenMode = widget.onSetFullScreenMode;
    final windowControls = ViewScope.windowControlsOf(context);
    final qualityOverlayTopInset = windowControls.isEmpty
        ? 10.0
        : windowControls.height + 10.0;

    final controlsCapsule = MouseRegion(
      onEnter: (_) => _handleControlsPointerEnter(),
      onExit: (_) => _handleControlsPointerExit(),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handleControlsPointerDown,
        onPointerUp: _handleControlsPointerEnd,
        onPointerCancel: _handleControlsPointerEnd,
        child: DecoratedBox(
          key: const ValueKey('stream-fullscreen-controls'),
          decoration: ShapeDecoration(
            color: const Color(0xD914181F),
            shape: RoundedSuperellipseBorder(
              borderRadius: Radii.pillAll,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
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
                    constraints: const BoxConstraints(maxWidth: 280),
                    child: compact
                        ? Text(
                            widget.publisherName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.bodyMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  widget.publisherName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.texts.bodyMedium?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                l10n.streamWatching,
                                maxLines: 1,
                                style: context.texts.bodySmall?.copyWith(
                                  color: Colors.white70,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
                SizedBox(width: compact ? 6 : 12),
                Container(width: 1, height: 18, color: Colors.white24),
                const SizedBox(width: 4),
                if (widget.hasAudio)
                  _StreamVolumeControl(
                    muteButtonKey: const ValueKey(
                      'stream-fullscreen-mute-toggle',
                    ),
                    sliderKey: const ValueKey(
                      'stream-fullscreen-volume-slider',
                    ),
                    volume: widget.viewer.volume,
                    isMuted: widget.viewer.isMuted,
                    sliderWidth: compact ? 48.0 : 96.0,
                    onDarkOverlay: true,
                    onToggleMute: widget.onToggleMute,
                    onVolumeChanged: widget.onVolumeChanged,
                  ),
                IconButton(
                  key: const ValueKey('stream-fullscreen-stats-toggle'),
                  onPressed: widget.onToggleQualityOverlay,
                  icon: Icon(
                    Icons.query_stats_rounded,
                    size: IconSizes.medium,
                    color: widget.viewer.showQualityOverlay
                        ? scheme.primary
                        : Colors.white70,
                    semanticLabel: widget.viewer.showQualityOverlay
                        ? l10n.streamQualityStatsHide
                        : l10n.streamQualityStatsShow,
                  ),
                ),
                if (onSetFullScreenMode != null)
                  IconButton(
                    key: const ValueKey('stream-fullscreen-mode-toggle'),
                    onPressed: () => onSetFullScreenMode(
                      isWindowFullScreen
                          ? StreamFullScreenMode.screen
                          : StreamFullScreenMode.window,
                    ),
                    icon: Icon(
                      isWindowFullScreen
                          ? Icons.fullscreen_rounded
                          : Icons.fit_screen_rounded,
                      size: IconSizes.medium,
                      color: Colors.white70,
                      semanticLabel: isWindowFullScreen
                          ? l10n.streamFullscreen
                          : l10n.streamWindowFullscreen,
                    ),
                  ),
                IconButton(
                  key: const ValueKey('stream-fullscreen-exit-button'),
                  onPressed: widget.onExitFullScreen,
                  icon: Icon(
                    isWindowFullScreen
                        ? Icons.close_fullscreen_rounded
                        : Icons.fullscreen_exit_rounded,
                    size: IconSizes.medium,
                    color: Colors.white70,
                    semanticLabel: isWindowFullScreen
                        ? l10n.streamExitWindowFullscreen
                        : l10n.streamExitFullscreen,
                  ),
                ),
                IconButton(
                  key: const ValueKey('stream-fullscreen-close-button'),
                  onPressed: widget.onCloseStream,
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
    );

    return Positioned.fill(
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape):
              widget.onExitFullScreen,
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Material(
            key: const ValueKey('stream-fullscreen-stage'),
            color: const Color(0xFF0A0D12),
            child: ValueListenableBuilder<bool>(
              valueListenable: _controlsVisible,
              builder: (context, visible, child) => MouseRegion(
                cursor: visible ? MouseCursor.defer : SystemMouseCursors.none,
                onEnter: _handleStagePointerEnter,
                onHover: _handleStagePointerHover,
                onExit: _handleStagePointerExit,
                child: child,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    key: const ValueKey('stream-fullscreen-canvas-tap'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _handleCanvasTap,
                    child: _StreamVideoCanvas(
                      renderer: widget.viewer.renderer,
                      viewer: widget.viewer,
                      connectingLabel: l10n.streamConnecting,
                      onToggleQualityOverlay: widget.onToggleQualityOverlay,
                      qualityOverlayTopInset: qualityOverlayTopInset,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            compact ? 12 : 24,
                            0,
                            compact ? 12 : 24,
                            24,
                          ),
                          child: RepaintBoundary(
                            child: ValueListenableBuilder<bool>(
                              valueListenable: _controlsVisible,
                              builder: (context, visible, child) =>
                                  IgnorePointer(
                                    ignoring: !visible,
                                    child: ExcludeFocus(
                                      excluding: !visible,
                                      child: ExcludeSemantics(
                                        excluding: !visible,
                                        child: AnimatedSlide(
                                          offset: visible || reducedMotion
                                              ? Offset.zero
                                              : const Offset(0, 0.35),
                                          duration: animationDuration,
                                          curve: Motion.effectsDefaultCurve,
                                          child: AnimatedOpacity(
                                            opacity: visible ? 1.0 : 0.0,
                                            duration: animationDuration,
                                            curve: Motion.effectsDefaultCurve,
                                            child: child,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              child: controlsCapsule,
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
