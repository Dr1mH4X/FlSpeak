import 'dart:io';

import 'package:path/path.dart' as p;

/// 验证语义化版本格式（允许附带构建号，如 0.2.0 或 0.2.0+1 或 0.2.0-beta.1）。
final _versionRegex = RegExp(
  r'^(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\+(\d+))?$',
);

/// 解析版本字符串为 `(semver, buildNumber)`。
(String semver, String buildNumber) parseVersion(
  String input, {
  String? defaultBuildNumber,
}) {
  final trimmed = input.trim();
  final match = _versionRegex.firstMatch(trimmed);
  if (match == null) {
    throw FormatException(
      'invalid version format: "$input". Use a semantic version such as 0.2.0 or 0.2.0+1.',
    );
  }
  final semver = match.group(1)!;
  final buildNumber = match.group(2) ?? defaultBuildNumber ?? '1';
  return (semver, buildNumber);
}

/// 统一更新全仓版本文件：
/// 1. 根目录 `pubspec.yaml`
/// 2. `plugins/flspeak_ffi/pubspec.yaml`
/// 3. 根目录 `Cargo.toml`
/// 4. 根目录 `Cargo.lock` 中继承工作区版本的 crate
/// 5. 根目录 `pubspec.lock` 中 `flspeak_ffi` 路径依赖
/// 6. `README.md` 与 `docs/README.zh.md` 的下载直链
List<String> bumpAllVersions(String inputVersion, {String rootDir = '.'}) {
  final (semver, buildNumber) = parseVersion(inputVersion);
  final fullDartVersion = '$semver+$buildNumber';
  final updatedFiles = <String>[];

  // 1. 根目录 pubspec.yaml
  final rootPubspecFile = File(p.join(rootDir, 'pubspec.yaml'));
  if (rootPubspecFile.existsSync()) {
    final content = rootPubspecFile.readAsStringSync();
    final updated = content.replaceFirst(
      RegExp(r'^version:\s*.*$', multiLine: true),
      'version: $fullDartVersion',
    );
    if (updated != content) {
      rootPubspecFile.writeAsStringSync(updated);
      updatedFiles.add(p.relative(rootPubspecFile.path, from: rootDir));
    }
  }

  // 2. plugins/flspeak_ffi/pubspec.yaml
  final ffiPubspecFile = File(
    p.join(rootDir, 'plugins', 'flspeak_ffi', 'pubspec.yaml'),
  );
  if (ffiPubspecFile.existsSync()) {
    final content = ffiPubspecFile.readAsStringSync();
    final updated = content.replaceFirst(
      RegExp(r'^version:\s*.*$', multiLine: true),
      'version: $semver',
    );
    if (updated != content) {
      ffiPubspecFile.writeAsStringSync(updated);
      updatedFiles.add(p.relative(ffiPubspecFile.path, from: rootDir));
    }
  }

  // 3. 根目录 Cargo.toml ([workspace.package] 下的 version)
  final cargoFile = File(p.join(rootDir, 'Cargo.toml'));
  String? cargoTomlContent;
  if (cargoFile.existsSync()) {
    final content = cargoFile.readAsStringSync();
    cargoTomlContent = content;
    final updated = _updateWorkspaceCargoVersion(content, semver);
    if (updated != content) {
      cargoFile.writeAsStringSync(updated);
      updatedFiles.add(p.relative(cargoFile.path, from: rootDir));
    }
  }

  // 4. 根目录 Cargo.lock 中继承工作区版本的本地 crate
  final cargoLockFile = File(p.join(rootDir, 'Cargo.lock'));
  if (cargoTomlContent != null && cargoLockFile.existsSync()) {
    final workspaceCrates = _collectWorkspaceCrateNames(
      rootDir,
      cargoTomlContent,
    );
    if (workspaceCrates.isNotEmpty) {
      final content = cargoLockFile.readAsStringSync();
      final updated = _updateCargoLockVersions(
        content,
        workspaceCrates,
        semver,
      );
      if (updated != content) {
        cargoLockFile.writeAsStringSync(updated);
        updatedFiles.add(p.relative(cargoLockFile.path, from: rootDir));
      }
    }
  }

  // 5. 根目录 pubspec.lock 中 plugins/flspeak_ffi 路径依赖
  final pubspecLockFile = File(p.join(rootDir, 'pubspec.lock'));
  if (pubspecLockFile.existsSync()) {
    final content = pubspecLockFile.readAsStringSync();
    final updated = _updatePubspecLockPathVersion(
      content,
      packageName: 'flspeak_ffi',
      expectedPath: 'plugins/flspeak_ffi',
      semver: semver,
    );
    if (updated != content) {
      pubspecLockFile.writeAsStringSync(updated);
      updatedFiles.add(p.relative(pubspecLockFile.path, from: rootDir));
    }
  }

  // 6. README.md / docs/README.zh.md 下载直链
  for (final parts in const [
    ['README.md'],
    ['docs', 'README.zh.md'],
  ]) {
    final readmeFile = File(p.joinAll([rootDir, ...parts]));
    if (readmeFile.existsSync()) {
      final content = readmeFile.readAsStringSync();
      final updated = _updateReadmeDownloadUrls(content, semver);
      if (updated != content) {
        readmeFile.writeAsStringSync(updated);
        updatedFiles.add(p.relative(readmeFile.path, from: rootDir));
      }
    }
  }

  return updatedFiles;
}

