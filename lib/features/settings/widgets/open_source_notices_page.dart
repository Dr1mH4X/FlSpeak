import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show LicenseEntry, LicenseRegistry;
import 'package:flutter/services.dart' show LogicalKeyboardKey, rootBundle;
import 'package:material_ui/material_ui.dart'
    hide Divider, Scaffold, SelectionArea;

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/compact_navigation_shell.dart';
import '../../../widgets/prism.dart';
import '../../../widgets/scaffold/scaffold.dart';

const String openSourceNoticesAssetPath = 'assets/THIRD_PARTY_NOTICES.txt';
const String openSourceNoticesIntro =
    'NOTICES FOR THIRD PARTY SOFTWARE THAT MAY BE CONTAINED IN PORTIONS OF THIS PRODUCT.';

const int _componentChunkLines = 32;
const int _licenseTextChunkLines = 28;

class NoticeComponent {
  const NoticeComponent({required this.name, required this.license});

  final String name;
  final String license;
}

class NoticeLicenseGroup {
  const NoticeLicenseGroup({
    required this.title,
    required this.components,
    required this.text,
  });

  final String title;
  final List<String> components;
  final String text;
}

class OpenSourceNoticesData {
  const OpenSourceNoticesData({
    required this.intro,
    required this.components,
    required this.licenses,
  });

  final String intro;
  final List<NoticeComponent> components;
  final List<NoticeLicenseGroup> licenses;
}

sealed class NoticeBlock {
  const NoticeBlock();
}

final class NoticeIntroBlock extends NoticeBlock {
  const NoticeIntroBlock(this.text);
  final String text;
}

final class NoticeSectionHeadingBlock extends NoticeBlock {
  const NoticeSectionHeadingBlock(this.heading);
  final String heading;
}

final class NoticeComponentChunkBlock extends NoticeBlock {
  const NoticeComponentChunkBlock(this.text);
  final String text;
}

final class NoticeDividerBlock extends NoticeBlock {
  const NoticeDividerBlock();
}

final class NoticeLicenseHeaderBlock extends NoticeBlock {
  const NoticeLicenseHeaderBlock({
    required this.title,
    required this.components,
  });

  final String title;
  final String components;
}

final class NoticeLicenseTextChunkBlock extends NoticeBlock {
  const NoticeLicenseTextChunkBlock(this.text);
  final String text;
}

