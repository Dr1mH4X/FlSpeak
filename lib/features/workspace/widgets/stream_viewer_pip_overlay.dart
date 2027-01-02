import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../core/platform/android_app_lifecycle.dart';
import '../../../core/power_mode.dart';
import '../../../core/providers.dart';
import '../../../core/stream_viewer.dart';

typedef _PipConfig = ({bool enabled, int? width, int? height});

const _PipConfig _disabledPipConfig = (
  enabled: false,
  width: null,
  height: null,
);

int? _positiveDimension(double value) {
  if (!value.isFinite || value <= 0) {
    return null;
  }
  final rounded = value.round();
  return rounded > 0 ? rounded : null;
}

/// Syncs Android Picture-in-Picture configuration with the active remote stream
/// viewer and renders a video-only surface while the app is in PiP mode.
class StreamViewerPipOverlay extends ConsumerStatefulWidget {
  const StreamViewerPipOverlay({super.key});

  @override
  ConsumerState<StreamViewerPipOverlay> createState() =>
      _StreamViewerPipOverlayState();
}

class _StreamViewerPipOverlayState
    extends ConsumerState<StreamViewerPipOverlay> {
  bool _androidActive = false;
  late AndroidAppLifecycleGateway _lifecycle;
  late AppPowerModeController _powerModeController;
  ProviderSubscription<({bool isActive, RTCVideoRenderer? renderer})>?
  _viewerSubscription;
  RTCVideoRenderer? _listenedRenderer;
  RTCVideoRenderer? _renderer;
  bool _isActive = false;
  bool _inPip = false;
  bool _syncedPowerModePip = false;
  _PipConfig _lastPipConfig = _disabledPipConfig;

  @override
  void initState() {
    super.initState();
    if (!isAndroidPlatform()) {
      return;
    }
    _androidActive = true;
    _lifecycle = ref.read(androidAppLifecycleProvider);
    _powerModeController = ref.read(appPowerModeProvider.notifier);
    _lifecycle.attachPictureInPictureHandler();
    _inPip = _lifecycle.pictureInPictureMode.value;
    _lifecycle.pictureInPictureMode.addListener(_handlePipModeChanged);

    final initialViewer = ref.read(streamViewerProvider);
    _isActive = initialViewer.isActive;
    _renderer = initialViewer.renderer;
    _attachRendererListener(_renderer);
    _syncPipConfig();

    _viewerSubscription = ref
        .listenManual<({bool isActive, RTCVideoRenderer? renderer})>(
          streamViewerProvider.select(
            (s) => (isActive: s.isActive, renderer: s.renderer),
          ),
          (previous, next) {
            final changed =
                _isActive != next.isActive ||
                !identical(_renderer, next.renderer);
            _isActive = next.isActive;
            _renderer = next.renderer;
            _attachRendererListener(next.renderer);
            _syncPipConfig();
            if (changed && mounted) {
              setState(() {});
            }
          },
        );

    if (_inPip) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncPowerModePip(_inPip);
      });
    }
  }

  @override
  void dispose() {
    if (_androidActive) {
      _viewerSubscription?.close();
      _viewerSubscription = null;
      _detachRendererListener();
      _lifecycle.pictureInPictureMode.removeListener(_handlePipModeChanged);
      if (_lastPipConfig.enabled) {
        _lastPipConfig = _disabledPipConfig;
        unawaited(_lifecycle.setPictureInPictureConfig(enabled: false));
      }
      if (_syncedPowerModePip) {
        _syncedPowerModePip = false;
        _powerModeController.setPictureInPictureMode(false);
      }
    }
    super.dispose();
  }

  void _attachRendererListener(RTCVideoRenderer? renderer) {
    if (identical(_listenedRenderer, renderer)) {
      return;
    }
    _detachRendererListener();
    if (renderer != null) {
      _listenedRenderer = renderer;
      renderer.addListener(_handleRendererValueChanged);
    }
  }

  void _detachRendererListener() {
    final renderer = _listenedRenderer;
    _listenedRenderer = null;
    renderer?.removeListener(_handleRendererValueChanged);
  }

  void _handleRendererValueChanged() {
    _syncPipConfig();
  }

  void _handlePipModeChanged() {
    final next = _lifecycle.pictureInPictureMode.value;
    if (_inPip == next) {
      return;
    }
    _inPip = next;
    _syncPowerModePip(next);
    if (mounted) {
      setState(() {});
    }
  }

  void _syncPowerModePip(bool inPip) {
    if (_syncedPowerModePip == inPip) {
      return;
    }
    _syncedPowerModePip = inPip;
    _powerModeController.setPictureInPictureMode(inPip);
  }

  void _syncPipConfig() {
    final renderer = _renderer;
    final enabled = _isActive && renderer != null;
    final width = enabled ? _positiveDimension(renderer.value.width) : null;
    final height = enabled ? _positiveDimension(renderer.value.height) : null;
    final hasDimensions = enabled && width != null && height != null;
    final next = (
      enabled: enabled,
      width: hasDimensions ? width : null,
      height: hasDimensions ? height : null,
    );
    if (_lastPipConfig == next) {
      return;
    }
    _lastPipConfig = next;
    unawaited(
      _lifecycle.setPictureInPictureConfig(
        enabled: next.enabled,
        width: next.width,
        height: next.height,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final renderer = _renderer;
    if (!isAndroidPlatform() || !_inPip || !_isActive || renderer == null) {
      return const SizedBox.shrink();
    }
    return Positioned.fill(
      child: ColoredBox(
        key: const ValueKey('stream-pip-overlay'),
        color: const Color(0xFF0A0D12),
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
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
            );
          },
        ),
      ),
    );
  }
}
