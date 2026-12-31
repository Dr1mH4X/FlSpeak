import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'logging/logger.dart';
import 'platform/android_audio_routing.dart';
import 'providers.dart';

/// 设置页选择音频设备弹窗的返回值；`device == null` 代表跟随系统默认。
class AudioDeviceChoice {
  const AudioDeviceChoice(this.device);

  final AudioDeviceView? device;
}

/// 从 Rust 返回的音频设备列表中解析当前生效的输入/输出设备。
extension AudioDevicesViewSelection on AudioDevicesView {
  AudioDeviceView? get currentInput => _findDevice(inputs, currentInputId);

  AudioDeviceView? get currentOutput => _findDevice(outputs, currentOutputId);

  String? get currentInputName => currentInput?.name;

  String? get currentOutputName => currentOutput?.name;

  AudioDevicesView copyWithSelection({
    String? currentInputId,
    String? currentOutputId,
  }) => AudioDevicesView(
    inputs: inputs,
    outputs: outputs,
    currentInputId: currentInputId,
    currentOutputId: currentOutputId,
  );
}

AudioDeviceView? _findDevice(List<AudioDeviceView> devices, String? id) {
  if (id == null) {
    return null;
  }
  for (final device in devices) {
    if (device.id == id) {
      return device;
    }
  }
  return null;
}

/// 向当前挂载的音频设备控制器广播后端回退通知，避免在未打开语音设置时提前加载设备列表。
final audioDeviceResetBusProvider =
    Provider<StreamController<({bool input, bool output})>>((ref) {
      final controller =
          StreamController<({bool input, bool output})>.broadcast(sync: true);
      ref.onDispose(controller.close);
      return controller;
    });

/// 向当前挂载的音频设备控制器广播设备拓扑变更通知，触发单飞静默刷新。
final audioDeviceChangeBusProvider = Provider<StreamController<void>>((ref) {
  final controller = StreamController<void>.broadcast(sync: true);
  ref.onDispose(controller.close);
  return controller;
});

/// 由 Rust 提供并持久化的音频设备列表与当前选择。
final audioDevicesProvider =
    AsyncNotifierProvider.autoDispose<AudioDevicesController, AudioDevicesView>(
      AudioDevicesController.new,
      retry: (retryCount, error) => null,
    );

class AudioDevicesController extends AsyncNotifier<AudioDevicesView> {
  Future<void> _pending = Future<void>.value();
  bool _refreshing = false;
  bool _refreshDirty = false;
  int _selectionGen = 0;
  int _runId = 0;

  @override
  Future<AudioDevicesView> build() {
    _refreshing = true;
    _refreshDirty = false;
    final runId = ++_runId;
    final resetSub = ref
        .read(audioDeviceResetBusProvider)
        .stream
        .listen(
          (event) => resetFallback(input: event.input, output: event.output),
        );
    final changeSub = ref
        .read(audioDeviceChangeBusProvider)
        .stream
        .listen((_) => unawaited(refresh()));
    ref.onDispose(() {
      if (_runId == runId) {
        _refreshing = false;
        _refreshDirty = false;
      }
      unawaited(resetSub.cancel());
      unawaited(changeSub.cancel());
    });
    return _runInitialLoad(runId);
  }

  /// 单飞静默刷新音频设备列表：保留现有数据避免闪烁，并发变更合并为最多一次补刷。
  Future<void> refresh() async {
    if (!ref.mounted) {
      return;
    }
    if (_refreshing) {
      _refreshDirty = true;
      return;
    }
    _refreshing = true;
    final runId = ++_runId;
    await _drainRefresh(runId);
  }

  Future<AudioDevicesView> _runInitialLoad(int runId) async {
    final startGen = _selectionGen;
    try {
      final next = await ref.read(coreSessionProvider).listAudioDevices();
      if (!ref.mounted || _runId != runId) {
        return next;
      }
      final resolved = _mergeSelection(next, startGen);
      if (_refreshDirty) {
        _refreshDirty = false;
        unawaited(_drainRefreshAfterBuild(runId));
      } else {
        _refreshing = false;
      }
      return resolved;
    } catch (_) {
      if (_refreshDirty && ref.mounted && _runId == runId) {
        _refreshDirty = false;
        unawaited(_drainRefreshAfterBuild(runId));
      } else if (_runId == runId) {
        _refreshing = false;
        _refreshDirty = false;
      }
      rethrow;
    }
  }