/// Parses the plain-text `COMPONENTS:` + `LICENSES:` notice file produced by
/// `tool/generate_notices.dart`.
OpenSourceNoticesData parseOpenSourceNotices(String raw) {
  final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final introLines = <String>[];
  final components = <NoticeComponent>[];
  final licenses = <NoticeLicenseGroup>[];

  var section = 'intro';
  var i = 0;

  while (i < lines.length) {
    final trimmed = lines[i].trim();
    if (trimmed == 'COMPONENTS:') {
      section = 'components';
      i++;
      continue;
    }
    if (trimmed == 'LICENSES:') {
      section = 'licenses';
      i++;
      break;
    }
    if (section == 'intro' && trimmed.isNotEmpty) {
      introLines.add(trimmed);
    } else if (section == 'components' && trimmed.isNotEmpty) {
      final sep = lines[i].indexOf(' : ');
      if (sep > 0) {
        components.add(
          NoticeComponent(
            name: lines[i].substring(0, sep).trim(),
            license: lines[i].substring(sep + 3).trim(),
          ),
        );
      }
    }
    i++;
  }

  // Parse `---` separated license entries.
  while (i < lines.length) {
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    if (i >= lines.length) break;
    if (lines[i].trim() == '---') {
      i++;
      continue;
    }
    final title = lines[i].trim();
    i++;
    final groupComponents = <String>[];
    if (i < lines.length) {
      final compLine = lines[i].trim();
      if (compLine.startsWith('(') && compLine.endsWith(')')) {
        groupComponents.addAll(
          compLine
              .substring(1, compLine.length - 1)
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
        i++;
      }
    }
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    final bodyLines = <String>[];
    while (i < lines.length && lines[i].trim() != '---') {
      bodyLines.add(lines[i].trimRight());
      i++;
    }
    while (bodyLines.isNotEmpty && bodyLines.last.isEmpty) {
      bodyLines.removeLast();
    }
    final body = bodyLines.join('\n');
    if (title.isNotEmpty && body.isNotEmpty) {
      licenses.add(
        NoticeLicenseGroup(
          title: title,
          components: groupComponents,
          text: body,
        ),
      );
    }
  }

  return OpenSourceNoticesData(
    intro: introLines.isEmpty ? openSourceNoticesIntro : introLines.join(' '),
    components: components,
    licenses: licenses,
  );
}

/// Merges parsed bundled notices with Flutter's runtime `LicenseRegistry`
/// entries so each standard license title appears once with deduplicated
/// copyright/attribution lines above the shared body.
OpenSourceNoticesData mergeOpenSourceNotices({
  required OpenSourceNoticesData bundled,
  required Iterable<LicenseEntry> registryEntries,
}) {
  final rawEntries = <RawLicenseEntry>[
    for (final entry in registryEntries) ?_flattenLicenseEntry(entry),
  ];
  return _mergeRawLicenseEntries(bundled: bundled, registryEntries: rawEntries);
}

typedef RawLicenseEntry = ({List<String> packages, String text});

RawLicenseEntry? _flattenLicenseEntry(LicenseEntry entry) {
  final packages = entry.packages
      .map((pkg) => pkg.trim())
      .where((pkg) => pkg.isNotEmpty)
      .toList();
  if (packages.isEmpty) return null;
  final text = entry.paragraphs
      .map((p) {
        final indent = p.indent == -1 ? '' : '  ' * p.indent;
        return p.text
            .split('\n')
            .map((line) => line.trim().isEmpty ? '' : '$indent$line')
            .join('\n');
      })
      .join('\n\n');
  if (text.trim().isEmpty) return null;
  return (packages: packages, text: text);
}

OpenSourceNoticesData _mergeRawLicenseEntries({
  required OpenSourceNoticesData bundled,
  required Iterable<RawLicenseEntry> registryEntries,
}) {
  final componentTitles = <String, Set<String>>{};
  final componentDisplayName = <String, String>{};
  final standardGroups = <String, _CollapsedLicenseGroup>{};
  final extraGroups = <_MergedGroupKey, _MutableNoticeGroup>{};

  void registerComponent(String pkg, String title) {
    final lower = pkg.toLowerCase();
    final canonical = componentDisplayName.putIfAbsent(lower, () => pkg);
    final titles = componentTitles.putIfAbsent(canonical, () => <String>{});
    if (title != 'NOTICE') {
      titles.add(_canonicalLicenseTitle(title));
    }
  }

  void addGroup(String title, Iterable<String> packages, String text) {
    final normalized = _normalizeBlock(text);
    if (normalized.isEmpty) return;
    final canonicalTitle = _canonicalLicenseTitle(title);

    if (_standardLicenseTitles.contains(canonicalTitle)) {
      final group = standardGroups.putIfAbsent(
        canonicalTitle,
        () => _CollapsedLicenseGroup(
          title: canonicalTitle,
          body: _extractStandardBody(normalized, canonicalTitle),
        ),
      );
      if (group.body.isEmpty) {
        group.body = _extractStandardBody(normalized, canonicalTitle);
      }
      for (final line in _extractAttributions(normalized)) {
        group.attributions.add(line);
      }
      for (final pkg in packages) {
        final canonical = componentDisplayName.putIfAbsent(
          pkg.toLowerCase(),
          () => pkg,
        );
        group.components.add(canonical);
        registerComponent(canonical, canonicalTitle);
      }
      return;
    }

    final key = _MergedGroupKey(
      canonicalTitle,
      _canonicalDedupText(normalized),
    );
    final group = extraGroups.putIfAbsent(
      key,
      () => _MutableNoticeGroup(title: canonicalTitle, text: normalized),
    );
    for (final pkg in packages) {
      final canonical = componentDisplayName.putIfAbsent(
        pkg.toLowerCase(),
        () => pkg,
      );
      group.components.add(canonical);
      registerComponent(canonical, canonicalTitle);
    }
  }

  for (final component in bundled.components) {
    final lower = component.name.toLowerCase();
    final canonical = componentDisplayName.putIfAbsent(
      lower,
      () => component.name,
    );
    final titles = componentTitles.putIfAbsent(canonical, () => <String>{});
    titles.add(_canonicalLicenseTitle(component.license));
  }

  for (final group in bundled.licenses) {
    addGroup(group.title, group.components, group.text);
  }

  for (final entry in registryEntries) {
    final normalized = _normalizeBlock(entry.text);
    if (normalized.isEmpty) continue;
    final title = _inferLicenseTitle(normalized);
    addGroup(title, entry.packages, normalized);
  }

  final sortedComponents =
      componentTitles.entries.map((entry) {
        final titles = entry.value;
        final display = titles.contains('Multiple License') || titles.length > 1
            ? 'Multiple License'
            : titles.isEmpty
            ? 'Unknown License'
            : _shortComponentLicense(titles.first);
        return NoticeComponent(name: entry.key, license: display);
      }).toList()..sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );

  final mergedLicenses =
      <NoticeLicenseGroup>[
        for (final group in standardGroups.values)
          NoticeLicenseGroup(
            title: group.title,
            components: group.components.toList()
              ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())),
            text: group.buildText(),
          ),
        for (final group in extraGroups.values)
          NoticeLicenseGroup(
            title: group.title,
            components: group.components.toList()
              ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())),
            text: group.text,
          ),
      ]..sort((a, b) {
        final titleCmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        if (titleCmp != 0) return titleCmp;
        final aFirst = a.components.isEmpty
            ? ''
            : a.components.first.toLowerCase();
        final bFirst = b.components.isEmpty
            ? ''
            : b.components.first.toLowerCase();
        return aFirst.compareTo(bFirst);
      });

  return OpenSourceNoticesData(
    intro: bundled.intro,
    components: sortedComponents,
    licenses: mergedLicenses,
  );
}

