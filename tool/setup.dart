// 打包入口：`dart tool/setup.dart <android|macos|linux|windows> [arch] [--version x.y.z] [--display-version x.y.z-...] [--targets ...]`。
// 把 `flutter build <platform> --release` 的产物按平台归拢或打包进 `dist/`。
// Android 默认 `all`（全量 `--split-per-abi`），也支持指定单 ABI：`armeabi-v7a`、`arm64-v8a`、`x86_64`。

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'bump_version.dart';

const _platforms = {'android', 'macos', 'linux', 'windows'};

const _androidAbiToTargetPlatform = <String, String>{
  'armeabi-v7a': 'android-arm',
  'arm64-v8a': 'android-arm64',
  'x86_64': 'android-x64',
};

const _defaultTargets = <String, List<String>>{
  'android': ['apk'],
  'macos': ['dmg'],
  'linux': ['tar.gz'],
  'windows': ['exe', 'zip'],
};

const _supportedTargets = <String, Set<String>>{
  'android': {'apk'},
  'macos': {'dmg', 'zip'},
  'linux': {'tar.gz'},
  'windows': {'exe', 'zip'},
};

const _flSpeakAppId = 'D4F8E2A1-6C3B-4A9E-8F12-7B5C9D0E3A41';

const _iconsetFiles = <String, String>{
  'icon_16x16.png': 'app_icon_16.png',
  'icon_16x16@2x.png': 'app_icon_32.png',
  'icon_32x32.png': 'app_icon_32.png',
  'icon_32x32@2x.png': 'app_icon_64.png',
  'icon_128x128.png': 'app_icon_128.png',
  'icon_128x128@2x.png': 'app_icon_256.png',
  'icon_256x256.png': 'app_icon_256.png',
  'icon_256x256@2x.png': 'app_icon_512.png',
  'icon_512x512.png': 'app_icon_512.png',
  'icon_512x512@2x.png': 'app_icon_1024.png',
};

/// 解析后的打包命令行参数。
class SetupArgs {
  const SetupArgs({
    required this.platform,
    required this.arch,
    required this.version,
    this.displayVersion,
    required this.targets,
  });

  final String platform;
  final String arch;
  final String? version;
  final String? displayVersion;
  final List<String> targets;
}

/// 解析 `setup.dart` 命令行参数；参数非法时抛出 [FormatException]。
SetupArgs parseSetupArgs(List<String> args, {String? hostArch}) {
  final positional = <String>[];
  String? version;
  String? displayVersion;
  String? rawTargets;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--version') {
      if (i + 1 >= args.length) {
        throw const FormatException('--version requires a value');
      }
      version = args[++i];
    } else if (arg.startsWith('--version=')) {
      version = arg.substring('--version='.length);
    } else if (arg == '--display-version') {
      if (i + 1 >= args.length) {
        throw const FormatException('--display-version requires a value');
      }
      displayVersion = args[++i];
    } else if (arg.startsWith('--display-version=')) {
      displayVersion = arg.substring('--display-version='.length);
    } else if (arg == '--targets') {
      if (i + 1 >= args.length) {
        throw const FormatException('--targets requires a value');
      }
      rawTargets = args[++i];
    } else if (arg.startsWith('--targets=')) {
      rawTargets = arg.substring('--targets='.length);
    } else if (arg.startsWith('--')) {
      throw FormatException('unknown argument: $arg');
    } else {
      positional.add(arg);
    }
  }

  if (displayVersion != null) {
    displayVersion = displayVersion.trim();
    if (displayVersion.isEmpty) {
      throw const FormatException('--display-version must not be empty');
    }
  }

  if (positional.isEmpty || !_platforms.contains(positional.first)) {
    throw FormatException(
      'Usage: dart tool/setup.dart <${_platforms.join('|')}> '
      '[amd64|arm64|all|armeabi-v7a|arm64-v8a|x86_64] '
      '[--version x.y.z] [--display-version x.y.z-...] [--targets ...]',
    );
  }

  final platform = positional.first;
  final arch = positional.length > 1
      ? positional[1]
      : (platform == 'android' ? 'all' : (hostArch ?? _hostArch()));
  if (platform == 'android') {
    resolveAndroidTargetPlatform(arch);
  }
  final targets = resolvePackageTargets(platform, rawTargets);

  return SetupArgs(
    platform: platform,
    arch: arch,
    version: version,
    displayVersion: displayVersion,
    targets: targets,
  );
}

