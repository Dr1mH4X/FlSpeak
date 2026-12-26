// Adapted from FlClash (be84736, GPL-3.0): lib/common/dialog.dart & lib/providers/actions/common.dart. See assets/THIRD_PARTY_NOTICES.txt.

import 'package:material_ui/material_ui.dart'
    hide
        AlertDialog,
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        SelectableText,
        Switch,
        TextButton;

import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import 'prism.dart';

/// 解析后的 Release 更新日志分节。
class ReleaseNotesSection {
  const ReleaseNotesSection({required this.title, required this.entries});

  final String title;
  final List<String> entries;
}

/// 解析后的 Release 更新日志。
class ParsedReleaseNotes {
  const ParsedReleaseNotes({
    this.summary,
    this.sections = const [],
    this.looseEntries = const [],
  });

  final String? summary;
  final List<ReleaseNotesSection> sections;
  final List<String> looseEntries;

  bool get isEmpty =>
      (summary == null || summary!.isEmpty) &&
      sections.isEmpty &&
      looseEntries.isEmpty;
}

final _h1HeadingPattern = RegExp(r'^#\s+');
final _h2HeadingPattern = RegExp(r'^##\s+(.+)$');
final _bulletPattern = RegExp(r'^[ \t]*[-*][ \t]+(.+)$');
final _ignoredSections = {'贡献者', 'contributors'};
final _breakingSections = {
  '升级注意',
  '破坏性变更',
  'breaking',
  'breaking changes',
  'upgrade notes',
};
final _fullChangelogPattern = RegExp(r'^\*\*Full Changelog\*\*:');
final _zhHeadingPattern = RegExp(r'^##\s+(?:新增|修复|优化|其他|升级注意|贡献者)\s*$');

String _selectLanguageBlock(String normalized, {required bool preferChinese}) {
  final blocks = <String>[];
  final current = <String>[];
  for (final line in normalized.split('\n')) {
    if (line.trim() == '---') {
      final chunk = current.join('\n').trim();
      if (chunk.isNotEmpty) blocks.add(chunk);
      current.clear();
      continue;
    }
    current.add(line);
  }
  final tail = current.join('\n').trim();
  if (tail.isNotEmpty) blocks.add(tail);
  if (blocks.length < 2) return normalized;
  final zhIdx = blocks.indexWhere(
    (b) => b.split('\n').any((l) => _zhHeadingPattern.hasMatch(l.trim())),
  );
  if (preferChinese) {
    return zhIdx >= 0 ? blocks[zhIdx] : blocks.last;
  }
  if (zhIdx == 0) return blocks[1];
  return blocks.first;
}

/// 解析 `docs/release/<tag>.md` 风格（含英文 `---` 中文双语分块）或通用 Markdown Release 正文。
ParsedReleaseNotes parseReleaseNotes(
  String? rawBody, {
  bool preferChinese = true,
}) {
  if (rawBody == null) {
    return const ParsedReleaseNotes();
  }
  final normalized = rawBody.replaceAll('\r\n', '\n');
  final selected = _selectLanguageBlock(
    normalized,
    preferChinese: preferChinese,
  );
  final lines = selected.split('\n');
  final summaryBuffer = <String>[];
  final sections = <ReleaseNotesSection>[];
  final looseEntries = <String>[];

  String? currentHeading;
  var currentEntries = <String>[];
  var sawH1 = false;
  var inIgnoredSection = false;

  void flushSection() {
    if (currentHeading != null &&
        !inIgnoredSection &&
        currentEntries.isNotEmpty) {
      sections.add(
        ReleaseNotesSection(
          title: currentHeading,
          entries: List.unmodifiable(currentEntries),
        ),
      );
    }
    currentEntries = <String>[];
  }

  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || _fullChangelogPattern.hasMatch(trimmed)) {
      continue;
    }
    if (!sawH1 &&
        currentHeading == null &&
        _h1HeadingPattern.hasMatch(trimmed)) {
      sawH1 = true;
      continue;
    }
    final h2Match = _h2HeadingPattern.firstMatch(trimmed);
    if (h2Match != null) {
      flushSection();
      currentHeading = h2Match.group(1)!.trim();
      inIgnoredSection = _ignoredSections.contains(
        currentHeading.toLowerCase(),
      );
      continue;
    }
    if (inIgnoredSection) {
      continue;
    }
    final bulletMatch = _bulletPattern.firstMatch(rawLine);
    if (bulletMatch != null) {
      final item = bulletMatch.group(1)!.trim();
      if (item.isNotEmpty) {
        if (currentHeading != null) {
          currentEntries.add(item);
        } else {
          looseEntries.add(item);
        }
      }
      continue;
    }
    if (currentHeading == null) {
      summaryBuffer.add(trimmed);
    } else {
      currentEntries.add(trimmed);
    }
  }
  flushSection();

  return ParsedReleaseNotes(
    summary: summaryBuffer.isEmpty ? null : summaryBuffer.join('\n'),
    sections: List.unmodifiable(sections),
    looseEntries: List.unmodifiable(looseEntries),
  );
}

