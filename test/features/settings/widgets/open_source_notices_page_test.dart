import 'package:flutter/foundation.dart' show LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide AlertDialog, Divider, TextButton;

import 'package:flspeak/features/settings/widgets/open_source_notices_page.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

void main() {
  Widget buildApp({
    required Widget child,
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('zh'),
  }) {
    return MaterialApp(
      theme: buildAppTheme(brightness),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      builder: (context, child) =>
          PrismRootScope(brightness: brightness, child: child!),
      home: child,
    );
  }

  test(
    'parses COMPONENTS and LICENSES sections and merges LicenseRegistry',
    () {
      const sampleRaw = '''
NOTICES FOR THIRD PARTY SOFTWARE THAT MAY BE CONTAINED IN PORTIONS OF THIS PRODUCT.

COMPONENTS:

alpha : MIT License
beta : Apache License 2.0


LICENSES:

---

MIT License
(alpha)

Permission is hereby granted, free of charge.
Line 2.

---

Apache License 2.0
(beta)

Apache License
Version 2.0, January 2004
''';

      final bundled = parseOpenSourceNotices(sampleRaw);
      expect(bundled.components.map((c) => c.name).toList(), ['alpha', 'beta']);
      expect(bundled.licenses.length, 2);

      final merged = mergeOpenSourceNotices(
        bundled: bundled,
        registryEntries: [
          const LicenseEntryWithLineBreaks(
            ['gamma', 'alpha'],
            'Copyright (c) 2024 Alpha\n\nPermission is hereby granted, free of charge.\nLine 2.',
          ),
          const LicenseEntryWithLineBreaks(
            ['delta'],
            'Copyright (c) 2025 Delta\n\nPermission is hereby granted, free of charge.\nDifferent copyright.',
          ),
          const LicenseEntryWithLineBreaks([
            'zeta',
          ], 'Apache License\nVersion 2.0, January 2004'),
        ],
      );

      expect(merged.components.map((c) => c.name).toList(), [
        'alpha',
        'beta',
        'delta',
        'gamma',
        'zeta',
      ]);
      expect(
        merged.components.where((c) => c.license.contains(' OR ')),
        isEmpty,
      );
      // Standard license titles collapse into one block while retaining unique copyrights.
      final mitGroups = merged.licenses
          .where((g) => g.title == 'MIT License')
          .toList();
      expect(mitGroups.length, 1);
      expect(mitGroups.first.components, ['alpha', 'delta', 'gamma']);
      expect(mitGroups.first.text, contains('Copyright (c) 2024 Alpha'));
      expect(mitGroups.first.text, contains('Copyright (c) 2025 Delta'));
      expect(
        merged.licenses.where((g) => g.title == 'Apache License 2.0'),
        hasLength(1),
      );
    },
  );

  test('builds chunked blocks for intro, components, and licenses', () {
    final components = List.generate(
      40,
      (i) => NoticeComponent(name: 'pkg_$i', license: 'MIT License'),
    );
    final body = List.generate(60, (i) => 'line $i').join('\n');
    final blocks = buildOpenSourceNoticeBlocks(
      OpenSourceNoticesData(
        intro: openSourceNoticesIntro,
        components: components,
        licenses: [
          NoticeLicenseGroup(
            title: 'MIT License',
            components: const ['pkg_0'],
            text: body,
          ),
        ],
      ),
    );

    expect(blocks.whereType<NoticeIntroBlock>(), hasLength(1));
    expect(blocks.whereType<NoticeSectionHeadingBlock>(), hasLength(2));
    expect(blocks.whereType<NoticeComponentChunkBlock>(), hasLength(2));
    expect(blocks.whereType<NoticeDividerBlock>(), hasLength(1));
    expect(blocks.whereType<NoticeLicenseHeaderBlock>(), hasLength(1));
    expect(blocks.whereType<NoticeLicenseTextChunkBlock>(), hasLength(3));
  });

  test('loads bundled THIRD_PARTY_NOTICES asset cleanly', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await loadOpenSourceNotices(
      registryStream: const Stream.empty(),
    );
    final names = data.components.map((c) => c.name).toSet();
    expect(names, containsAll(['FlClash', 'DeepFilterNet', 'prism_ui']));
    expect(data.components.where((c) => c.license.contains(' OR ')), isEmpty);
    expect(data.licenses.where((g) => g.title == 'MIT License'), hasLength(1));
    expect(
      data.licenses.where((g) => g.title == 'GNU General Public License v3.0'),
      hasLength(1),
    );
    expect(data.licenses, isNotEmpty);
  });

  test(
    'streams LicenseRegistry entries and builds blocks off main isolate',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final blocks = await loadOpenSourceNoticeBlocks(
        registryStream: Stream.fromIterable(const [
          LicenseEntryWithLineBreaks(
            ['sample_dart_pkg'],
            'Copyright (c) 2025 Sample\n\nPermission is hereby granted, free of charge.',
          ),
        ]),
      );

      expect(
        blocks.whereType<NoticeComponentChunkBlock>().any(
          (b) => b.text.contains('sample_dart_pkg : MIT License'),
        ),
        isTrue,
      );
      expect(
        blocks.whereType<NoticeLicenseHeaderBlock>().where(
          (b) => b.title == 'MIT License',
        ),
        hasLength(1),
      );
      expect(
        blocks.whereType<NoticeLicenseTextChunkBlock>().any(
          (b) => b.text.contains('Copyright (c) 2025 Sample'),
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'renders long-scroll notices cleanly in dark mode without tooltips',
    (tester) async {
      await tester.pumpWidget(
        buildApp(
          brightness: Brightness.dark,
          child: OpenSourceNoticesPage(
            loader: () async => const OpenSourceNoticesData(
              intro: openSourceNoticesIntro,
              components: [
                NoticeComponent(name: 'FlClash', license: 'GPL-3.0'),
                NoticeComponent(name: 'serde', license: 'MIT OR Apache-2.0'),
              ],
              licenses: [
                NoticeLicenseGroup(
                  title: 'MIT License',
                  components: ['serde'],
                  text: 'Permission is hereby granted, free of charge.',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('open-source-notices-list')),
        findsOneWidget,
      );
      expect(find.text('COMPONENTS:'), findsOneWidget);
      expect(find.textContaining('FlClash : GPL-3.0'), findsOneWidget);
      expect(find.text('LICENSES:'), findsOneWidget);
      expect(find.byType(Tooltip), findsNothing);
    },
  );

  testWidgets('shows explicit error state when loading fails', (tester) async {
    final zh = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(
      buildApp(
        child: OpenSourceNoticesPage(
          loader: () async => throw StateError('missing asset'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('open-source-notices-error')),
      findsOneWidget,
    );
    expect(find.text(zh.aboutOpenSourceNoticesFailed), findsOneWidget);
  });

  testWidgets('dismisses pushed page on Escape and back button', (
    tester,
  ) async {
    final zh = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(
      buildApp(
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              showExtend<void>(
                context,
                props: const ExtendProps(forceFull: true),
                builder: (_) => OpenSourceNoticesPage(
                  loader: () async => const OpenSourceNoticesData(
                    intro: openSourceNoticesIntro,
                    components: [
                      NoticeComponent(name: 'alpha', license: 'MIT License'),
                    ],
                    licenses: [],
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(zh.aboutOpenSourceNotices), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('open-source-notices-list')),
      findsNothing,
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final backBtn = find.bySemanticsLabel(
      MaterialLocalizations.of(
        tester.element(find.byType(OpenSourceNoticesPage)),
      ).backButtonTooltip,
    );
    await tester.tap(backBtn);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('open-source-notices-list')),
      findsNothing,
    );
  });
}