/// 解析目标平台对应的打包产物列表，并校验受支持的目标格式。
List<String> resolvePackageTargets(String platform, String? rawTargets) {
  final defaults = _defaultTargets[platform];
  final supported = _supportedTargets[platform];
  if (defaults == null || supported == null) {
    throw FormatException('unsupported platform: $platform');
  }
  if (rawTargets == null || rawTargets.trim().isEmpty) {
    return defaults;
  }

  final parsed = rawTargets
      .split(',')
      .map((item) => item.trim().toLowerCase())
      .where((item) => item.isNotEmpty)
      .toList();
  if (parsed.isEmpty) {
    throw const FormatException('--targets must not be empty');
  }
  for (final target in parsed) {
    if (!supported.contains(target)) {
      throw FormatException(
        '$platform does not support target "$target"; supported: ${supported.join(', ')}',
      );
    }
  }
  return parsed;
}

/// 将 `macos/packaging/dmg/make_config.json` 渲染为可直接传给 `appdmg` 的配置。
Map<String, Object?> renderAppDmgConfig(
  Map<String, Object?> template, {
  required String appPath,
  String? volumeIconPath,
}) {
  final rendered = Map<String, Object?>.from(template);
  final rawContents = template['contents'];
  if (rawContents is List) {
    rendered['contents'] = rawContents.map((entry) {
      if (entry is Map) {
        final copy = Map<String, Object?>.from(entry);
        final path = copy['path'];
        if (copy['type'] == 'file' && path is String && path.endsWith('.app')) {
          copy['path'] = p.absolute(appPath);
        }
        return copy;
      }
      return entry;
    }).toList();
  }
  if (volumeIconPath != null && volumeIconPath.isNotEmpty) {
    rendered['icon'] = p.absolute(volumeIconPath);
  }
  return rendered;
}

/// 将架构名映射为 Inno Setup 的架构标识。
String innoSetupArch(String arch) =>
    arch == 'arm64' ? 'arm64' : 'x64compatible';

/// 替换 Inno Setup 模板中的占位变量。
String renderInnoSetupScript(
  String template, {
  required String appVersion,
  required String outputDir,
  required String outputBaseFilename,
  required String sourceDir,
  required String setupIconFile,
  required String chineseIslFile,
  required String arch,
  String appId = _flSpeakAppId,
}) {
  final replacements = <String, String>{
    '@APP_ID@': appId,
    '@APP_VERSION@': appVersion,
    '@OUTPUT_DIR@': outputDir,
    '@OUTPUT_BASE_FILENAME@': outputBaseFilename,
    '@SOURCE_DIR@': sourceDir,
    '@SETUP_ICON_FILE@': setupIconFile,
    '@CHINESE_ISL_FILE@': chineseIslFile,
    '@ARCH@': innoSetupArch(arch),
  };
  var result = template;
  for (final MapEntry(:key, :value) in replacements.entries) {
    result = result.replaceAll(key, value);
  }
  return result;
}

final _semverPartsRegex = RegExp(
  r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$',
);

/// 根据语义化版本号推导严格单调递增的 Android `versionCode` 基值。
///
/// Flutter 在 `--split-per-abi` 下会向基值叠加 `abiCode * 1000`（1000/2000/4000）；
/// 将主次修订号编码在万位及以上、预发布阶段编码在个十位（1–99），既确保跨版本与预发布
/// 严格单调递增，又避免不同 ABI 产物之间发生 `versionCode` 碰撞。
int deriveAndroidBuildNumber(String semver) {
  final match = _semverPartsRegex.firstMatch(semver.trim());
  if (match == null) {
    throw FormatException('invalid semver for Android build number: "$semver"');
  }
  final major = int.parse(match.group(1)!);
  final minor = int.parse(match.group(2)!);
  final patch = int.parse(match.group(3)!);
  if (minor > 99 || patch > 99) {
    throw FormatException(
      'minor and patch versions must be <= 99 for Android build number: "$semver"',
    );
  }
  final versionSlot = major * 10000 + minor * 100 + patch;
  // 留出 +4000（x86_64 split-per-abi 偏移）与 99（阶段上限）的安全裕量。
  if (versionSlot > 214747) {
    throw FormatException(
      'version exceeds Android versionCode capacity: "$semver"',
    );
  }
  final stage = _prereleaseStage(match.group(4));
  return versionSlot * 10000 + stage;
}

