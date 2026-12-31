import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/settings/settings_state.dart';

const _microphone = AudioDeviceView(
  id: 'mic',
  name: 'Microphone',
  isDefault: false,
);
const _speakers = AudioDeviceView(
  id: 'out',
  name: 'Speakers',
  isDefault: false,
);

class _Core extends Fake implements CoreSession {
  _Core({this.initialInputId, this.initialOutputId});

  final String? initialInputId;
  final String? initialOutputId;
  final firstStarted = Completer<void>();
  final firstReply = Completer<void>();
  final calls = <({String? input, String? output})>[];

  @override
  Future<AudioDevicesView> listAudioDevices() async => AudioDevicesView(
    inputs: const [_microphone],
    outputs: const [_speakers],
    currentInputId: initialInputId,
    currentOutputId: initialOutputId,
  );

  @override
  Future<void> setAudioDevices({String? input, String? output}) async {
    calls.add((input: input, output: output));
    if (calls.length == 1) {
      firstStarted.complete();
      await firstReply.future;
    }
  }
}

void main() {
  for (final failFirst in [false, true]) {
    test(
      'concurrent input/output changes merge the latest successful choice, fail=$failFirst',
      () async {
        final core = _Core();
        final container = ProviderContainer(
          overrides: [coreSessionProvider.overrideWithValue(core)],
        );
        addTearDown(container.dispose);
        final sub = container.listen(audioDevicesProvider, (_, _) {});
        addTearDown(sub.close);
        await container.read(audioDevicesProvider.future);
        final controller = container.read(audioDevicesProvider.notifier);
        final input = controller.selectInput(_microphone);
        await core.firstStarted.future;
        final output = controller.selectOutput(_speakers);
        final firstResult = expectLater(
          input,
          failFirst ? throwsA(isA<CoreError>()) : completes,
        );
        if (failFirst) {
          core.firstReply.completeError(
            const CoreError.internal(message: 'input unavailable'),
          );
        } else {
          core.firstReply.complete();
        }
        await firstResult;
        await output;
        expect(core.calls.last, (
          input: failFirst ? null : 'mic',
          output: 'out',
        ));
        final selected = container.read(audioDevicesProvider).asData!.value;
        expect(selected.currentInputId, failFirst ? null : 'mic');
        expect(selected.currentInputName, failFirst ? null : 'Microphone');
        expect(selected.currentOutputId, 'out');
        expect(selected.currentOutputName, 'Speakers');
      },
    );
  }

  test('disposed settings do not apply a queued hardware change', () async {
    final core = _Core();
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    container.listen(audioDevicesProvider, (_, _) {});
    await container.read(audioDevicesProvider.future);
    final controller = container.read(audioDevicesProvider.notifier);
    final input = controller.selectInput(_microphone);
    await core.firstStarted.future;
    final output = controller.selectOutput(_speakers);
    container.dispose();
    core.firstReply.complete();
    await Future.wait([input, output]);
    expect(core.calls, [(input: 'mic', output: null)]);
  });

  test('initial listAudioDevices populates saved current device IDs and names from Rust', () async {
    final core = _Core(initialInputId: 'mic', initialOutputId: 'out');
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);
    final devices = await container.read(audioDevicesProvider.future);
    expect(devices.currentInputId, 'mic');
    expect(devices.currentInputName, 'Microphone');
    expect(devices.currentOutputId, 'out');
    expect(devices.currentOutputName, 'Speakers');
  });

  test('audioDeviceChangeBusProvider silently refreshes without clearing existing data', () async {
    const usbMic = AudioDeviceView(
      id: 'usb-mic',
      name: 'USB Microphone',
      isDefault: false,
    );
    final refreshCompleter = Completer<AudioDevicesView>();
    final core = _QueuedListCore([
      () async =>
          const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
      () => refreshCompleter.future,
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);

    final refreshed = Completer<void>();
    final states = <AsyncValue<AudioDevicesView>>[];
    final sub = container.listen(audioDevicesProvider, (_, next) {
      states.add(next);
      if (next.asData?.value.inputs.length == 2 && !refreshed.isCompleted) {
        refreshed.complete();
      }
    });
    addTearDown(sub.close);

    await container.read(audioDevicesProvider.future);
    states.clear();

    container.read(audioDeviceChangeBusProvider).add(null);
    expect(core.listCalls, 2);
    expect(container.read(audioDevicesProvider).isLoading, isFalse);
    expect(container.read(audioDevicesProvider).asData?.value.inputs, const [
      _microphone,
    ]);

    refreshCompleter.complete(
      const AudioDevicesView(
        inputs: [_microphone, usbMic],
        outputs: [_speakers],
      ),
    );
    await refreshed.future;

    expect(core.listCalls, 2);
    expect(states.any((s) => s.isLoading), isFalse);
    expect(container.read(audioDevicesProvider).asData?.value.inputs, const [
      _microphone,
      usbMic,
    ]);
  });

  test('overlapping change events coalesce into one in-flight and one trailing refresh', () async {
    const mic2 = AudioDeviceView(id: 'mic-2', name: 'Mic 2', isDefault: false);
    const mic3 = AudioDeviceView(id: 'mic-3', name: 'Mic 3', isDefault: false);
    final second = Completer<AudioDevicesView>();
    final third = Completer<AudioDevicesView>();
    final thirdStarted = Completer<void>();
    final core = _QueuedListCore([
      () async =>
          const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
      () => second.future,
      () {
        thirdStarted.complete();
        return third.future;
      },
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);
    final sub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(audioDevicesProvider.future);
    expect(core.listCalls, 1);

    final refreshFuture = container
        .read(audioDevicesProvider.notifier)
        .refresh();
    expect(core.listCalls, 2);

    // Burst multiple overlapping change events while refresh #1 is in flight.
    container.read(audioDeviceChangeBusProvider).add(null);
    container.read(audioDeviceChangeBusProvider).add(null);
    container.read(audioDeviceChangeBusProvider).add(null);
    expect(core.listCalls, 2);

    second.complete(
      const AudioDevicesView(inputs: [_microphone, mic2], outputs: [_speakers]),
    );
    await thirdStarted.future;
    expect(core.listCalls, 3);

    third.complete(
      const AudioDevicesView(
        inputs: [_microphone, mic2, mic3],
        outputs: [_speakers],
      ),
    );
    await refreshFuture;

    expect(core.listCalls, 3);
    expect(container.read(audioDevicesProvider).asData?.value.inputs, const [
      _microphone,
      mic2,
      mic3,
    ]);
  });

  test('refresh failure preserves existing AsyncData', () async {
    final core = _QueuedListCore([
      () async => const AudioDevicesView(
        inputs: [_microphone],
        outputs: [_speakers],
        currentInputId: 'mic',
      ),
      () async => throw const CoreError.internal(message: 'enumeration failed'),
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);
    final sub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(audioDevicesProvider.future);
    await container.read(audioDevicesProvider.notifier).refresh();

    final state = container.read(audioDevicesProvider);
    expect(state.hasError, isFalse);
    expect(state.asData?.value.inputs, const [_microphone]);
    expect(state.asData?.value.currentInputId, 'mic');
  });

  test('concurrent selectInput during in-flight refresh keeps committed selection and updated list', () async {
    const usbMic = AudioDeviceView(
      id: 'usb-mic',
      name: 'USB Microphone',
      isDefault: false,
    );
    final staleRefresh = Completer<AudioDevicesView>();
    final core = _QueuedListCore([
      () async =>
          const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
      () => staleRefresh.future,
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);
    final sub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(audioDevicesProvider.future);
    final controller = container.read(audioDevicesProvider.notifier);

    final refreshFuture = controller.refresh();
    await controller.selectInput(_microphone);
    expect(
      container.read(audioDevicesProvider).asData?.value.currentInputId,
      'mic',
    );

    // Stale snapshot from before selectInput arrives with updated devices.
    staleRefresh.complete(
      const AudioDevicesView(
        inputs: [_microphone, usbMic],
        outputs: [_speakers],
        currentInputId: null,
        currentOutputId: null,
      ),
    );
    await refreshFuture;

    final updated = container.read(audioDevicesProvider).asData!.value;
    expect(updated.inputs, const [_microphone, usbMic]);
    expect(updated.currentInputId, 'mic');
    expect(updated.currentOutputId, isNull);
  });

  test('concurrent resetFallback during in-flight refresh keeps fallback reset and updated list', () async {
    const usbMic = AudioDeviceView(
      id: 'usb-mic',
      name: 'USB Microphone',
      isDefault: false,
    );
    final staleRefresh = Completer<AudioDevicesView>();
    final core = _QueuedListCore([
      () async => const AudioDevicesView(
        inputs: [_microphone],
        outputs: [_speakers],
        currentInputId: 'mic',
        currentOutputId: 'out',
      ),
      () => staleRefresh.future,
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);
    final sub = container.listen(audioDevicesProvider, (_, _) {});
    addTearDown(sub.close);

    await container.read(audioDevicesProvider.future);
    final controller = container.read(audioDevicesProvider.notifier);

    final refreshFuture = controller.refresh();
    controller.resetFallback(input: true, output: false);
    expect(
      container.read(audioDevicesProvider).asData?.value.currentInputId,
      isNull,
    );

    // Stale snapshot still carries old currentInputId='mic' alongside updated list.
    staleRefresh.complete(
      const AudioDevicesView(
        inputs: [usbMic],
        outputs: [_speakers],
        currentInputId: 'mic',
        currentOutputId: 'out',
      ),
    );
    await refreshFuture;

    final updated = container.read(audioDevicesProvider).asData!.value;
    expect(updated.inputs, const [usbMic]);
    expect(updated.currentInputId, isNull);
    expect(updated.currentOutputId, 'out');
  });

  test('disposing container during in-flight refresh completes cleanly without throwing', () async {
    final inflight = Completer<AudioDevicesView>();
    final core = _QueuedListCore([
      () async =>
          const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
      () => inflight.future,
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    container.listen(audioDevicesProvider, (_, _) {});
    await container.read(audioDevicesProvider.future);

    final refreshFuture = container
        .read(audioDevicesProvider.notifier)
        .refresh();
    container.dispose();
    inflight.complete(
      const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
    );
    await expectLater(refreshFuture, completes);
  });

  test('change events during initial build defer to one trailing refresh without clobbering', () async {
    const usbMic = AudioDeviceView(
      id: 'usb-mic',
      name: 'USB Microphone',
      isDefault: false,
    );
    final initialLoad = Completer<AudioDevicesView>();
    final trailingLoad = Completer<AudioDevicesView>();
    final trailingStarted = Completer<void>();
    final core = _QueuedListCore([
      () => initialLoad.future,
      () {
        trailingStarted.complete();
        return trailingLoad.future;
      },
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);

    final trailingApplied = Completer<void>();
    final sub = container.listen(audioDevicesProvider, (_, next) {
      if (next.asData?.value.inputs.length == 2 &&
          !trailingApplied.isCompleted) {
        trailingApplied.complete();
      }
    });
    addTearDown(sub.close);

    final initialFuture = container.read(audioDevicesProvider.future);
    expect(core.listCalls, 1);

    // Burst change events while initial build is still in flight.
    container.read(audioDeviceChangeBusProvider).add(null);
    container.read(audioDeviceChangeBusProvider).add(null);
    expect(core.listCalls, 1);

    initialLoad.complete(
      const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
    );
    final initialDevices = await initialFuture;
    expect(initialDevices.inputs, const [_microphone]);

    await trailingStarted.future;
    expect(core.listCalls, 2);

    trailingLoad.complete(
      const AudioDevicesView(
        inputs: [_microphone, usbMic],
        outputs: [_speakers],
      ),
    );
    await trailingApplied.future;
    await pumpEventQueue();

    expect(core.listCalls, 2);
    expect(container.read(audioDevicesProvider).asData?.value.inputs, const [
      _microphone,
      usbMic,
    ]);
  });

  test('fast trailing refresh queued during initial build is not clobbered by initial build completion', () async {
    const usbMic = AudioDeviceView(
      id: 'usb-mic',
      name: 'USB Microphone',
      isDefault: false,
    );
    final initialLoad = Completer<AudioDevicesView>();
    final core = _QueuedListCore([
      () => initialLoad.future,
      () async => const AudioDevicesView(
        inputs: [_microphone, usbMic],
        outputs: [_speakers],
      ),
    ]);
    final container = ProviderContainer(
      overrides: [coreSessionProvider.overrideWithValue(core)],
    );
    addTearDown(container.dispose);

    final trailingApplied = Completer<void>();
    final sub = container.listen(audioDevicesProvider, (_, next) {
      if (next.asData?.value.inputs.length == 2 &&
          !trailingApplied.isCompleted) {
        trailingApplied.complete();
      }
    });
    addTearDown(sub.close);

    final initialFuture = container.read(audioDevicesProvider.future);
    expect(core.listCalls, 1);

    container.read(audioDeviceChangeBusProvider).add(null);
    expect(core.listCalls, 1);

    initialLoad.complete(
      const AudioDevicesView(inputs: [_microphone], outputs: [_speakers]),
    );
    await initialFuture;
    await trailingApplied.future;
    await pumpEventQueue();

    expect(core.listCalls, 2);
    expect(container.read(audioDevicesProvider).asData?.value.inputs, const [
      _microphone,
      usbMic,
    ]);
  });
}

class _QueuedListCore extends Fake implements CoreSession {
  _QueuedListCore(this._handlers);

  final List<Future<AudioDevicesView> Function()> _handlers;
  int listCalls = 0;

  @override
  Future<AudioDevicesView> listAudioDevices() {
    final index = listCalls++;
    return _handlers[index < _handlers.length ? index : _handlers.length - 1]();
  }

  @override
  Future<void> setAudioDevices({String? input, String? output}) async {}
}