  Future<void> _drainRefreshAfterBuild(int runId) async {
    try {
      await future;
    } catch (_) {
      // 首次加载失败后继续执行已排队的补刷。
    }
    if (!ref.mounted || _runId != runId) {
      if (_runId == runId) {
        _refreshing = false;
        _refreshDirty = false;
      }
      return;
    }
    await _drainRefresh(runId);
  }

  Future<void> _drainRefresh(int runId) async {
    try {
      while (ref.mounted && _runId == runId) {
        _refreshDirty = false;
        final startGen = _selectionGen;
        try {
          final next = await ref.read(coreSessionProvider).listAudioDevices();
          if (!ref.mounted || _runId != runId) {
            return;
          }
          state = AsyncData(_mergeSelection(next, startGen));
        } catch (error, stackTrace) {
          if (!ref.mounted || _runId != runId) {
            return;
          }
          if (state.asData?.value == null) {
            state = AsyncError(error, stackTrace);
          } else {
            logWarn(
              'failed to refresh audio devices; keeping previous device list',
              target: 'app',
              fields: const <String, dynamic>{'op': 'list_audio_devices'},
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
        if (!_refreshDirty) {
          return;
        }
      }
    } finally {
      if (_runId == runId) {
        _refreshing = false;
        _refreshDirty = false;
      }
    }
  }

  AudioDevicesView _mergeSelection(AudioDevicesView next, int startGen) {
    if (_selectionGen == startGen) {
      return next;
    }
    final local = state.asData?.value;
    if (local == null) {
      return next;
    }
    return next.copyWithSelection(
      currentInputId: local.currentInputId,
      currentOutputId: local.currentOutputId,
    );
  }

  Future<void> selectInput(AudioDeviceView? device) =>
      _update(updateInput: true, input: device);

  Future<void> selectOutput(AudioDeviceView? device) =>
      _update(updateOutput: true, output: device);

  /// 音频后端因设备失效回退系统默认时，清除对应的本地展示 ID。
  void resetFallback({required bool input, required bool output}) {
    if (!input && !output) {
      return;
    }
    final current = state.asData?.value;
    if (current == null) {
      ref.invalidateSelf();
      return;
    }
    _selectionGen++;
    state = AsyncData(
      current.copyWithSelection(
        currentInputId: input ? null : current.currentInputId,
        currentOutputId: output ? null : current.currentOutputId,
      ),
    );
  }

  Future<void> _serialized(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.catchError((_) {});
    return next;
  }

  Future<void> _update({
    bool updateInput = false,
    AudioDeviceView? input,
    bool updateOutput = false,
    AudioDeviceView? output,
  }) => _serialized(() async {
    if (!ref.mounted) {
      return;
    }
    final current = state.asData?.value ?? await future;
    if (!ref.mounted) {
      return;
    }
    final nextInputId = updateInput ? input?.id : current.currentInputId;
    final nextOutputId = updateOutput ? output?.id : current.currentOutputId;
    await ref
        .read(coreSessionProvider)
        .setAudioDevices(input: nextInputId, output: nextOutputId);
    if (!ref.mounted) {
      return;
    }
    _selectionGen++;
    final latest = state.asData?.value ?? current;
    state = AsyncData(
      latest.copyWithSelection(
        currentInputId: nextInputId,
        currentOutputId: nextOutputId,
      ),
    );
    if (ref.read(androidAudioRoutingProvider).isSupported) {
      ref
          .read(sessionViewProvider.notifier)
          .notifyAndroidAudioDevicesChanged(
            inputDeviceId: nextInputId,
            outputDeviceId: nextOutputId,
          );
    }
  });
}
