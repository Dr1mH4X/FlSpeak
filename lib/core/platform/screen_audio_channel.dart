import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../logging/logger.dart';

/// Native screen-share audio loopback capabilities reported by the current
/// platform and OS version via the `flspeak/screen_audio` host MethodChannel.
@immutable
class ScreenAudioCapabilities {
  const ScreenAudioCapabilities({
    required this.screenAudioSupported,
    required this.screenAudioExcludesSelf,
    required this.windowAudioSupported,
    required this.windowAudioExcludesSelf,
    this.unsupportedReason,
    this.windowUnsupportedReason,
    this.hasAppCaptureRestriction = false,
    this.backend = 'none',
  });

  static const ScreenAudioCapabilities unsupported = ScreenAudioCapabilities(
    screenAudioSupported: false,
    screenAudioExcludesSelf: false,
    windowAudioSupported: false,
    windowAudioExcludesSelf: false,
    unsupportedReason: 'unsupported_platform',
    windowUnsupportedReason: 'unsupported_platform',
    hasAppCaptureRestriction: false,
    backend: 'none',
  );

  factory ScreenAudioCapabilities.fromMap(Map<String, dynamic> map) {
    String? readNullableString(Object? value) {
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    return ScreenAudioCapabilities(
      screenAudioSupported: map['screenAudioSupported'] == true,
      screenAudioExcludesSelf: map['screenAudioExcludesSelf'] == true,
      windowAudioSupported: map['windowAudioSupported'] == true,
      windowAudioExcludesSelf: map['windowAudioExcludesSelf'] == true,
      unsupportedReason: readNullableString(map['unsupportedReason']),
      windowUnsupportedReason: readNullableString(
        map['windowUnsupportedReason'],
      ),
      hasAppCaptureRestriction: map['hasAppCaptureRestriction'] == true,
      backend: readNullableString(map['backend']) ?? 'none',
    );
  }

  final bool screenAudioSupported;
  final bool screenAudioExcludesSelf;
  final bool windowAudioSupported;
  final bool windowAudioExcludesSelf;
  final String? unsupportedReason;
  final String? windowUnsupportedReason;
  final bool hasAppCaptureRestriction;
  final String backend;

  bool get isAnyAudioSupported => screenAudioSupported || windowAudioSupported;

  bool supportsSourceType(SourceType sourceType) => switch (sourceType) {
    SourceType.Screen => screenAudioSupported,
    SourceType.Window => windowAudioSupported,
  };

  bool excludesSelfForSourceType(SourceType sourceType) => switch (sourceType) {
    SourceType.Screen => screenAudioExcludesSelf,
    SourceType.Window => windowAudioExcludesSelf,
  };

  String? unsupportedReasonForSourceType(SourceType sourceType) =>
      switch (sourceType) {
        SourceType.Screen => unsupportedReason,
        SourceType.Window => windowUnsupportedReason,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScreenAudioCapabilities &&
          other.screenAudioSupported == screenAudioSupported &&
          other.screenAudioExcludesSelf == screenAudioExcludesSelf &&
          other.windowAudioSupported == windowAudioSupported &&
          other.windowAudioExcludesSelf == windowAudioExcludesSelf &&
          other.unsupportedReason == unsupportedReason &&
          other.windowUnsupportedReason == windowUnsupportedReason &&
          other.hasAppCaptureRestriction == hasAppCaptureRestriction &&
          other.backend == backend;

  @override
  int get hashCode => Object.hash(
    screenAudioSupported,
    screenAudioExcludesSelf,
    windowAudioSupported,
    windowAudioExcludesSelf,
    unsupportedReason,
    windowUnsupportedReason,
    hasAppCaptureRestriction,
    backend,
  );
}

/// Dart [MediaStreamTrack] handle wrapping a native audio track registered in
/// `FlutterWebRTCPlugin.localTracks` by the macOS host `flspeak/screen_audio`
/// channel. Uses only public `flutter_webrtc` APIs so `addTransceiver`,
/// `enabled`, and `stop` work against unmodified upstream `flutter_webrtc`.
class HostScreenAudioTrack extends MediaStreamTrack {
  HostScreenAudioTrack({
    required this.id,
    required this.label,
    this.kind = 'audio',
    bool enabled = true,
    Future<void> Function(String trackId, bool enabled)? onSetEnabled,
    Future<void> Function(String trackId)? onStop,
  }) : _enabled = enabled,
       _muted = !enabled,
       _setEnabledHook = onSetEnabled,
       _stopHook = onStop;

  @override
  final String id;

  @override
  final String label;

  @override
  final String kind;

  final Future<void> Function(String trackId, bool enabled)? _setEnabledHook;
  final Future<void> Function(String trackId)? _stopHook;

  bool _enabled;
  bool _muted;
  bool _stopped = false;

  @override
  bool get enabled => _enabled;

  @override
  set enabled(bool value) {
    if (_stopped) return;
    _enabled = value;
    _muted = !value;
    final setter = _setEnabledHook;
    if (setter != null) {
      unawaited(setter(id, value));
    } else {
      unawaited(_setNativeTrackEnabled(id, value));
    }
    if (kind == 'audio') {
      if (_muted) {
        onMute?.call();
      } else {
        onUnMute?.call();
      }
    }
  }

  @override
  bool get muted => _muted;

  @override
  Map<String, dynamic> getSettings() => const <String, dynamic>{};

  @override
  Future<void> applyConstraints([Map<String, dynamic>? constraints]) async {}

  @override
  Future<void> dispose() => stop();

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _enabled = false;
    _muted = true;
    final stopper = _stopHook;
    if (stopper != null) {
      await stopper(id);
      return;
    }
    try {
      await WebRTC.invokeMethod<void, dynamic>(
        'trackDispose',
        <String, dynamic>{'trackId': id},
      );
    } catch (e) {
      // Track may already have been released by stopScreenAudioCapture.
      logDebug(
        'Ignored screen audio track dispose error',
        target: 'stream',
        error: e,
      );
    }
  }

  static Future<void> _setNativeTrackEnabled(
    String trackId,
    bool enabled,
  ) async {
    try {
      await WebRTC.invokeMethod<void, dynamic>(
        'mediaStreamTrackSetEnable',
        <String, dynamic>{
          'trackId': trackId,
          'enabled': enabled,
          'peerConnectionId': 'local',
        },
      );
    } catch (e) {
      // Ignore if native track has already been disposed.
      logDebug(
        'Ignored screen audio track enable error',
        target: 'stream',
        error: e,
      );
    }
  }
}

/// Host MethodChannel bridge (`flspeak/screen_audio`) for querying native
/// screen-share audio capabilities across desktop platforms and managing
/// macOS ScreenCaptureKit audio capture lifecycle.
class ScreenAudioChannel {
  const ScreenAudioChannel({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const String channelName = 'flspeak/screen_audio';

  static const MethodChannel _defaultChannel = MethodChannel(channelName);

  final MethodChannel _channel;

  Future<ScreenAudioCapabilities> getCapabilities() async {
    if (kIsWeb) {
      return ScreenAudioCapabilities.unsupported;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'getScreenAudioCapabilities',
      );
      if (raw is! Map) {
        return ScreenAudioCapabilities.unsupported;
      }
      final map = <String, dynamic>{
        for (final entry in raw.entries) entry.key.toString(): entry.value,
      };
      return ScreenAudioCapabilities.fromMap(map);
    } on MissingPluginException {
      return ScreenAudioCapabilities.unsupported;
    } on PlatformException catch (e) {
      logWarn(
        'Screen audio capabilities query failed',
        target: 'stream',
        fields: <String, dynamic>{
          'operation': 'getScreenAudioCapabilities',
          'code': e.code,
          'message': e.message,
        },
        error: e,
      );
      return ScreenAudioCapabilities.unsupported;
    }
  }

  Future<MediaStreamTrack?> startMacOsScreenAudioCapture({
    required String sourceId,
    required SourceType sourceType,
    required String streamId,
  }) async {
    if (kIsWeb) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'startScreenAudioCapture',
        <String, dynamic>{
          'sourceId': sourceId,
          'sourceType': sourceType == SourceType.Window ? 'window' : 'screen',
          'streamId': streamId,
        },
      );
      if (raw is! Map) {
        return null;
      }
      final trackId = raw['trackId']?.toString().trim() ?? '';
      if (trackId.isEmpty) {
        return null;
      }
      final label = raw['label']?.toString() ?? trackId;
      final kind = raw['kind']?.toString() ?? 'audio';
      final enabled = raw['enabled'] is bool ? raw['enabled'] as bool : true;
      return HostScreenAudioTrack(
        id: trackId,
        label: label,
        kind: kind,
        enabled: enabled,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      logWarn(
        'Screen audio capture start failed',
        target: 'stream',
        fields: <String, dynamic>{
          'operation': 'startScreenAudioCapture',
          'code': e.code,
          'message': e.message,
          'source_type': sourceType.name,
        },
        error: e,
      );
      return null;
    }
  }

  Future<void> stopMacOsScreenAudioCapture({String? trackId}) async {
    if (kIsWeb) {
      return;
    }
    try {
      await _channel.invokeMethod<dynamic>(
        'stopScreenAudioCapture',
        <String, dynamic>{'trackId': trackId},
      );
    } on MissingPluginException {
      // Host platform does not register macOS screen audio capture.
    } on PlatformException catch (e) {
      // Cleanup errors during teardown do not change the outcome.
      logWarn(
        'Screen audio capture stop failed',
        target: 'stream',
        fields: <String, dynamic>{
          'operation': 'stopScreenAudioCapture',
          'code': e.code,
          'message': e.message,
        },
        error: e,
      );
    }
  }

  void setAudioTrackEndedHandler(void Function(String trackId)? handler) {
    if (kIsWeb) {
      return;
    }
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onAudioTrackEnded') {
        return;
      }
      final args = call.arguments;
      final trackId = args is Map ? args['trackId']?.toString() : null;
      if (trackId != null && trackId.isNotEmpty) {
        logDebug(
          'Native screen audio track ended notification',
          target: 'stream',
          fields: <String, dynamic>{'track_id': trackId},
        );
        handler(trackId);
      }
    });
  }
}