int _prereleaseStage(String? prerelease) {
  if (prerelease == null || prerelease.isEmpty) {
    return 99;
  }
  final parts = prerelease.split('.');
  final first = parts.first.toLowerCase();
  final labelMatch = RegExp(r'^([a-z]+)(\d*)$').firstMatch(first);
  final label = labelMatch?.group(1) ?? first;
  int number = 0;
  if (parts.length > 1) {
    number = int.tryParse(parts[1]) ?? 0;
  } else if (labelMatch != null && labelMatch.group(2)!.isNotEmpty) {
    number = int.tryParse(labelMatch.group(2)!) ?? 0;
  }
  final clampedNumber = math.max(0, number);
  return switch (label) {
    'dev' => 2 + math.min(clampedNumber, 17),
    'alpha' => 20 + math.min(clampedNumber, 19),
    'beta' => 40 + math.min(clampedNumber, 19),
    'rc' => 60 + math.min(clampedNumber, 38),
    _ => 1,
  };
}

/// 解析目标平台使用的 `--build-number`。
///
/// 显式传入带 `+N` 的 `--version` 时直接尊重调用方指定的构建号；否则 Android 端按语义化
/// 版本号推导跨版本单调递增的 `versionCode`，桌面端保持 `pubspec`/默认小构建号以兼容
/// Windows `VS_VERSION_INFO` 16 位字段限制。
String resolveReleaseBuildNumber({
  required String platform,
  required String version,
  required bool explicitVersionArg,
}) {
  final (semver, parsedBuildNumber) = parseVersion(version);
  if (explicitVersionArg && version.contains('+')) {
    return parsedBuildNumber;
  }
  if (platform == 'android') {
    return deriveAndroidBuildNumber(semver).toString();
  }
  return parsedBuildNumber;
}

/// 将 Android 架构参数映射为 `flutter build apk --target-platform` 值。
///
/// 传入 `all` 返回 `null`（构建全部 ABI）；传入单个 ABI 时返回对应的 Flutter 目标平台名；
/// 传入不支持的架构时抛出 [FormatException]。
String? resolveAndroidTargetPlatform(String arch) {
  if (arch == 'all') {
    return null;
  }
  final targetPlatform = _androidAbiToTargetPlatform[arch];
  if (targetPlatform == null) {
    throw FormatException(
      'unsupported android arch "$arch"; supported: '
      'all, ${_androidAbiToTargetPlatform.keys.join(', ')}',
    );
  }
  return targetPlatform;
}

/// 组装 `flutter build <platform> --release` 命令参数。
///
/// 统一开启图标树摇与 AOT 调试符号剥离（符号输出到 `build/symbols/<platform>-<arch>`，
/// 仅留在 `build/` 下不打入 `dist/` 发布归档），不开启 `--obfuscate` 以保留可读 Dart 堆栈。
/// Android 始终启用 `--split-per-abi` 以维持跨版本一致的 ABI `versionCode` 偏移；
/// 指定单个 ABI 时附加 `--target-platform` 仅构建该架构。
List<String> buildFlutterReleaseArgs({
  required String platform,
  required String arch,
  required String buildName,
  required String buildNumber,
  String? displayVersion,
}) {
  final subcommand = platform == 'android' ? 'apk' : platform;
  final androidTargetPlatform = platform == 'android'
      ? resolveAndroidTargetPlatform(arch)
      : null;
  final trimmedDisplayVersion = displayVersion?.trim();
  return [
    'build',
    subcommand,
    '--release',
    if (platform == 'android') '--split-per-abi',
    if (androidTargetPlatform != null) ...[
      '--target-platform',
      androidTargetPlatform,
    ],
    '--tree-shake-icons',
    '--split-debug-info=build/symbols/$platform-$arch',
    '--build-name',
    buildName,
    '--build-number',
    buildNumber,
    if (trimmedDisplayVersion != null && trimmedDisplayVersion.isNotEmpty)
      '--dart-define=APP_DISPLAY_VERSION=$trimmedDisplayVersion',
  ];
}