/// 构造更新弹窗正文 `TextSpan`（沿用 FlClash 分节高亮与条目样式）。
TextSpan buildReleaseNotesSpan(
  BuildContext context, {
  required String version,
  String? releaseNotes,
  required String fallbackMessage,
}) {
  final scheme = context.scheme;
  final displayTag = version.startsWith('v') ? version : 'v$version';
  final preferChinese = Localizations.localeOf(context).languageCode == 'zh';
  final parsed = parseReleaseNotes(releaseNotes, preferChinese: preferChinese);
  final bodyStyle = AppTextStyle.subheadline.of(context);

  final children = <InlineSpan>[];
  if (parsed.isEmpty) {
    children.add(TextSpan(text: '\n$fallbackMessage', style: bodyStyle));
  } else {
    if (parsed.summary case final summary?) {
      children.add(TextSpan(text: '\n$summary\n', style: bodyStyle));
    }
    if (parsed.sections.isNotEmpty) {
      for (final section in parsed.sections) {
        final isBreaking = _breakingSections.contains(
          section.title.toLowerCase(),
        );
        children.add(
          TextSpan(
            text: '\n${section.title}\n',
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: isBreaking ? scheme.error : scheme.primary),
          ),
        );
        for (final entry in section.entries) {
          children.add(TextSpan(text: '• $entry\n', style: bodyStyle));
        }
      }
    } else if (parsed.looseEntries.isNotEmpty) {
      children.add(TextSpan(text: '\n', style: bodyStyle));
      for (final entry in parsed.looseEntries) {
        children.add(TextSpan(text: '• $entry\n', style: bodyStyle));
      }
    }
  }

  return TextSpan(
    text: '$displayTag\n',
    style: AppTextStyle.title2.of(context),
    children: children,
  );
}

/// 弹出「发现新版本」对话框。
///
/// 返回 `true` 表示用户选择前往下载，`false` 表示点击次按钮（自动检查时为「不再提醒」，
/// 手动触发时为「取消」），`null` 表示点击空白处或按 Esc 关闭。
Future<bool?> showUpdateAvailableDialog(
  BuildContext context, {
  required String version,
  String? releaseNotes,
  required bool showDoNotRemind,
}) {
  final l10n = AppLocalizations.of(context);
  return showFloatingDialog<bool>(
    context: context,
    child: Builder(
      builder: (dialogContext) => AlertDialog(
        title: l10n.updateDiscoverNewVersion,
        actions: [
          TextButton(
            key: ValueKey(
              showDoNotRemind
                  ? 'update-dialog-no-remind'
                  : 'update-dialog-cancel',
            ),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              showDoNotRemind ? l10n.updateNoLongerRemind : l10n.commonCancel,
            ),
          ),
          TextButton(
            key: const ValueKey('update-dialog-download'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.updateGoDownload),
          ),
        ],
        child: SelectableText.rich(
          buildReleaseNotesSpan(
            dialogContext,
            version: version,
            releaseNotes: releaseNotes,
            fallbackMessage: l10n.updateAvailableBadge(version),
          ),
          style: const TextStyle(overflow: TextOverflow.visible),
        ),
      ),
    ),
  );
}

/// 弹出「已是最新版本」单按钮提示对话框。
Future<void> showUpToDateDialog(BuildContext context) {
  final l10n = AppLocalizations.of(context);
  return showFloatingDialog<void>(
    context: context,
    child: Builder(
      builder: (dialogContext) => AlertDialog(
        title: l10n.updateCheck,
        actions: [
          TextButton(
            key: const ValueKey('update-dialog-close'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.commonClose),
          ),
        ],
        child: SelectableText.rich(
          TextSpan(text: l10n.updateUpToDate),
          style: const TextStyle(overflow: TextOverflow.visible),
        ),
      ),
    ),
  );
}