List<NoticeBlock> buildOpenSourceNoticeBlocks(OpenSourceNoticesData data) {
  final blocks = <NoticeBlock>[
    NoticeIntroBlock(data.intro),
    const NoticeSectionHeadingBlock('COMPONENTS:'),
  ];

  final componentLines = data.components
      .map((c) => '${c.name} : ${c.license}')
      .toList();
  for (var i = 0; i < componentLines.length; i += _componentChunkLines) {
    final end = (i + _componentChunkLines).clamp(0, componentLines.length);
    blocks.add(
      NoticeComponentChunkBlock(componentLines.sublist(i, end).join('\n')),
    );
  }

  blocks.add(const NoticeSectionHeadingBlock('LICENSES:'));

  for (final group in data.licenses) {
    blocks
      ..add(const NoticeDividerBlock())
      ..add(
        NoticeLicenseHeaderBlock(
          title: group.title,
          components: '(${group.components.join(', ')})',
        ),
      );
    final lines = group.text.split('\n');
    for (var i = 0; i < lines.length; i += _licenseTextChunkLines) {
      final end = (i + _licenseTextChunkLines).clamp(0, lines.length);
      blocks.add(NoticeLicenseTextChunkBlock(lines.sublist(i, end).join('\n')));
    }
  }

  return blocks;
}

Future<List<RawLicenseEntry>> _collectRawRegistryEntries(
  Stream<LicenseEntry> stream,
) async {
  final rawEntries = <RawLicenseEntry>[];
  await for (final entry in stream) {
    if (_flattenLicenseEntry(entry) case final flattened?) {
      rawEntries.add(flattened);
    }
  }
  return rawEntries;
}