final _readmeDownloadUrlRegex = RegExp(
  r'(https://github\.com/Dr1mH4X/FlSpeak/releases/download/v)([^/]+)(/flspeak-)([^/]+?)(-(?:windows|macos|android|linux)-)',
);

String _updateReadmeDownloadUrls(String content, String semver) {
  return content.replaceAllMapped(_readmeDownloadUrlRegex, (match) {
    return '${match.group(1)}$semver${match.group(3)}$semver${match.group(5)}';
  });
}

String _updateWorkspaceCargoVersion(String content, String semver) {
  final lines = content.split('\n');
  var inWorkspacePackage = false;
  var replaced = false;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.startsWith('[') && line.endsWith(']')) {
      inWorkspacePackage = (line == '[workspace.package]');
    } else if (inWorkspacePackage && !replaced) {
      if (line.startsWith('version') && line.contains('=')) {
        lines[i] = 'version = "$semver"';
        replaced = true;
      }
    }
  }

  return lines.join('\n');
}

Set<String> _collectWorkspaceCrateNames(String rootDir, String rootCargoToml) {
  final members = _parseWorkspaceMembers(rootCargoToml);
  final crates = <String>{};
  for (final member in members) {
    final memberCargo = File(p.join(rootDir, member, 'Cargo.toml'));
    if (!memberCargo.existsSync()) continue;
    final name = _parseWorkspaceVersionCrateName(
      memberCargo.readAsStringSync(),
    );
    if (name != null) {
      crates.add(name);
    }
  }
  return crates;
}

List<String> _parseWorkspaceMembers(String toml) {
  final members = <String>[];
  var inWorkspace = false;
  var inMembersArray = false;
  final quotedPattern = RegExp(r'"([^"]+)"');
  for (final rawLine in toml.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (!inMembersArray && line.startsWith('[') && line.endsWith(']')) {
      inWorkspace = (line == '[workspace]');
      continue;
    }
    if (!inWorkspace) continue;
    if (!inMembersArray) {
      final m = RegExp(r'^members\s*=\s*\[(.*)').firstMatch(line);
      if (m == null) continue;
      final rest = m.group(1)!;
      final closeIdx = rest.indexOf(']');
      final slice = closeIdx >= 0 ? rest.substring(0, closeIdx) : rest;
      for (final q in quotedPattern.allMatches(slice)) {
        members.add(q.group(1)!);
      }
      inMembersArray = closeIdx < 0;
    } else {
      final closeIdx = line.indexOf(']');
      final slice = closeIdx >= 0 ? line.substring(0, closeIdx) : line;
      for (final q in quotedPattern.allMatches(slice)) {
        members.add(q.group(1)!);
      }
      if (closeIdx >= 0) {
        inMembersArray = false;
      }
    }
  }
  return members;
}

String? _parseWorkspaceVersionCrateName(String toml) {
  var inPackage = false;
  String? name;
  var usesWorkspaceVersion = false;
  for (final rawLine in toml.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      inPackage = (line == '[package]');
      continue;
    }
    if (!inPackage) continue;
    final nameMatch = RegExp(r'^name\s*=\s*"([^"]+)"').firstMatch(line);
    if (nameMatch != null) {
      name = nameMatch.group(1);
    } else if (RegExp(
      r'^version\.workspace\s*=\s*true\b|^version\s*=\s*\{\s*workspace\s*=\s*true\b',
    ).hasMatch(line)) {
      usesWorkspaceVersion = true;
    }
  }
  return usesWorkspaceVersion ? name : null;
}

