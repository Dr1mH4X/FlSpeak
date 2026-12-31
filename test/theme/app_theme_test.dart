import 'dart:math' as math;

import 'package:flspeak/localization.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart'
    show ElevatedSurfaceExt, InputDecorationTheme, PrismRootScope, SurfaceLevel;
import 'package:material_ui/material_ui.dart' hide InputDecorationTheme;
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('AppTheme icon and button colors', () {
    for (final brightness in [Brightness.dark, Brightness.light]) {
      testWidgets(
        'iconTheme and iconButtonTheme in $brightness are properly tinted',
        (tester) async {
          final theme = buildAppTheme(brightness);
          final scheme = theme.colorScheme;

          expect(theme.iconTheme.size, IconSizes.toolbar);
          expect(theme.iconTheme.color, scheme.onSurface);
          expect(
            theme.inputDecorationTheme.prefixIconColor,
            scheme.onSurfaceVariant,
          );
          expect(
            theme.inputDecorationTheme.suffixIconColor,
            scheme.onSurfaceVariant,
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Column(
                  children: [
                    const Icon(Icons.star_rounded),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.call_end_rounded),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.chat_bubble_rounded),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                    const IconButton(
                      onPressed: null,
                      icon: Icon(Icons.send_rounded),
                    ),
                  ],
                ),
              ),
            ),
          );

          final starColor = IconTheme.of(
            tester.element(find.byIcon(Icons.star_rounded)),
          ).color;
          final callColor = IconTheme.of(
            tester.element(find.byIcon(Icons.call_end_rounded)),
          ).color;
          final scopeColor = IconTheme.of(
            tester.element(find.byIcon(Icons.chat_bubble_rounded)),
          ).color;
          final mediaColor = IconTheme.of(
            tester.element(find.byIcon(Icons.add_photo_alternate_outlined)),
          ).color;
          final disabledColor = IconTheme.of(
            tester.element(find.byIcon(Icons.send_rounded)),
          ).color;

          expect(starColor, scheme.onSurface);
          expect(callColor, scheme.onSurfaceVariant);
          expect(scopeColor, scheme.onSurfaceVariant);
          expect(mediaColor, scheme.onSurfaceVariant);
          expect(disabledColor, scheme.onSurface.withValues(alpha: 0.38));

          // Ensure none of the icons in dark mode erroneously collapsed to solid black.
          if (brightness == Brightness.dark) {
            expect(starColor, isNot(Colors.black));
            expect(callColor, isNot(Colors.black));
            expect(scopeColor, isNot(Colors.black));
            expect(mediaColor, isNot(Colors.black));
          }
        },
      );
    }

    for (final brightness in [Brightness.dark, Brightness.light]) {
      test(
        'outline border tokens meet >= 3:1 UI boundary contrast in $brightness',
        () {
          final theme = buildAppTheme(brightness);
          final prismScheme = buildPrismColorScheme(brightness: brightness);
          final pageColor = surfaceColorFor(SurfaceLevel.page, prismScheme);
          final cardColor = surfaceColorFor(SurfaceLevel.card, prismScheme);
          final scheme = theme.colorScheme;

          expect(
            _contrastRatio(scheme.outline, pageColor),
            greaterThanOrEqualTo(3.0),
          );
          expect(
            _contrastRatio(scheme.outline, cardColor),
            greaterThanOrEqualTo(3.0),
          );

          final outlinedSide = theme.outlinedButtonTheme.style?.side?.resolve(
            const {},
          );
          expect(outlinedSide?.color, scheme.outline);
        },
      );
    }

    for (final (label, brightness, pureBlack) in const [
      ('light', Brightness.light, false),
      ('dark', Brightness.dark, false),
      ('pureBlack', Brightness.dark, true),
    ]) {
      testWidgets(
        'InputDecorationTheme is borderless at rest with distinct fill surface in $label mode',
        (tester) async {
          final theme = buildAppTheme(brightness, pureBlack: pureBlack);
          final prismScheme = buildPrismColorScheme(
            brightness: brightness,
            pureBlack: pureBlack,
          );
          final scheme = theme.colorScheme;
          final inputTheme = theme.inputDecorationTheme;

          final border = inputTheme.border as AppInputBorder;
          final enabledBorder = inputTheme.enabledBorder as AppInputBorder;
          final disabledBorder = inputTheme.disabledBorder as AppInputBorder;
          final focusedBorder = inputTheme.focusedBorder as AppInputBorder;
          final errorBorder = inputTheme.errorBorder as AppInputBorder;
          final focusedErrorBorder =
              inputTheme.focusedErrorBorder as AppInputBorder;

          expect(border.borderSide, BorderSide.none);
          expect(enabledBorder.borderSide, BorderSide.none);
          expect(disabledBorder.borderSide, BorderSide.none);
          expect(focusedBorder.borderSide.color, scheme.primary);
          expect(focusedBorder.borderSide.width, 2);
          expect(errorBorder.borderSide.color, scheme.error);
          expect(errorBorder.borderSide.width, greaterThanOrEqualTo(1.5));
          expect(focusedErrorBorder.borderSide.color, scheme.error);
          expect(focusedErrorBorder.borderSide.width, 2);

          // Ensure withAppShapes preserves BorderSide.none and never restores outline.
          final reshaped = theme.withAppShapes.inputDecorationTheme;
          expect(reshaped.border?.borderSide, BorderSide.none);

          final fillColor = inputTheme.fillColor!;
          final floatingSurface = surfaceColorFor(
            floatingSurfaceLevelFor(prismScheme),
            prismScheme,
          );
          final cardSurface = surfaceColorFor(SurfaceLevel.card, prismScheme);
          final pageSurface = surfaceColorFor(SurfaceLevel.page, prismScheme);
          final sheetSurface = surfaceColorFor(
            SurfaceLevel.page,
            prismScheme.elevated,
          );

          expect(fillColor, isNot(floatingSurface));
          expect(fillColor, isNot(cardSurface));
          expect(fillColor, isNot(pageSurface));
          expect(fillColor, isNot(sheetSurface));
          expect(
            _contrastRatio(scheme.onSurface, fillColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(scheme.onSurfaceVariant, fillColor),
            greaterThanOrEqualTo(4.5),
          );

          late Color? prismFillColor;
          late BorderSide? prismBorderSide;
          late BorderSide? prismEnabledSide;
          late BorderSide? prismDisabledSide;
          late BorderSide? prismFocusedSide;
          late BorderSide? prismErrorSide;

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => PrismRootScope(
                brightness: brightness,
                pureBlack: pureBlack,
                child: child!,
              ),
              home: Builder(
                builder: (context) {
                  final data = InputDecorationTheme.of(context);
                  prismFillColor = data.fillColor;
                  prismBorderSide = data.border?.borderSide;
                  prismEnabledSide = data.enabledBorder?.borderSide;
                  prismDisabledSide = data.disabledBorder?.borderSide;
                  prismFocusedSide = data.focusedBorder?.borderSide;
                  prismErrorSide = data.errorBorder?.borderSide;
                  return const SizedBox.shrink();
                },
              ),
            ),
          );

          expect(prismFillColor, fillColor);
          expect(prismBorderSide, BorderSide.none);
          expect(prismEnabledSide, BorderSide.none);
          expect(prismDisabledSide, BorderSide.none);
          expect(prismFocusedSide?.color, prismScheme.primary);
          expect(prismFocusedSide?.width, 2);
          expect(prismErrorSide?.color, prismScheme.error);
        },
      );
    }
  });
}