Future<OpenSourceNoticesData> loadOpenSourceNotices({
  Future<String> Function()? loadBundledAsset,
  Stream<LicenseEntry>? registryStream,
}) async {
  // Disable asset string caching so the raw notice text is freed after parsing.
  final raw =
      await (loadBundledAsset ??
          () => rootBundle.loadString(
            openSourceNoticesAssetPath,
            cache: false,
          ))();
  final registryEntries = await _collectRawRegistryEntries(
    registryStream ?? LicenseRegistry.licenses,
  );
  return Isolate.run(() {
    final bundled = parseOpenSourceNotices(raw);
    return _mergeRawLicenseEntries(
      bundled: bundled,
      registryEntries: registryEntries,
    );
  });
}

Future<List<NoticeBlock>> loadOpenSourceNoticeBlocks({
  Future<String> Function()? loadBundledAsset,
  Stream<LicenseEntry>? registryStream,
}) async {
  final raw =
      await (loadBundledAsset ??
          () => rootBundle.loadString(
            openSourceNoticesAssetPath,
            cache: false,
          ))();
  final registryEntries = await _collectRawRegistryEntries(
    registryStream ?? LicenseRegistry.licenses,
  );
  return Isolate.run(() {
    final bundled = parseOpenSourceNotices(raw);
    final merged = _mergeRawLicenseEntries(
      bundled: bundled,
      registryEntries: registryEntries,
    );
    return buildOpenSourceNoticeBlocks(merged);
  });
}

class _MergedGroupKey {
  const _MergedGroupKey(this.title, this.normalizedText);
  final String title;
  final String normalizedText;

  @override
  bool operator ==(Object other) =>
      other is _MergedGroupKey &&
      other.title == title &&
      other.normalizedText == normalizedText;

  @override
  int get hashCode => Object.hash(title, normalizedText);
}

class _MutableNoticeGroup {
  _MutableNoticeGroup({required this.title, required this.text});
  final String title;
  final String text;
  final Set<String> components = <String>{};
}

class _CollapsedLicenseGroup {
  _CollapsedLicenseGroup({required this.title, required this.body});
  final String title;
  String body;
  final Set<String> components = <String>{};
  final Set<String> attributions = <String>{};

  String buildText() {
    if (attributions.isEmpty) return body;
    return '${attributions.join('\n')}\n\n$body';
  }
}

const Set<String> _standardLicenseTitles = {
  'MIT License',
  'Apache License 2.0',
  'BSD 3-Clause',
  'BSD 2-Clause',
  'ISC License',
  'Zlib License',
  'Mozilla Public License 2.0',
  'Unicode License 3.0',
  'GNU General Public License v3.0',
  'GNU General Public License v2.0',
  'GNU Affero General Public License v3.0',
  'CDLA-Permissive-2.0',
  'The Unlicense',
};

final _noticeAttributionPattern = RegExp(
  r'^(?:Copyright\b|\(c\)|\(C\)|©|Portions copyright\b|Written by\b|All rights reserved\b|FlClash:|DeepFilterNet:|prism_ui:|- )',
  caseSensitive: false,
);

List<String> _extractAttributions(String raw) {
  final result = <String>[];
  for (final rawLine in raw.split('\n')) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;
    final lower = trimmed.toLowerCase();
    if (lower.contains('[yyyy]') ||
        lower.contains('[name of copyright owner]') ||
        lower.contains('free software foundation, inc.') ||
        lower.contains('copyright notice and this permission notice') ||
        lower.contains('copyright notices, patent notices') ||
        lower.contains('copyright holder nor the names') ||
        lower.contains('copyright owner or entity') ||
        lower.contains('copyright license')) {
      continue;
    }
    if (_noticeAttributionPattern.hasMatch(trimmed)) {
      result.add(trimmed);
    }
  }
  return result;
}