String _updateCargoLockVersions(
  String content,
  Set<String> workspaceCrates,
  String semver,
) {
  final lines = content.split('\n');
  var i = 0;
  while (i < lines.length) {
    if (lines[i].trim() != '[[package]]') {
      i++;
      continue;
    }
    var end = i + 1;
    while (end < lines.length && !lines[end].trim().startsWith('[')) {
      end++;
    }
    String? name;
    var hasSource = false;
    var versionIdx = -1;
    for (var j = i + 1; j < end; j++) {
      final trimmed = lines[j].trim();
      final nameMatch = RegExp(r'^name\s*=\s*"([^"]+)"$').firstMatch(trimmed);
      if (nameMatch != null) {
        name = nameMatch.group(1);
      } else if (trimmed.startsWith('source') && trimmed.contains('=')) {
        hasSource = true;
      } else if (RegExp(r'^version\s*=\s*"[^"]+"$').hasMatch(trimmed)) {
        versionIdx = j;
      }
    }
    if (!hasSource &&
        name != null &&
        workspaceCrates.contains(name) &&
        versionIdx >= 0) {
      lines[versionIdx] = 'version = "$semver"';
    }
    i = end;
  }
  return lines.join('\n');
}

String _updatePubspecLockPathVersion(
  String content, {
  required String packageName,
  required String expectedPath,
  required String semver,
}) {
  final lines = content.split('\n');
  var inPackages = false;
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();
    if (!inPackages) {
      if (trimmed == 'packages:') {
        inPackages = true;
      }
      i++;
      continue;
    }
    if (trimmed.isNotEmpty &&
        !trimmed.startsWith('#') &&
        !line.startsWith(' ')) {
      break;
    }
    final pkgMatch = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(line);
    if (pkgMatch == null) {
      i++;
      continue;
    }
    var end = i + 1;
    while (end < lines.length) {
      final next = lines[end];
      final nextTrimmed = next.trim();
      if (nextTrimmed.isNotEmpty &&
          !nextTrimmed.startsWith('#') &&
          !next.startsWith('    ')) {
        break;
      }
      end++;
    }
    if (pkgMatch.group(1) == packageName) {
      var isPathSource = false;
      var matchesPath = false;
      var versionIdx = -1;
      String? versionIndent;
      for (var j = i + 1; j < end; j++) {
        final t = lines[j].trim();
        if (t == 'source: path') {
          isPathSource = true;
        } else {
          final pathMatch = RegExp(r'''^path:\s*["']?([^"']+)["']?\s*$''')
              .firstMatch(t);
          if (pathMatch != null && pathMatch.group(1) == expectedPath) {
            matchesPath = true;
          }
          final verMatch = RegExp(r'''^(\s*)version:\s*["']?([^"']+)["']?\s*$''')
              .firstMatch(lines[j]);
          if (verMatch != null) {
            versionIdx = j;
            versionIndent = verMatch.group(1);
          }
        }
      }
      if (isPathSource &&
          matchesPath &&
          versionIdx >= 0 &&
          versionIndent != null) {
        lines[versionIdx] = '${versionIndent}version: "$semver"';
      }
      break;
    }
    i = end;
  }
  return lines.join('\n');
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart tool/bump_version.dart <version>');
    stderr.writeln('example: dart tool/bump_version.dart 0.2.0');
    stderr.writeln('         dart tool/bump_version.dart 0.2.0+2');
    exit(1);
  }

  final version = args.first;
  try {
    final (semver, buildNumber) = parseVersion(version);
    stdout.writeln(
      'syncing versions across the repository: $semver (build $buildNumber)...',
    );
    final updated = bumpAllVersions(version);
    if (updated.isEmpty) {
      stdout.writeln('all version files are already up to date.');
    } else {
      stdout.writeln('updated the following files:');
      for (final file in updated) {
        stdout.writeln('  - $file');
      }
    }
  } catch (e) {
    stderr.writeln('failed to update versions: $e');
    exit(1);
  }
}