/// 将 `setup.dart` 的 macOS 架构名映射为 Xcode / `lipo` 使用的 slice 名。
String macosSlice(String arch) => arch == 'arm64' ? 'arm64' : 'x86_64';

/// 构造 macOS release 交叉编译所需的环境变量（允许在 Apple Silicon 上编出 `x86_64` 单架构）。
Map<String, String> macosBuildEnvironment(String arch) => {
  'FLUTTER_XCODE_ARCHS': macosSlice(arch),
  'FLUTTER_MACOS_ARM64_ONLY': 'false',
};

/// 校验 `lipo -archs` 的输出是否严格匹配目标单架构。
void checkMacosSlice(String binary, String lipoArchs, String slice) {
  final found = lipoArchs.trim();
  if (found != slice) {
    throw FormatException('$binary is built for $found, not $slice');
  }
}

Future<void> main(List<String> args) async {
  late final SetupArgs parsed;
  try {
    parsed = parseSetupArgs(args);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exit(2);
  }

  final platform = parsed.platform;
  final arch = parsed.arch;
  final version = parsed.version ?? _pubspecVersion();

  _requireHostPlatform(platform);

  bumpAllVersions(version);

  final (buildName, _) = parseVersion(version);
  final buildNumber = resolveReleaseBuildNumber(
    platform: platform,
    version: version,
    explicitVersionArg: parsed.version != null,
  );

  await _run(
    'flutter',
    buildFlutterReleaseArgs(
      platform: platform,
      arch: arch,
      buildName: buildName,
      buildNumber: buildNumber,
      displayVersion: parsed.displayVersion,
    ),
    environment: platform == 'macos' ? macosBuildEnvironment(arch) : null,
  );

  final artifacts = await _collect(platform, buildName, arch, parsed.targets);
  if (artifacts.isEmpty) {
    stderr.writeln(
      'no artifacts found for $platform; check the flutter build output.',
    );
    exit(1);
  }

  for (final artifact in artifacts) {
    stdout.writeln('artifact: ${p.relative(artifact)}');
  }
}

String _hostArch() => Platform.version.contains('arm64') ? 'arm64' : 'amd64';

void _requireHostPlatform(String platform) {
  final host = Platform.isMacOS
      ? 'macos'
      : Platform.isLinux
      ? 'linux'
      : Platform.isWindows
      ? 'windows'
      : null;
  if (platform == 'android') {
    return;
  }
  if (platform != host) {
    stderr.writeln(
      '$platform can only be packaged on a $platform host; current host is $host.',
    );
    exit(2);
  }
}

String _pubspecVersion() {
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final match = RegExp(
    r'^version:\s*(\S+)\s*$',
    multiLine: true,
  ).firstMatch(pubspec);
  if (match == null) {
    stderr.writeln('pubspec.yaml has no version.');
    exit(1);
  }
  return match.group(1)!;
}

/// 归拢 Android release APK 产物到 `distDir`。
///
/// `arch == 'all'` 时收集全部分包 APK（若未启用分包则回退 `app-release.apk`）；
/// 指定单 ABI 时仅收集对应的 `app-<arch>-release.apk`，避免混入本地残留的旧 ABI 产物。
List<String> collectAndroidApkOutputs({
  required Directory apkDir,
  required Directory distDir,
  required String version,
  required String arch,
}) {
  if (!apkDir.existsSync()) {
    return const [];
  }
  resolveAndroidTargetPlatform(arch);
  final collected = <String>[];
  final splitRegex = RegExp(r'^app-(.+)-release\.apk$');
  final files = apkDir.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final match = splitRegex.firstMatch(p.basename(file.path));
    if (match != null) {
      final abi = match.group(1)!;
      if (arch != 'all' && abi != arch) {
        continue;
      }
      collected.add(
        _copy(file, p.join(distDir.path, 'flspeak-$version-android-$abi.apk')),
      );
    }
  }
  if (collected.isNotEmpty) {
    return collected;
  }
  if (arch == 'all') {
    final apk = File(p.join(apkDir.path, 'app-release.apk'));
    if (apk.existsSync()) {
      return [
        _copy(apk, p.join(distDir.path, 'flspeak-$version-android-$arch.apk')),
      ];
    }
  }
  return const [];
}