String _extractStandardBody(String normalized, String canonicalTitle) {
  final marker = switch (canonicalTitle) {
    'MIT License' => 'Permission is hereby granted, free of charge',
    'Apache License 2.0' => 'Apache License',
    'BSD 3-Clause' ||
    'BSD 2-Clause' => 'Redistribution and use in source and binary forms',
    'ISC License' =>
      'Permission to use, copy, modify, and/or distribute this software',
    'Zlib License' => "This software is provided 'as-is'",
    'Mozilla Public License 2.0' => 'Mozilla Public License Version 2.0',
    'Unicode License 3.0' => 'UNICODE LICENSE V3',
    'GNU General Public License v3.0' ||
    'GNU General Public License v2.0' => 'GNU GENERAL PUBLIC LICENSE',
    'GNU Affero General Public License v3.0' =>
      'GNU AFFERO GENERAL PUBLIC LICENSE',
    'CDLA-Permissive-2.0' => 'Community Data License Agreement',
    'The Unlicense' => 'This is free and unencumbered software',
    _ => null,
  };
  if (marker == null) return normalized;
  final idx = normalized.indexOf(marker);
  if (idx <= 0) return normalized;
  final lineStart = normalized.lastIndexOf('\n', idx);
  return (lineStart < 0
          ? normalized.substring(idx)
          : normalized.substring(lineStart + 1))
      .trim();
}

String _canonicalLicenseTitle(String raw) => switch (raw.trim()) {
  'GPL-3.0' || 'GPL-3.0-only' => 'GNU General Public License v3.0',
  'AGPL-3.0' || 'AGPL-3.0-only' => 'GNU Affero General Public License v3.0',
  'GPL-2.0' || 'GPL-2.0-only' => 'GNU General Public License v2.0',
  _ => raw.trim(),
};

String _shortComponentLicense(String canonicalTitle) =>
    switch (canonicalTitle) {
      'GNU General Public License v3.0' => 'GPL-3.0',
      'GNU Affero General Public License v3.0' => 'AGPL-3.0',
      'GNU General Public License v2.0' => 'GPL-2.0',
      _ => canonicalTitle,
    };

