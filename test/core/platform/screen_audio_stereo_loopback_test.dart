import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flspeak/core/stream_viewer.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

Directory? _findMacOsWebRtcFrameworkDir() {
  if (!Platform.isMacOS) return null;
  final artifactsRoot = Directory('build/macos/SourcePackages/artifacts');
  if (!artifactsRoot.existsSync()) return null;
  for (final entry in artifactsRoot.listSync(recursive: true)) {
    if (entry is Directory &&
        entry.path.endsWith(
          'WebRTC.xcframework/macos-arm64_x86_64/WebRTC.framework',
        )) {
      return entry.parent;
    }
  }
  return null;
}

class _LineReader {
  _LineReader(Stream<String> lines) {
    _sub = lines.listen(
      (line) {
        if (_waiters.isNotEmpty) {
          _waiters.removeAt(0).complete(line);
        } else {
          _buffer.add(line);
        }
      },
      onDone: () {
        _closed = true;
        while (_waiters.isNotEmpty) {
          _waiters
              .removeAt(0)
              .completeError(
                StateError('Loopback harness closed stdout unexpectedly'),
              );
        }
      },
    );
  }

  late final StreamSubscription<String> _sub;
  final _buffer = <String>[];
  final _waiters = <Completer<String>>[];
  bool _closed = false;

  Future<String> nextLine() {
    if (_buffer.isNotEmpty) {
      return Future<String>.value(_buffer.removeAt(0));
    }
    if (_closed) {
      return Future<String>.error(
        StateError('Loopback harness stdout already closed'),
      );
    }
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future;
  }

  Future<void> close() => _sub.cancel();
}

