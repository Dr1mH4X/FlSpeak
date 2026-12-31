import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/setup.dart' as setup;

void main() {
  group('parseSetupArgs', () {
    test('defaults targets per platform', () {
      expect(setup.parseSetupArgs(['macos'], hostArch: 'arm64').targets, [
        'dmg',
      ]);
      expect(setup.parseSetupArgs(['windows'], hostArch: 'amd64').targets, [
        'exe',
        'zip',
      ]);
      expect(setup.parseSetupArgs(['linux'], hostArch: 'amd64').targets, [
        'tar.gz',
      ]);
      final androidParsed = setup.parseSetupArgs([
        'android',
      ], hostArch: 'amd64');
      expect(androidParsed.arch, 'all');
      expect(androidParsed.targets, ['apk']);
    });

    test('parses explicit arch, --version, --display-version, and --targets', () {
      final parsed = setup.parseSetupArgs([
        'windows',
        'amd64',
        '--version',
        '0.2.0+3',
        '--display-version',
        '0.2.0-nightly.20261231.abc1234',
        '--targets=exe',
      ]);

      expect(parsed.platform, 'windows');
      expect(parsed.arch, 'amd64');
      expect(parsed.version, '0.2.0+3');
      expect(parsed.displayVersion, '0.2.0-nightly.20261231.abc1234');
      expect(parsed.targets, ['exe']);

      final inline = setup.parseSetupArgs([
        'linux',
        'amd64',
        '--display-version=0.2.0-nightly.20261231.abc1234',
      ]);
      expect(inline.displayVersion, '0.2.0-nightly.20261231.abc1234');

      for (final abi in const ['all', 'armeabi-v7a', 'arm64-v8a', 'x86_64']) {
        final android = setup.parseSetupArgs(['android', abi]);
        expect(android.platform, 'android');
        expect(android.arch, abi);
      }
    });

    test('rejects unknown platform, android arch, or unsupported targets', () {
      expect(() => setup.parseSetupArgs(['ios']), throwsFormatException);
      expect(
        () => setup.parseSetupArgs(['android', 'arm64']),
        throwsFormatException,
      );
      expect(
        () => setup.parseSetupArgs(['macos', '--targets', 'exe']),
        throwsFormatException,
      );
      expect(
        () => setup.parseSetupArgs(['windows', '--version']),
        throwsFormatException,
      );
      expect(
        () => setup.parseSetupArgs(['windows', '--display-version']),
        throwsFormatException,
      );
      expect(
        () => setup.parseSetupArgs(['windows', '--display-version', '  ']),
        throwsFormatException,
      );
    });
  });

  group('Android monotonic build number', () {
    test('derives strictly increasing Android versionCodes across versions and prereleases', () {
      const ordered = [
        '0.1.0',
        '0.1.19',
        '0.1.20',
        '0.1.21-dev.1',
        '0.1.21-alpha.1',
        '0.1.21-beta.1',
        '0.1.21-beta.2',
        '0.1.21-rc.1',
        '0.1.21-rc.2',
        '0.1.21',
        '0.1.22',
        '0.2.0',
        '1.0.0',
      ];
      final codes = ordered.map(setup.deriveAndroidBuildNumber).toList();
      expect(codes.first, greaterThan(4001));
      for (var i = 1; i < codes.length; i++) {
        expect(codes[i], greaterThan(codes[i - 1]));
      }
      // Verify no ABI versionCode collision across versions (+1000/+2000/+4000).
      final allSplitCodes = <int>{};
      for (final base in codes) {
        for (final abiOffset in const [1000, 2000, 4000]) {
          final splitCode = base + abiOffset;
          expect(splitCode, lessThanOrEqualTo(0x7fffffff));
          expect(allSplitCodes.add(splitCode), isTrue);
        }
      }
    });

    test('resolveReleaseBuildNumber derives Android code unless explicit +build is given', () {
      expect(
        setup.resolveReleaseBuildNumber(
          platform: 'android',
          version: '0.1.21',
          explicitVersionArg: true,
        ),
        '1210099',
      );
      expect(
        setup.resolveReleaseBuildNumber(
          platform: 'android',
          version: '0.1.20+1',
          explicitVersionArg: false,
        ),
        '1200099',
      );
      expect(
        setup.resolveReleaseBuildNumber(
          platform: 'android',
          version: '0.1.21+999999',
          explicitVersionArg: true,
        ),
        '999999',
      );
      expect(
        setup.resolveReleaseBuildNumber(
          platform: 'windows',
          version: '0.1.21',
          explicitVersionArg: true,
        ),
        '1',
      );
    });

    test('rejects out-of-range semver components', () {
      expect(
        () => setup.deriveAndroidBuildNumber('0.100.0'),
        throwsFormatException,
      );
      expect(
        () => setup.deriveAndroidBuildNumber('0.1.100'),
        throwsFormatException,
      );
      expect(
        () => setup.deriveAndroidBuildNumber('22.0.0'),
        throwsFormatException,
      );
    });
  });

  group('buildFlutterReleaseArgs', () {
    test('includes icon tree-shaking and split debug info for android all', () {
      final args = setup.buildFlutterReleaseArgs(
        platform: 'android',
        arch: 'all',
        buildName: '0.2.0',
        buildNumber: '3',
      );

      expect(args, [
        'build',
        'apk',
        '--release',
        '--split-per-abi',
        '--tree-shake-icons',
        '--split-debug-info=build/symbols/android-all',
        '--build-name',
        '0.2.0',
        '--build-number',
        '3',
      ]);
      expect(args, isNot(contains('--target-platform')));
      expect(args, isNot(contains('--obfuscate')));
    });

    test('passes --target-platform alongside --split-per-abi for single android ABI', () {
      for (final (abi, targetPlatform) in const [
        ('armeabi-v7a', 'android-arm'),
        ('arm64-v8a', 'android-arm64'),
        ('x86_64', 'android-x64'),
      ]) {
        final args = setup.buildFlutterReleaseArgs(
          platform: 'android',
          arch: abi,
          buildName: '0.2.0',
          buildNumber: '2000110',
        );

        expect(args, [
          'build',
          'apk',
          '--release',
          '--split-per-abi',
          '--target-platform',
          targetPlatform,
          '--tree-shake-icons',
          '--split-debug-info=build/symbols/android-$abi',
          '--build-name',
          '0.2.0',
          '--build-number',
          '2000110',
        ]);
      }

      expect(
        () => setup.buildFlutterReleaseArgs(
          platform: 'android',
          arch: 'mips',
          buildName: '0.2.0',
          buildNumber: '3',
        ),
        throwsFormatException,
      );
    });

    test('collectAndroidApkOutputs filters by requested ABI', () {
      final tempDir = Directory.systemTemp.createTempSync('flspeak_apk_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final apkDir = Directory(p.join(tempDir.path, 'apks'))..createSync();
      final distAll = Directory(p.join(tempDir.path, 'dist_all'))..createSync();
      final distSingle = Directory(p.join(tempDir.path, 'dist_single'))
        ..createSync();

      for (final abi in const ['armeabi-v7a', 'arm64-v8a', 'x86_64']) {
        File(p.join(apkDir.path, 'app-$abi-release.apk'))
            .writeAsStringSync(abi);
      }

      final allOutputs = setup.collectAndroidApkOutputs(
        apkDir: apkDir,
        distDir: distAll,
        version: '0.2.0',
        arch: 'all',
      );
      expect(allOutputs.map(p.basename).toList(), [
        'flspeak-0.2.0-android-arm64-v8a.apk',
        'flspeak-0.2.0-android-armeabi-v7a.apk',
        'flspeak-0.2.0-android-x86_64.apk',
      ]);

      final singleOutputs = setup.collectAndroidApkOutputs(
        apkDir: apkDir,
        distDir: distSingle,
        version: '0.2.0',
        arch: 'arm64-v8a',
      );
      expect(singleOutputs.map(p.basename).toList(), [
        'flspeak-0.2.0-android-arm64-v8a.apk',
      ]);
      expect(File(singleOutputs.single).readAsStringSync(), 'arm64-v8a');

      // Missing target ABI must fail empty rather than falling back to universal APK.
      final missingDir = Directory(p.join(tempDir.path, 'missing_abi'))
        ..createSync();
      File(p.join(missingDir.path, 'app-release.apk'))
          .writeAsStringSync('universal');
      final distMissing = Directory(p.join(tempDir.path, 'dist_missing'))
        ..createSync();
      expect(
        setup.collectAndroidApkOutputs(
          apkDir: missingDir,
          distDir: distMissing,
          version: '0.2.0',
          arch: 'x86_64',
        ),
        isEmpty,
      );
    });

    test('omits --split-per-abi and keeps readable stacks on desktop', () {
      for (final (platform, arch) in [
        ('macos', 'arm64'),
        ('linux', 'amd64'),
        ('windows', 'amd64'),
      ]) {
        final args = setup.buildFlutterReleaseArgs(
          platform: platform,
          arch: arch,
          buildName: '0.2.0',
          buildNumber: '1',
        );

        expect(args.take(3), ['build', platform, '--release']);
        expect(args, isNot(contains('--split-per-abi')));
        expect(args, contains('--tree-shake-icons'));
        expect(
          args,
          contains('--split-debug-info=build/symbols/$platform-$arch'),
        );
        expect(args, isNot(contains('--obfuscate')));
      }
    });

    test('forwards --display-version as APP_DISPLAY_VERSION dart-define', () {
      final withDisplay = setup.buildFlutterReleaseArgs(
        platform: 'linux',
        arch: 'amd64',
        buildName: '0.2.15',
        buildNumber: '1',
        displayVersion: ' 0.2.15-nightly.20261231.abc1234 ',
      );
      expect(
        withDisplay,
        contains(
          '--dart-define=APP_DISPLAY_VERSION=0.2.15-nightly.20261231.abc1234',
        ),
      );

      final withoutDisplay = setup.buildFlutterReleaseArgs(
        platform: 'linux',
        arch: 'amd64',
        buildName: '0.2.15',
        buildNumber: '1',
        displayVersion: '   ',
      );
      expect(
        withoutDisplay.any((arg) => arg.startsWith('--dart-define=')),
        isFalse,
      );
    });
  });

  group('packaging config', () {
    test('macos dmg config targets FlSpeak.app and /Applications', () {
      final raw = jsonDecode(
        File('macos/packaging/dmg/make_config.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final rendered = setup.renderAppDmgConfig(
        raw,
        appPath: 'build/macos/Build/Products/Release/FlSpeak.app',
        volumeIconPath: '/tmp/AppIcon.icns',
      );

      expect(rendered['title'], 'FlSpeak');
      expect(rendered['icon'], p.absolute('/tmp/AppIcon.icns'));
      final contents = (rendered['contents']! as List).cast<Map>();
      expect(contents.any((item) => item['path'] == '/Applications'), isTrue);
      expect(
        contents.any(
          (item) =>
              item['type'] == 'file' &&
              item['path'] ==
                  p.absolute('build/macos/Build/Products/Release/FlSpeak.app'),
        ),
        isTrue,
      );
    });

    test('macos PRODUCT_NAME matches FlSpeak.app', () {
      final xcconfig = File('macos/Runner/Configs/AppInfo.xcconfig')
          .readAsStringSync();
      expect(xcconfig, contains('PRODUCT_NAME = FlSpeak'));
    });

    test('macos cross-compile environment and slice verification', () {
      expect(setup.macosSlice('arm64'), 'arm64');
      expect(setup.macosSlice('amd64'), 'x86_64');
      expect(setup.macosBuildEnvironment('amd64'), {
        'FLUTTER_XCODE_ARCHS': 'x86_64',
        'FLUTTER_MACOS_ARM64_ONLY': 'false',
      });
      expect(setup.macosBuildEnvironment('arm64'), {
        'FLUTTER_XCODE_ARCHS': 'arm64',
        'FLUTTER_MACOS_ARM64_ONLY': 'false',
      });
      expect(
        () => setup.checkMacosSlice('FlSpeak', 'x86_64\n', 'x86_64'),
        returnsNormally,
      );
      expect(
        () => setup.checkMacosSlice('FlSpeak', 'arm64 x86_64\n', 'x86_64'),
        throwsFormatException,
      );
    });

    test('windows inno setup template renders all placeholders cleanly', () {
      final template = File('windows/packaging/exe/inno_setup.iss')
          .readAsStringSync();
      final rendered = setup.renderInnoSetupScript(
        template,
        appVersion: '0.2.0',
        outputDir: r'C:\repo\dist',
        outputBaseFilename: 'flspeak-0.2.0-windows-amd64-setup',
        sourceDir: r'C:\repo\build\windows\x64\runner\FlSpeak',
        setupIconFile: r'C:\repo\windows\runner\resources\app_icon.ico',
        chineseIslFile: r'C:\repo\windows\packaging\exe\ChineseSimplified.isl',
        arch: 'amd64',
      );

      expect(RegExp(r'@[A-Z0-9_]+@').hasMatch(rendered), isFalse);
      expect(rendered, contains('AppId={{D4F8E2A1-'));
      expect(rendered, contains('PrivilegesRequired=lowest'));
      expect(rendered, contains('PrivilegesRequiredOverridesAllowed=dialog'));
      expect(rendered, contains('ArchitecturesAllowed=x64compatible'));
      expect(rendered, contains(r'com.dr1mh4x\FlSpeak'));
      expect(setup.innoSetupArch('arm64'), 'arm64');
      expect(
        File('windows/packaging/exe/ChineseSimplified.isl').existsSync(),
        isTrue,
      );
      expect(
        File('windows/runner/resources/app_icon.ico').existsSync(),
        isTrue,
      );
    });
  });
}
