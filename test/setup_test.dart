import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../setup.dart' as setup;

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
      expect(setup.parseSetupArgs(['android'], hostArch: 'amd64').targets, [
        'apk',
      ]);
    });

    test('parses explicit arch, --version, and --targets', () {
      final parsed = setup.parseSetupArgs([
        'windows',
        'amd64',
        '--version',
        '0.2.0+3',
        '--targets=exe',
      ]);

      expect(parsed.platform, 'windows');
      expect(parsed.arch, 'amd64');
      expect(parsed.version, '0.2.0+3');
      expect(parsed.targets, ['exe']);
    });

    test('rejects unknown platform or unsupported targets', () {
      expect(() => setup.parseSetupArgs(['ios']), throwsFormatException);
      expect(
        () => setup.parseSetupArgs(['macos', '--targets', 'exe']),
        throwsFormatException,
      );
      expect(
        () => setup.parseSetupArgs(['windows', '--version']),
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
        setup.deriveAndroidBuildNumber('0.1.21').toString(),
      );
      expect(
        setup.resolveReleaseBuildNumber(
          platform: 'android',
          version: '0.1.20+1',
          explicitVersionArg: false,
        ),
        setup.deriveAndroidBuildNumber('0.1.20').toString(),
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
    test('includes icon tree-shaking and split debug info for android', () {
      final args = setup.buildFlutterReleaseArgs(
        platform: 'android',
        arch: 'arm64',
        buildName: '0.2.0',
        buildNumber: '3',
      );

      expect(args, [
        'build',
        'apk',
        '--release',
        '--split-per-abi',
        '--tree-shake-icons',
        '--split-debug-info=build/symbols/android-arm64',
        '--build-name',
        '0.2.0',
        '--build-number',
        '3',
      ]);
      expect(args, isNot(contains('--obfuscate')));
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