void main() {
  final frameworkDir = _findMacOsWebRtcFrameworkDir();
  final skipReason = !Platform.isMacOS
      ? 'Native libwebrtc loopback verification runs on macOS hosts only'
      : (frameworkDir == null
            ? 'macOS WebRTC.xcframework not present under build/macos/SourcePackages/artifacts'
            : null);

  test(
    'dual-end WebRTC Opus loopback preserves independent L=440Hz / R=660Hz stereo separation with production SDP rewriters',
    () async {
      final tempDir = Directory.systemTemp.createTempSync(
        'flspeak_stereo_loopback_',
      );
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final binaryPath = '${tempDir.path}/stereo_loopback_harness';
      final compile = await Process.run('clang', [
        '-fobjc-arc',
        '-Wall',
        '-Wextra',
        '-Werror',
        '-Imacos/Runner',
        '-F${frameworkDir!.path}',
        '-framework',
        'WebRTC',
        '-framework',
        'Foundation',
        '-framework',
        'AVFoundation',
        '-framework',
        'AudioToolbox',
        '-framework',
        'CoreAudio',
        '-framework',
        'CoreMedia',
        '-Wl,-rpath,${frameworkDir.path}',
        'macos/Runner/ScreenShareAudioDevice.m',
        'test/core/platform/fixtures/stereo_loopback_harness.m',
        '-o',
        binaryPath,
      ]);
      expect(
        compile.exitCode,
        0,
        reason: 'Failed to compile loopback harness:\n${compile.stderr}',
      );

      final proc = await Process.start(binaryPath, const []);
      final stderrBuf = StringBuffer();
      final stderrSub = proc.stderr
          .transform(utf8.decoder)
          .listen(stderrBuf.write);
      final reader = _LineReader(
        proc.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      addTearDown(() async {
        try {
          proc.stdin.writeln('QUIT');
          await proc.stdin.flush();
          await proc.stdin.close();
        } catch (_) {}
        await reader.close();
        await stderrSub.cancel();
        proc.kill();
      });

      Future<Map<String, dynamic>> runScenario(
        String name, {
        required String Function(String rawOffer) transformOffer,
        required String Function(String rawAnswer) transformAnswer,
      }) async {
        proc.stdin.writeln('RUN $name');
        await proc.stdin.flush();

        while (true) {
          final line = await reader.nextLine().timeout(
            const Duration(seconds: 20),
          );
          if (line.startsWith('OFFER ')) {
            final rawOffer = utf8.decode(base64Decode(line.substring(6)));
            final appliedOffer = transformOffer(rawOffer);
            proc.stdin.writeln(
              'LOCAL_OFFER ${base64Encode(utf8.encode(appliedOffer))}',
            );
            await proc.stdin.flush();
          } else if (line.startsWith('ANSWER ')) {
            final rawAnswer = utf8.decode(base64Decode(line.substring(7)));
            final appliedAnswer = transformAnswer(rawAnswer);
            proc.stdin.writeln(
              'LOCAL_ANSWER ${base64Encode(utf8.encode(appliedAnswer))}',
            );
            await proc.stdin.flush();
          } else if (line.startsWith('RESULT ')) {
            final decoded =
                jsonDecode(line.substring(7)) as Map<String, dynamic>;
            expect(
              decoded['error'],
              isNull,
              reason: 'Scenario $name failed: ${decoded['error']}\n$stderrBuf',
            );
            expect(decoded['connected'], isTrue);
            expect(
              (decoded['capturedFrames'] as num).toInt(),
              greaterThanOrEqualTo(24000),
            );
            return decoded;
          }
        }
      }

      // 1. Baseline untouched SDP: proves libwebrtc downmixes to mono (L == R)
      // when stereo=1 is absent.
      final baseline = await runScenario(
        'baseline_mono',
        transformOffer: (rawOffer) => rawOffer,
        transformAnswer: (rawAnswer) => rawAnswer,
      );
      expect((baseline['leftRms'] as num).toDouble(), greaterThan(0.1));
      expect((baseline['rightRms'] as num).toDouble(), greaterThan(0.1));
      expect((baseline['diffSumRatio'] as num).toDouble(), lessThan(0.05));
      expect(
        (baseline['leftIsolationDb'] as num).toDouble().abs(),
        lessThan(3.0),
      );
      expect(
        (baseline['rightIsolationDb'] as num).toDouble().abs(),
        lessThan(3.0),
      );

      // 2. Production end-to-end stereo SDP: publisher injects stereo=1;sprop-stereo=1,
      // viewer normalizes and injects stereo=1 only.
      final e2eStereo = await runScenario(
        'e2e_stereo',
        transformOffer: (rawOffer) {
          final candidate = enableStereoOpusInSdp(
            ensureAudioDirectionInSdp(rawOffer, 'sendonly'),
          );
          expect(candidate, contains('stereo=1;sprop-stereo=1'));
          expect(streamOfferFitsCommand(sdp: candidate), isTrue);
          return candidate;
        },
        transformAnswer: (rawAnswer) {
          final normalized = normalizeSdpForTs6(
            rawAnswer,
            preferredVideoCodec: 'VP8',
            fallbackAudioDirection: 'recvonly',
          );
          final answer = enableStereoOpusInSdp(
            normalized,
            includeSpropStereo: false,
          );
          expect(answer, contains('stereo=1'));
          expect(answer, isNot(contains('sprop-stereo')));
          return answer;
        },
      );
      expect((e2eStereo['diffSumRatio'] as num).toDouble(), greaterThan(0.7));
      expect(
        (e2eStereo['leftIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
        reason: 'Left channel must contain 440 Hz and exclude right 660 Hz',
      );
      expect(
        (e2eStereo['rightIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
        reason: 'Right channel must contain 660 Hz and exclude left 440 Hz',
      );
      expect(
        (e2eStereo['leftDoubleSpeedMarginDb'] as num).toDouble(),
        greaterThan(20.0),
        reason:
            'Left channel must not exhibit 2x speed pitch doubling (880 Hz)',
      );
      expect(
        (e2eStereo['rightDoubleSpeedMarginDb'] as num).toDouble(),
        greaterThan(20.0),
        reason:
            'Right channel must not exhibit 2x speed pitch doubling (1320 Hz)',
      );

      // 3. Asymmetric TS6-style mono Offer + FlSpeak stereo Answer (stereo=1):
      // remote libwebrtc Offerer must accept Answer and encode true stereo.
      final monoOfferStereoAnswer = await runScenario(
        'mono_offer_stereo_answer',
        transformOffer: (rawOffer) => rawOffer,
        transformAnswer: (rawAnswer) {
          final normalized = normalizeSdpForTs6(
            rawAnswer,
            preferredVideoCodec: 'VP8',
            fallbackAudioDirection: 'recvonly',
          );
          return enableStereoOpusInSdp(normalized, includeSpropStereo: false);
        },
      );
      expect(
        (monoOfferStereoAnswer['diffSumRatio'] as num).toDouble(),
        greaterThan(0.7),
      );
      expect(
        (monoOfferStereoAnswer['leftIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
      );
      expect(
        (monoOfferStereoAnswer['rightIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
      );

      // 4. Codec-pruned over-limit fallback Offer + stereo Answer must still
      // negotiate cleanly with real libwebrtc and preserve stereo separation.
      final prunedStereo = await runScenario(
        'pruned_stereo',
        transformOffer: (rawOffer) {
          final stereo = enableStereoOpusInSdp(
            ensureAudioDirectionInSdp(rawOffer, 'sendonly'),
          );
          final pruned = normalizeSdpForTs6(
            stereo,
            preferredVideoCodec: 'VP8',
            fallbackAudioDirection: 'sendonly',
          );
          expect(pruned, contains('stereo=1;sprop-stereo=1'));
          expect(streamOfferFitsCommand(sdp: pruned), isTrue);
          return pruned;
        },
        transformAnswer: (rawAnswer) {
          final normalized = normalizeSdpForTs6(
            rawAnswer,
            preferredVideoCodec: 'VP8',
            fallbackAudioDirection: 'recvonly',
          );
          return enableStereoOpusInSdp(normalized, includeSpropStereo: false);
        },
      );
      expect(
        (prunedStereo['leftIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
      );
      expect(
        (prunedStereo['rightIsolationDb'] as num).toDouble(),
        greaterThan(20.0),
      );

      proc.stdin.writeln('QUIT');
      await proc.stdin.flush();
      await proc.stdin.close();
      expect(await proc.exitCode.timeout(const Duration(seconds: 5)), 0);
    },
    skip: skipReason,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
