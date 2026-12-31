import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String? _findPosixCppCompiler() {
  if (Platform.isWindows) return null;
  for (final candidate in const ['clang++', 'c++', 'g++']) {
    final probe = Process.runSync('which', [candidate]);
    if (probe.exitCode == 0) {
      final resolved = (probe.stdout as String).trim();
      if (resolved.isNotEmpty) return resolved;
    }
  }
  return null;
}

void main() {
  final compiler = _findPosixCppCompiler();
  final skipReason = compiler == null
      ? 'No POSIX C++17 compiler available to run native HDR capture math tests'
      : null;

  test('Windows HDR screen capture math, WGC frame dimension clamping, and BT.601 I420 conversion pass strict C++17 no-exceptions checks', () async {
    final tempDir = Directory.systemTemp.createTempSync(
      'flspeak_hdr_capture_math_',
    );
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    final binaryPath = '${tempDir.path}/hdr_screen_capture_math_test';
    final compile = await Process.run(compiler!, [
      '-std=c++17',
      '-O2',
      '-fno-exceptions',
      '-Wall',
      '-Wextra',
      '-Wconversion',
      '-Wsign-conversion',
      '-Wshadow',
      '-Werror',
      '-Iwindows/runner/screen_audio',
      'test/core/platform/fixtures/hdr_screen_capture_math_test.cc',
      '-o',
      binaryPath,
    ]);
    expect(
      compile.exitCode,
      0,
      reason: 'Failed to compile HDR capture math tests:\n${compile.stderr}',
    );

    final run = await Process.run(binaryPath, const []);
    expect(
      run.exitCode,
      0,
      reason:
          'HDR capture math tests failed:\nstdout:\n${run.stdout}\nstderr:\n${run.stderr}',
    );
    expect((run.stdout as String).trim(), 'ALL_TESTS_PASSED');
  }, skip: skipReason);
}
