import 'dart:io';

import 'package:flspeak/core/platform/screen_audio_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(ScreenAudioChannel.channelName);
  const webRtcChannel = MethodChannel('FlutterWebRTC.Method');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(webRtcChannel, null);
    const ScreenAudioChannel().setAudioTrackEndedHandler(null);
    WebRTC.initialized = false;
  });

  group('ScreenAudioChannel', () {
    test(
      'getCapabilities parses host map without invoking FlutterWebRTC.Method',
      () async {
        final webRtcCalls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(webRtcChannel, (call) async {
              webRtcCalls.add(call.method);
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              expect(call.method, 'getScreenAudioCapabilities');
              return <String, dynamic>{
                'screenAudioSupported': true,
                'screenAudioExcludesSelf': true,
                'windowAudioSupported': true,
                'windowAudioExcludesSelf': true,
                'unsupportedReason': null,
                'windowUnsupportedReason': null,
                'hasAppCaptureRestriction': false,
                'backend': 'screencapturekit',
              };
            });

        const screenAudio = ScreenAudioChannel();
        final caps = await screenAudio.getCapabilities();

        expect(caps.screenAudioSupported, isTrue);
        expect(caps.screenAudioExcludesSelf, isTrue);
        expect(caps.windowAudioSupported, isTrue);
        expect(caps.windowAudioExcludesSelf, isTrue);
        expect(caps.backend, 'screencapturekit');
        expect(webRtcCalls, isEmpty);
      },
    );

    test('getCapabilities returns unsupported on MissingPluginException, PlatformException, or non-Map', () async {
      const screenAudio = ScreenAudioChannel();

      // MissingPluginException (e.g. Android where host channel is absent).
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );

      // PlatformException.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'probe_failed');
          });
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );

      // Non-map payload.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => 'invalid');
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );
    });

    test('startMacOsScreenAudioCapture wraps native track and wires enabled and stop through official FlutterWebRTC.Method', () async {
      final screenAudioCalls = <MethodCall>[];
      final webRtcCalls = <MethodCall>[];
      WebRTC.initialized = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            screenAudioCalls.add(call);
            if (call.method == 'startScreenAudioCapture') {
              return <String, dynamic>{
                'trackId': 'mac-audio-42',
                'label': 'Screen Audio',
                'kind': 'audio',
                'enabled': true,
              };
            }
            return true;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            webRtcCalls.add(call);
            return null;
          });

      const screenAudio = ScreenAudioChannel();
      final track = await screenAudio.startMacOsScreenAudioCapture(
        sourceId: '1234',
        sourceType: SourceType.Window,
        streamId: 'stream-local-1',
      );

      expect(track, isA<HostScreenAudioTrack>());
      expect(track!.id, 'mac-audio-42');
      expect(track.label, 'Screen Audio');
      expect(track.kind, 'audio');
      expect(track.enabled, isTrue);
      expect(track.muted, isFalse);

      expect(screenAudioCalls, hasLength(1));
      expect(screenAudioCalls.single.method, 'startScreenAudioCapture');
      expect(screenAudioCalls.single.arguments, <String, dynamic>{
        'sourceId': '1234',
        'sourceType': 'window',
        'streamId': 'stream-local-1',
      });

      var muteCount = 0;
      var unmuteCount = 0;
      track.onMute = () => muteCount++;
      track.onUnMute = () => unmuteCount++;

      track.enabled = false;
      await pumpEventQueue();
      expect(track.enabled, isFalse);
      expect(track.muted, isTrue);
      expect(muteCount, 1);

      track.enabled = true;
      await pumpEventQueue();
      expect(track.enabled, isTrue);
      expect(track.muted, isFalse);
      expect(unmuteCount, 1);

      await track.stop();
      await screenAudio.stopMacOsScreenAudioCapture(trackId: track.id);

      expect(webRtcCalls.map((c) => c.method).toList(), [
        'mediaStreamTrackSetEnable',
        'mediaStreamTrackSetEnable',
        'trackDispose',
      ]);
      expect(webRtcCalls[0].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
        'enabled': false,
        'peerConnectionId': 'local',
      });
      expect(webRtcCalls[1].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
        'enabled': true,
        'peerConnectionId': 'local',
      });
      expect(webRtcCalls[2].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
      });

      expect(screenAudioCalls.last.method, 'stopScreenAudioCapture');
      expect(screenAudioCalls.last.arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
      });
    });

    test('startMacOsScreenAudioCapture returns null on null, empty trackId, or plugin error', () async {
      const screenAudio = ScreenAudioChannel();

      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => <String, dynamic>{'trackId': ''},
          );
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'capture_failed');
          });
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );
    });

    test('setAudioTrackEndedHandler dispatches native onAudioTrackEnded calls until cleared', () async {
      const screenAudio = ScreenAudioChannel();
      final endedTrackIds = <String>[];
      screenAudio.setAudioTrackEndedHandler(endedTrackIds.add);

      const codec = StandardMethodCodec();
      Future<void> sendNativeCall(String method, Object? arguments) async {
        final encoded = codec.encodeMethodCall(MethodCall(method, arguments));
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              ScreenAudioChannel.channelName,
              encoded,
              (_) {},
            );
      }

      await sendNativeCall('onAudioTrackEnded', {'trackId': 'mac-audio-99'});
      await sendNativeCall('onAudioTrackEnded', {'trackId': ''});
      await sendNativeCall('otherMethod', {'trackId': 'ignored'});

      expect(endedTrackIds, ['mac-audio-99']);

      screenAudio.setAudioTrackEndedHandler(null);
      await sendNativeCall('onAudioTrackEnded', {'trackId': 'mac-audio-100'});
      expect(endedTrackIds, ['mac-audio-99']);
    });

    test('macOS ScreenShareAudioDevice delivers stereo PCM via renderBlock rather than io_data fast-path', () {
      final source = File('macos/Runner/ScreenShareAudioDevice.m')
          .readAsStringSync();

      expect(
        source.contains('RTCAudioDeviceRenderRecordedDataBlock renderBlock'),
        isTrue,
        reason:
            'ScreenShareAudioDevice must supply a renderBlock so WebRTC '
            'ObjCAudioDeviceModule allocates num_frames * channels samples',
      );
      expect(
        RegExp(
          r'deliverBlock\(\s*&flags,\s*&timestamp,\s*1,\s*framesPerTick,\s*NULL,\s*[^,]+,\s*renderBlock\s*\)',
        ).hasMatch(source),
        isTrue,
        reason:
            'Passing a non-NULL AudioBufferList to deliverBlock triggers '
            'WebRTC ObjCAudioDeviceModule::OnDeliverRecordedData truncating '
            'stereo frames to num_frames samples (2x speed + silence gaps)',
      );
      expect(
        RegExp(r'deliverBlock\([^;]*&abl\s*,\s*NULL\s*,\s*NULL\s*\)')
            .hasMatch(source),
        isFalse,
      );
    });

    test('Windows WASAPI process loopback requests explicit 48 kHz stereo format with auto-convert and channel-mask downmix', () {
      final header = File(
        'windows/runner/screen_audio/application_loopback_capturer.h',
      ).readAsStringSync();
      final source = File(
        'windows/runner/screen_audio/application_loopback_capturer.cc',
      ).readAsStringSync();

      expect(
        source.contains('AllocateStereoFloat32Format'),
        isTrue,
        reason:
            'VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK should prefer explicit '
            '48 kHz 2-channel stereo WAVEFORMATEXTENSIBLE rather than copying '
            'an arbitrary default render endpoint GetMixFormat',
      );
      expect(
        source.contains('AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM'),
        isTrue,
        reason:
            'Process loopback initialization should enable WASAPI PCM '
            'auto-conversion for multi-channel/spatial/non-48 kHz mixes',
      );
      expect(
        source.contains('kSpeakerStereo') &&
            source.contains('kSpeakerSideLeft') &&
            source.contains('kSpeakerSideRight'),
        isTrue,
        reason:
            'Stereo speaker mask and 7.1 side-channel downmix weights must be '
            'explicitly handled',
      );
      expect(
        source.contains('mix_format_->nBlockAlign'),
        isTrue,
        reason:
            'CaptureThread must stride frames using nBlockAlign instead of '
            'assuming packed channels * bytes_per_sample',
      );
      expect(
        header.contains('std::memcpy(&v, ptr, sizeof(v))') &&
            header.contains('!(v >= -1.0f && v <= 1.0f)'),
        isTrue,
        reason:
            'ExtractFloat32 must safely copy unaligned samples and guard NaN',
      );
    });
  });
}