Future<List<String>> _collect(
  String platform,
  String version,
  String arch,
  List<String> targets,
) async {
  final dist = Directory('dist')..createSync(recursive: true);
  final stem = 'flspeak-$version-$platform-$arch';

  switch (platform) {
    case 'android':
      return collectAndroidApkOutputs(
        apkDir: Directory('build/app/outputs/flutter-apk'),
        distDir: dist,
        version: version,
        arch: arch,
      );
    case 'macos':
      final releaseDir = Directory('build/macos/Build/Products/Release');
      final preferredApp = Directory(p.join(releaseDir.path, 'FlSpeak.app'));
      final app = preferredApp.existsSync()
          ? preferredApp
          : _first(releaseDir, '.app');
      if (app == null) {
        return const [];
      }
      await _verifyMacosSlice(app.path, arch);
      final collected = <String>[];
      for (final target in targets) {
        if (target == 'dmg') {
          collected.add(
            await _packageMacosDmg(
              appPath: app.path,
              outputPath: p.join(dist.path, '$stem.dmg'),
            ),
          );
        } else if (target == 'zip') {
          collected.add(
            await _archive(app.path, p.join(dist.path, '$stem.zip')),
          );
        }
      }
      return collected;
    case 'linux':
      final bundle = _firstBundle(Directory('build/linux'), 'bundle');
      if (bundle == null) {
        return const [];
      }
      final stagedBundle = _prepareNamedDirectory(bundle, 'FlSpeak');
      return [
        await _archive(stagedBundle.path, p.join(dist.path, '$stem.tar.gz')),
      ];
    case 'windows':
      final release = _firstRelease(Directory('build/windows'));
      if (release == null) {
        return const [];
      }
      final stagedRelease = _prepareNamedDirectory(release, 'FlSpeak');
      final collected = <String>[];
      for (final target in targets) {
        if (target == 'exe') {
          collected.add(
            await _packageWindowsExe(
              sourceDir: stagedRelease.path,
              distDir: dist.path,
              outputBaseFilename: '$stem-setup',
              version: version,
              arch: arch,
            ),
          );
        } else if (target == 'zip') {
          collected.add(
            await _archive(stagedRelease.path, p.join(dist.path, '$stem.zip')),
          );
        }
      }
      return collected;
    default:
      return const [];
  }
}

