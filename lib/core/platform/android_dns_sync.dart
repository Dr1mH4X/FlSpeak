import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';

import '../logging/logger.dart';
import 'android_app_lifecycle.dart';

/// 同步 Android 活跃网络的 DNS 上游地址到 Rust 解析器。
class AndroidDnsSync {
  AndroidDnsSync._();

  static const MethodChannel _methodChannel = MethodChannel(
    'flspeak/network_dns',
  );
  static const EventChannel _eventChannel = EventChannel(
    'flspeak/network_dns_events',
  );

  static StreamSubscription<dynamic>? _subscription;

  static Future<void> initialize({
    void Function(List<String> servers)? onUpdate,
  }) async {
    if (!isAndroidPlatform()) {
      return;
    }

    final apply =
        onUpdate ?? (servers) => setAndroidDnsServers(servers: servers);

    final available = await _pullInitialDns(apply);
    if (!available) {
      return;
    }

    await _subscription?.cancel();
    _subscription = _eventChannel.receiveBroadcastStream().listen(
      (event) {
        if (event is List) {
          apply(event.whereType<String>().toList(growable: false));
        }
      },
      onError: (Object error) {
        logWarn(
          'failed to observe Android DNS changes',
          target: 'app',
          error: error,
        );
      },
    );
  }

  /// 主动重新读取 Android 当前活跃网络 DNS 并刷新 Rust 解析器缓存（如从休眠/后台恢复前台时）。
  static Future<void> refresh({
    void Function(List<String> servers)? onUpdate,
  }) async {
    if (!isAndroidPlatform()) {
      return;
    }
    final apply =
        onUpdate ?? (servers) => setAndroidDnsServers(servers: servers);
    await _pullInitialDns(apply);
  }

  static Future<bool> _pullInitialDns(
    void Function(List<String> servers) apply,
  ) async {
    try {
      final current = await _methodChannel.invokeListMethod<String>(
        'getDnsServers',
      );
      if (current != null) {
        apply(current);
      }
      return true;
    } on PlatformException catch (error) {
      logWarn(
        'failed to read Android DNS servers',
        target: 'app',
        error: error,
      );
      return true;
    } on MissingPluginException {
      return false;
    }
  }

  @visibleForTesting
  static Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
  }
}
