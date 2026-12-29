import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide ButtonStyle, FilledButton, TextButton;

import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/common.dart';
import 'package:flspeak/widgets/prism.dart';

void main() {
  Widget harness({
    required Brightness brightness,
    required Size size,
    required Widget child,
  }) {
    return MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        theme: buildAppTheme(brightness),
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, inner) =>
            PrismRootScope(brightness: brightness, child: inner!),
        home: Scaffold(body: Center(child: child)),
      ),
    );
  }

  for (final count in [1, 2, 3]) {
    testWidgets(
      'wide screen renders $count equal-width 48px pill buttons in a Row',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          harness(
            brightness: Brightness.light,
            size: const Size(1024, 768),
            child: SizedBox(
              width: 360,
              child: ModalActionBar(
                actions: [
                  for (var i = 0; i < count; i++)
                    ModalAction(
                      label: 'Action $i',
                      tone: i == count - 1
                          ? ModalActionTone.primary
                          : ModalActionTone.secondary,
                      onPressed: () {},
                    ),
                ],
              ),
            ),
          ),
        );

        final barRect = tester.getRect(find.byType(ModalActionBar));
        expect(barRect.width, 360);
        expect(barRect.height, 48);

        final expectedWidth = (360 - 8 * (count - 1)) / count;
        for (var i = 0; i < count; i++) {
          final rect = tester.getRect(find.text('Action $i'));
          final buttonFinder = find.ancestor(
            of: find.text('Action $i'),
            matching: i == count - 1
                ? find.byType(FilledButton)
                : find.byType(TextButton),
          );
          final buttonRect = tester.getRect(buttonFinder);
          expect(buttonRect.height, 48);
          expect(buttonRect.width, closeTo(expectedWidth, 0.5));
          expect(rect.center.dy, closeTo(buttonRect.center.dy, 1.0));
        }
      },
    );
  }

  testWidgets(
    'compact screen stacks 3 actions vertically with primary/last on top',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        harness(
          brightness: Brightness.light,
          size: const Size(390, 844),
          child: SizedBox(
            width: 320,
            child: ModalActionBar(
              actions: [
                ModalAction(label: 'Delete', onPressed: () {}),
                ModalAction(label: 'Cancel', onPressed: () {}),
                ModalAction(
                  label: 'Save',
                  tone: ModalActionTone.primary,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );

      final saveRect = tester.getRect(
        find.widgetWithText(FilledButton, 'Save'),
      );
      final cancelRect = tester.getRect(
        find.widgetWithText(TextButton, 'Cancel'),
      );
      final deleteRect = tester.getRect(
        find.widgetWithText(TextButton, 'Delete'),
      );

      expect(saveRect.width, 320);
      expect(cancelRect.width, 320);
      expect(deleteRect.width, 320);
      expect(saveRect.height, 48);
      expect(saveRect.top, lessThan(cancelRect.top));
      expect(cancelRect.top, lessThan(deleteRect.top));
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'modalActionButtonStyle uses Prism AlertDialog tokens in ${brightness.name}',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        late Color expectedPrimaryBg;
        late Color expectedPrimaryFg;
        late Color expectedPlainBg;
        late Color expectedSecondaryFg;
        late Color expectedDestructiveFg;

        await tester.pumpWidget(
          harness(
            brightness: brightness,
            size: const Size(1024, 768),
            child: Builder(
              builder: (context) {
                final prismScheme = PrismTheme.of(context).colorScheme;
                expectedPrimaryBg = prismScheme.primary;
                expectedPrimaryFg = prismScheme.onPrimary;
                expectedPlainBg = SurfaceScope.of(context).next
                    .colorOf(prismScheme);
                expectedSecondaryFg = prismScheme.onSurface;
                expectedDestructiveFg = prismScheme.destructive;
                return ModalActionBar(
                  actions: [
                    ModalAction(label: 'Cancel', onPressed: () {}),
                    ModalAction(
                      label: 'Remove',
                      tone: ModalActionTone.destructive,
                      onPressed: () {},
                    ),
                    ModalAction(
                      label: 'Confirm',
                      tone: ModalActionTone.primary,
                      onPressed: () {},
                    ),
                  ],
                );
              },
            ),
          ),
        );

        final cancelStyle = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .style!;
        final removeStyle = tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Remove'))
            .style!;
        final confirmStyle = tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Confirm'))
            .style!;

        expect(cancelStyle.backgroundColor!.resolve({}), expectedPlainBg);
        expect(cancelStyle.foregroundColor!.resolve({}), expectedSecondaryFg);

        expect(removeStyle.backgroundColor!.resolve({}), expectedPlainBg);
        expect(removeStyle.foregroundColor!.resolve({}), expectedDestructiveFg);
        expect(
          removeStyle.backgroundColor!.resolve({}),
          isNot(equals(expectedDestructiveFg)),
        );

        expect(confirmStyle.backgroundColor!.resolve({}), expectedPrimaryBg);
        expect(confirmStyle.foregroundColor!.resolve({}), expectedPrimaryFg);
      },
    );
  }

  testWidgets('showAppModal footer stretches ModalActionBar to full width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      harness(
        brightness: Brightness.light,
        size: const Size(1024, 768),
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppModal<void>(
              context,
              title: 'Confirm',
              builder: (_) => const SizedBox(height: 40),
              footer: (modalContext) => ModalActionBar(
                actions: [
                  ModalAction(
                    label: 'Cancel',
                    onPressed: () => Navigator.of(modalContext).pop(),
                  ),
                  ModalAction(
                    label: 'OK',
                    tone: ModalActionTone.primary,
                    onPressed: () => Navigator.of(modalContext).pop(),
                  ),
                ],
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final barRect = tester.getRect(find.byType(ModalActionBar));
    expect(barRect.width, greaterThan(300));
    expect(barRect.height, 48);
  });

  testWidgets(
    'compact showAppModal keeps SheetDragHandle centered at 28px instead of stretching across the sheet',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        harness(
          brightness: Brightness.dark,
          size: const Size(390, 844),
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppModal<void>(
                context,
                title: 'Edit',
                builder: (_) => const SizedBox(height: 80),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final handlePill = find.descendant(
        of: find.byType(SheetDragHandle),
        matching: find.byType(Container),
      );
      expect(handlePill, findsOneWidget);
      expect(tester.getSize(handlePill), const Size(28, 4));
      final pillRect = tester.getRect(handlePill);
      expect(pillRect.width, lessThanOrEqualTo(28));
      expect(pillRect.center.dx, closeTo(195, 1));
    },
  );
}