Future<String> _packageMacosDmg({
  required String appPath,
  required String outputPath,
}) async {
  final appdmgExe = await _ensureAppDmg();
  final configFile = File(
    p.join('macos', 'packaging', 'dmg', 'make_config.json'),
  );
  if (!configFile.existsSync()) {
    stderr.writeln('missing DMG configuration file: ${configFile.path}');
    exit(1);
  }

  final template =
      jsonDecode(configFile.readAsStringSync()) as Map<String, Object?>;
  final tempDir = Directory.systemTemp.createTempSync('flspeak_dmg_');
  try {
    final icnsPath = await _buildMacosIcns(tempDir);
    final config = renderAppDmgConfig(
      template,
      appPath: appPath,
      volumeIconPath: icnsPath,
    );
    final specFile = File(p.join(tempDir.path, 'appdmg.json'))
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(config));

    final targetFile = File(outputPath);
    if (targetFile.existsSync()) {
      targetFile.deleteSync();
    }

    await _run(appdmgExe, [specFile.path, p.absolute(outputPath)]);
    return outputPath;
  } finally {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

Future<String?> _buildMacosIcns(Directory tempDir) async {
  final appiconset = Directory(
    p.join('macos', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset'),
  );
  if (!appiconset.existsSync()) {
    return null;
  }

  final iconsetDir = Directory(p.join(tempDir.path, 'AppIcon.iconset'))
    ..createSync(recursive: true);
  for (final MapEntry(:key, :value) in _iconsetFiles.entries) {
    final src = File(p.join(appiconset.path, value));
    if (!src.existsSync()) {
      return null;
    }
    src.copySync(p.join(iconsetDir.path, key));
  }

  final icnsPath = p.join(tempDir.path, 'AppIcon.icns');
  final result = await Process.run('iconutil', [
    '-c',
    'icns',
    iconsetDir.path,
    '-o',
    icnsPath,
  ]);
  if (result.exitCode != 0 || !File(icnsPath).existsSync()) {
    return null;
  }
  return icnsPath;
}

Future<String> _ensureAppDmg() async {
  final existing = await _findAppDmgExecutable();
  if (existing != null) {
    return existing;
  }

  stdout.writeln('installing appdmg (DMG packaging tool)...');
  await _run('npm', ['install', '-g', 'appdmg']);

  final installed = await _findAppDmgExecutable();
  if (installed != null) {
    return installed;
  }

  stderr.writeln(
    'appdmg is still missing from PATH and the npm global directory after installation.',
  );
  exit(1);
}

Future<String?> _findAppDmgExecutable() async {
  final which = await Process.run('which', ['appdmg']);
  if (which.exitCode == 0) {
    final path = (which.stdout as String).trim();
    if (path.isNotEmpty) {
      return path;
    }
  }
  final prefix = await Process.run('npm', ['prefix', '-g']);
  if (prefix.exitCode == 0) {
    final binPath = p.join((prefix.stdout as String).trim(), 'bin', 'appdmg');
    if (File(binPath).existsSync()) {
      return binPath;
    }
  }
  return null;
}

Future<String> _packageWindowsExe({
  required String sourceDir,
  required String distDir,
  required String outputBaseFilename,
  required String version,
  required String arch,
}) async {
  final isccExe = await _findInnoSetupCompiler();
  final templateFile = File(
    p.join('windows', 'packaging', 'exe', 'inno_setup.iss'),
  );
  final chineseIslFile = File(
    p.join('windows', 'packaging', 'exe', 'ChineseSimplified.isl'),
  );
  final iconFile = File(
    p.join('windows', 'runner', 'resources', 'app_icon.ico'),
  );
  for (final requiredFile in [templateFile, chineseIslFile, iconFile]) {
    if (!requiredFile.existsSync()) {
      stderr.writeln(
        'missing required Windows installer file: ${requiredFile.path}',
      );
      exit(1);
    }
  }

  final script = renderInnoSetupScript(
    templateFile.readAsStringSync(),
    appVersion: version,
    outputDir: p.absolute(distDir),
    outputBaseFilename: outputBaseFilename,
    sourceDir: p.absolute(sourceDir),
    setupIconFile: p.absolute(iconFile.path),
    chineseIslFile: p.absolute(chineseIslFile.path),
    arch: arch,
  );

  final tempDir = Directory.systemTemp.createTempSync('flspeak_inno_');
  try {
    final issFile = File(p.join(tempDir.path, 'flspeak.iss'));
    // 写入 UTF-8 BOM，确保英文系统区域的 Inno Setup 正确解析中文自定义文案。
    issFile.writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode(script)]);
    await _run(isccExe, [issFile.path], runInShell: false);
    final outputPath = p.join(distDir, '$outputBaseFilename.exe');
    if (!File(outputPath).existsSync()) {
      stderr.writeln(
        'Inno Setup did not produce the expected installer: $outputPath',
      );
      exit(1);
    }
    return outputPath;
  } finally {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

Future<String> _findInnoSetupCompiler() async {
  final whereResult = await Process.run('where', ['ISCC.exe']);
  if (whereResult.exitCode == 0) {
    final firstLine = (whereResult.stdout as String)
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    if (firstLine.isNotEmpty) {
      return firstLine;
    }
  }

  final localAppData = Platform.environment['LOCALAPPDATA'];
  final candidates = <String>[
    r'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
    r'C:\Program Files\Inno Setup 6\ISCC.exe',
    if (localAppData != null && localAppData.isNotEmpty)
      p.join(localAppData, 'Programs', 'Inno Setup 6', 'ISCC.exe'),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      return candidate;
    }
  }

  stderr.writeln(
    'Inno Setup 6 (ISCC.exe) was not found. Install Inno Setup 6 first '
    '(for example: winget install JRSoftware.InnoSetup).',
  );
  exit(1);
}

FileSystemEntity? _first(Directory directory, String suffix) {
  if (!directory.existsSync()) {
    return null;
  }
  final matches = directory.listSync().whereType<FileSystemEntity>().where(
    (entity) => entity.path.endsWith(suffix),
  );
  return matches.isEmpty ? null : matches.first;
}

Directory? _firstBundle(Directory root, String name) {
  if (!root.existsSync()) {
    return null;
  }
  for (final archDir in root.listSync().whereType<Directory>()) {
    final named = Directory(p.join(archDir.path, 'release', 'FlSpeak'));
    if (named.existsSync()) {
      return named;
    }
    final bundle = Directory(p.join(archDir.path, 'release', name));
    if (bundle.existsSync()) {
      return bundle;
    }
  }
  return null;
}

Directory? _firstRelease(Directory root) {
  if (!root.existsSync()) {
    return null;
  }
  for (final archDir in root.listSync().whereType<Directory>()) {
    final named = Directory(p.join(archDir.path, 'runner', 'FlSpeak'));
    if (named.existsSync()) {
      return named;
    }
    final release = Directory(p.join(archDir.path, 'runner', 'Release'));
    if (release.existsSync()) {
      return release;
    }
  }
  return null;
}

Directory _prepareNamedDirectory(Directory source, String targetName) {
  if (p.basename(source.path) == targetName) {
    return source;
  }
  final target = Directory(p.join(source.parent.path, targetName));
  if (target.existsSync()) {
    target.deleteSync(recursive: true);
  }
  return source.renameSync(target.path);
}

String _copy(File source, String target) {
  source.copySync(target);
  return target;
}

Future<String> _archive(String source, String target) async {
  if (Platform.isMacOS) {
    // ditto 保留符号链接与扩展属性，非公证 zip 场景足够。
    await _run('ditto', [
      '-c',
      '-k',
      '--sequesterRsrc',
      '--keepParent',
      source,
      target,
    ]);
  } else if (Platform.isWindows) {
    await _run('powershell', [
      '-NoProfile',
      '-Command',
      'Compress-Archive -Force -Path "$source" -DestinationPath "$target"',
    ]);
  } else {
    final directory = p.dirname(source);
    final name = p.basename(source);
    await _run('tar', ['-czf', p.absolute(target), '-C', directory, name]);
  }
  return target;
}

Future<void> _verifyMacosSlice(String appPath, String arch) async {
  final slice = macosSlice(arch);
  final appName = p.basenameWithoutExtension(appPath);
  final binaries = <String>[p.join(appPath, 'Contents', 'MacOS', appName)];
  final frameworksDir = Directory(p.join(appPath, 'Contents', 'Frameworks'));
  if (frameworksDir.existsSync()) {
    for (final entity in frameworksDir.listSync()) {
      final base = p.basename(entity.path);
      if (entity is File && base.contains('flspeak_ffi')) {
        binaries.add(entity.path);
      } else if (entity is Directory && base == 'flspeak_ffi.framework') {
        final fwBinary = File(p.join(entity.path, 'flspeak_ffi'));
        if (fwBinary.existsSync()) {
          binaries.add(fwBinary.path);
        }
      }
    }
  }
  for (final binary in binaries) {
    final result = await Process.run('lipo', ['-archs', binary]);
    if (result.exitCode != 0) {
      stderr.writeln('lipo cannot read $binary: ${result.stderr}');
      exit(1);
    }
    try {
      checkMacosSlice(binary, result.stdout as String, slice);
    } on FormatException catch (error) {
      stderr.writeln(error.message);
      exit(1);
    }
  }
}

Future<void> _run(
  String executable,
  List<String> args, {
  bool? runInShell,
  Map<String, String>? environment,
}) async {
  stdout.writeln('> $executable ${args.join(' ')}');
  final result = await Process.start(
    executable,
    args,
    environment: environment,
    mode: ProcessStartMode.inheritStdio,
    runInShell: runInShell ?? Platform.isWindows,
  );
  final code = await result.exitCode;
  if (code != 0) {
    stderr.writeln('$executable exited with code $code');
    exit(code);
  }
}