String _normalizeBlock(String text) {
  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((line) => line.trimRight())
      .toList();
  while (lines.isNotEmpty && lines.first.isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

String _canonicalDedupText(String text) =>
    text.replaceAll(RegExp(r'\s+'), ' ').trim();

String _inferLicenseTitle(String content) {
  if (content.contains('GNU AFFERO GENERAL PUBLIC LICENSE')) {
    return 'GNU Affero General Public License v3.0';
  }
  if (content.contains('GNU GENERAL PUBLIC LICENSE') &&
      content.contains('Version 3')) {
    return 'GNU General Public License v3.0';
  }
  if (content.contains('GNU GENERAL PUBLIC LICENSE') &&
      content.contains('Version 2')) {
    return 'GNU General Public License v2.0';
  }
  if (content.contains('Apache License') &&
      content.contains('Version 2.0, January 2004')) {
    return 'Apache License 2.0';
  }
  if (content.contains('Mozilla Public License Version 2.0')) {
    return 'Mozilla Public License 2.0';
  }
  if (content.contains('Permission is hereby granted, free of charge')) {
    return 'MIT License';
  }
  if (content.contains('UNICODE LICENSE V3')) {
    return 'Unicode License 3.0';
  }
  if (content.contains('Redistribution and use in source and binary forms') &&
      content.contains('Neither the name of')) {
    return 'BSD 3-Clause';
  }
  if (content.contains('Redistribution and use in source and binary forms')) {
    return 'BSD 2-Clause';
  }
  if (content.contains(
    'Permission to use, copy, modify, and/or distribute this software',
  )) {
    return 'ISC License';
  }
  if (content.contains("This software is provided 'as-is'")) {
    return 'Zlib License';
  }
  if (content.contains('This is free and unencumbered software')) {
    return 'The Unlicense';
  }
  return 'Third-Party License';
}

/// 纯长卷分块浏览的开源软件声明页（由「关于」页推入）。
class OpenSourceNoticesPage extends StatefulWidget {
  const OpenSourceNoticesPage({super.key, this.loader});

  final Future<OpenSourceNoticesData> Function()? loader;

  @override
  State<OpenSourceNoticesPage> createState() => _OpenSourceNoticesPageState();
}

class _OpenSourceNoticesPageState extends State<OpenSourceNoticesPage> {
  List<NoticeBlock>? _blocks;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final List<NoticeBlock> blocks;
      if (widget.loader case final customLoader?) {
        blocks = buildOpenSourceNoticeBlocks(await customLoader());
      } else {
        blocks = await loadOpenSourceNoticeBlocks();
      }
      if (!mounted) return;
      setState(() {
        _blocks = blocks;
        _error = null;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err;
        _blocks = null;
      });
    }
  }

  void _back() {
    unawaited(Navigator.of(context).maybePop());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final compact = context.isCompact;
    final pageColor = context.pageColor;
    final scheme = context.scheme;
    final texts = context.texts;

    final bodyStyle = texts.bodySmall?.copyWith(
      fontFamily: 'monospace',
      height: 1.45,
      color: scheme.onSurfaceVariant,
    );

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _back();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: SurfaceScope(
            level: SurfaceLevel.page,
            child: Scaffold(
              backgroundColor: pageColor,
              title: l10n.aboutOpenSourceNotices,
              backAction: _back,
              showBackButton: true,
              body: Builder(
                builder: (bodyContext) {
                  final safePadding = MediaQuery.paddingOf(bodyContext);
                  final horizontal = compact ? 16.0 : 32.0;
                  final topPadding = bodyContext.contentTopPadding;
                  final bottomPadding =
                      40.0 +
                      CompactBottomInsetScope.of(bodyContext) +
                      safePadding.bottom;

                  if (_error != null) {
                    return Material(
                      color: pageColor,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal + safePadding.left,
                          topPadding,
                          horizontal + safePadding.right,
                          bottomPadding,
                        ),
                        child: Center(
                          child: Text(
                            l10n.aboutOpenSourceNoticesFailed,
                            key: const ValueKey('open-source-notices-error'),
                            style: texts.bodyMedium?.copyWith(
                              color: scheme.error,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    );
                  }

                  final blocks = _blocks;
                  if (blocks == null) {
                    return Material(
                      color: pageColor,
                      child: Padding(
                        padding: EdgeInsets.only(top: topPadding),
                        child: const Center(child: ActivityIndicator()),
                      ),
                    );
                  }

                  return Material(
                    color: pageColor,
                    child: SelectionArea(
                      child: PrismListView(
                        key: const ValueKey('open-source-notices-list'),
                        estimatedItemExtent: 120,
                        padding: EdgeInsets.fromLTRB(
                          horizontal + safePadding.left,
                          topPadding,
                          horizontal + safePadding.right,
                          bottomPadding,
                        ),
                        itemCount: blocks.length,
                        itemBuilder: (context, index) => Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 760),
                            child: SizedBox(
                              width: double.infinity,
                              child: _NoticeBlockView(
                                block: blocks[index],
                                scheme: scheme,
                                texts: texts,
                                bodyStyle: bodyStyle,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoticeBlockView extends StatelessWidget {
  const _NoticeBlockView({
    required this.block,
    required this.scheme,
    required this.texts,
    required this.bodyStyle,
  });

  final NoticeBlock block;
  final ColorScheme scheme;
  final TextTheme texts;
  final TextStyle? bodyStyle;

  @override
  Widget build(BuildContext context) {
    return switch (block) {
      NoticeIntroBlock(:final text) => Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Text(
          text,
          style: texts.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
            height: 1.45,
          ),
        ),
      ),
      NoticeSectionHeadingBlock(:final heading) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 10),
        child: Text(
          heading,
          style: texts.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
            letterSpacing: 0.4,
          ),
        ),
      ),
      NoticeComponentChunkBlock(:final text) => Text(text, style: bodyStyle),
      NoticeDividerBlock() => const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Divider(height: 1),
      ),
      NoticeLicenseHeaderBlock(:final title, :final components) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: texts.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              components,
              style: texts.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
      NoticeLicenseTextChunkBlock(:final text) => Text(text, style: bodyStyle),
    };
  }
}
