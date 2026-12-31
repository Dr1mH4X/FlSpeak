import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        InputDecorationTheme,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton,
        TextField;

import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/glyph_segmented_control.dart';
import 'package:flspeak/widgets/prism.dart';

Widget _wrapApp(Widget home, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    locale: locale,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) =>
        PrismRootScope(brightness: Brightness.light, child: child!),
    home: Scaffold(body: home),
  );
}

Rect _globalSemanticsRect(SemanticsNode node) {
  var rect = node.rect;
  SemanticsNode? current = node;
  while (current != null) {
    final transform = current.transform;
    if (transform != null) {
      rect = MatrixUtils.transformRect(transform, rect);
    }
    current = current.parent;
  }
  return rect;
}

List<SemanticsNode> _descendantsOf(SemanticsNode root) {
  final nodes = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    node.visitChildren((child) {
      nodes.add(child);
      visit(child);
      return true;
    });
  }

  visit(root);
  return nodes;
}

List<SemanticsNode> _ancestorsOf(SemanticsNode node) {
  final ancestors = <SemanticsNode>[];
  var parent = node.parent;
  while (parent != null) {
    ancestors.add(parent);
    parent = parent.parent;
  }
  return ancestors;
}

bool _isDisabledNode(SemanticsNode node) {
  final flags = node.getSemanticsData().flagsCollection;
  return flags.isEnabled == Tristate.isFalse;
}

void main() {
  testWidgets(
    'SnapSheetRoute exposes sheet options inside visible semantic bounds after opening',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => TextButton(
                key: const ValueKey('open-sheet'),
                onPressed: () {
                  Navigator.of(context).push<void>(
                    SnapSheetRoute<void>(
                      fitsContent: true,
                      sheetBarrierColor: Colors.black26,
                      barrierLabel: 'Dismiss',
                      builder: (_, _) => Material(
                        type: MaterialType.transparency,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SheetDragHandle(),
                            for (final option in [
                              'Channel',
                              'Server',
                              'Direct',
                            ])
                              Semantics(
                                container: true,
                                inMutuallyExclusiveGroup: true,
                                checked: option == 'Channel',
                                selected: option == 'Channel',
                                enabled: true,
                                label: option,
                                onTap: () {},
                                child: ExcludeSemantics(
                                  child: SizedBox(
                                    height: 48,
                                    child: Center(child: Text(option)),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();

        final dpr = tester.view.devicePixelRatio;
        for (final option in ['Channel', 'Server', 'Direct']) {
          final node = tester.getSemantics(find.bySemanticsLabel(option));
          final globalRect = _globalSemanticsRect(node);
          final visualRect = tester.getRect(find.text(option));
          expect(globalRect.height / dpr, closeTo(48, 2));
          expect(globalRect.top / dpr, lessThanOrEqualTo(visualRect.top + 1));
          expect(
            globalRect.bottom / dpr,
            greaterThanOrEqualTo(visualRect.bottom - 1),
          );
          expect(
            globalRect.bottom,
            lessThanOrEqualTo(tester.view.physicalSize.height + 1),
          );
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'DecorationListItem static row preserves child slider and button semantics, while radio row exposes mutually exclusive selection',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var selected = 0;
        var tappedRadio = -1;
        var sliderValue = 0.5;
        var buttonPressed = 0;

        await tester.pumpWidget(
          _wrapApp(
            StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  generateGroup([
                    DecorationListItem(
                      title: Slider(
                        key: const ValueKey('static-slider'),
                        value: sliderValue,
                        onChanged: (v) => setState(() => sliderValue = v),
                      ),
                    ),
                    DecorationListItem(
                      title: const Text('Test mic'),
                      trailing: TonalButton(
                        key: const ValueKey('static-tonal'),
                        label: 'Start test',
                        onPressed: () => buttonPressed++,
                      ),
                    ),
                  ]),
                  generateGroup([
                    for (var i = 0; i < 2; i++)
                      DecorationListItem(
                        key: ValueKey('radio-row-$i'),
                        title: Text('Option $i'),
                        radio: true,
                        isSelected: selected == i,
                        onPressed: () => setState(() {
                          selected = i;
                          tappedRadio = i;
                        }),
                      ),
                  ]),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sliderNode = tester.getSemantics(
          find.byKey(const ValueKey('static-slider')),
        );
        final tonalNode = tester.getSemantics(
          find.bySemanticsLabel('Start test'),
        );
        for (final node in [sliderNode, tonalNode]) {
          for (final ancestor in _ancestorsOf(node)) {
            expect(
              ancestor.getSemanticsData().flagsCollection.isButton,
              isFalse,
            );
            expect(_isDisabledNode(ancestor), isFalse);
          }
        }

        tester.semantics.tap(find.semantics.byLabel('Start test'));
        await tester.pumpAndSettle();
        expect(buttonPressed, 1);

        final radio0 = tester.getSemantics(
          find.byKey(const ValueKey('radio-row-0')),
        );
        final radio1 = tester.getSemantics(
          find.byKey(const ValueKey('radio-row-1')),
        );
        expect(
          radio0.getSemanticsData().flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          radio0.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        expect(
          radio0.getSemanticsData().flagsCollection.isSelected,
          Tristate.isTrue,
        );
        expect(
          radio1.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        expect(
          _descendantsOf(radio0)
              .where((n) => n.getSemanticsData().flagsCollection.isButton),
          isEmpty,
        );

        tester.semantics.tap(find.semantics.byLabel('Option 1'));
        await tester.pumpAndSettle();
        expect(tappedRadio, 1);
        expect(
          tester
              .getSemantics(find.byKey(const ValueKey('radio-row-1')))
              .getSemanticsData()
              .flagsCollection
              .isChecked,
          CheckedState.isTrue,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'DecorationListItem static radio row exposes checked state without AXUnknown on macOS, keeps invalid radio semantics, and matches interactive row height on mobile and desktop',
    (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      try {
        Widget buildGroup(String prefix) => _wrapApp(
          generateGroup([
            DecorationListItem(
              key: ValueKey('$prefix-selected'),
              title: const Text('Current role'),
              radio: true,
              isSelected: true,
              semanticHint: 'Inherited',
              onPressed: null,
            ),
            DecorationListItem(
              key: ValueKey('$prefix-interactive'),
              title: const Text('Clickable role'),
              radio: true,
              isSelected: false,
              onPressed: () {},
            ),
            DecorationListItem(
              key: ValueKey('$prefix-disabled'),
              title: const Text('Locked role'),
              radio: true,
              isSelected: false,
              onPressed: null,
            ),
            DecorationListItem(
              key: ValueKey('$prefix-invalid'),
              title: const Text('Invalid role'),
              radio: true,
              invalid: true,
              isSelected: false,
              onPressed: null,
            ),
          ]),
        );

        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await tester.pumpWidget(buildGroup('mac'));
        await tester.pumpAndSettle();

        final macSelected = tester.getSemantics(
          find.byKey(const ValueKey('mac-selected')),
        );
        final macSelectedData = macSelected.getSemanticsData();
        expect(
          macSelectedData.flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(macSelectedData.flagsCollection.isChecked, CheckedState.isTrue);
        expect(macSelectedData.flagsCollection.isSelected, Tristate.isTrue);
        expect(macSelectedData.flagsCollection.isReadOnly, isTrue);
        expect(macSelectedData.hint, 'Inherited');
        expect(_isDisabledNode(macSelected), isFalse);
        expect(macSelectedData.hasAction(SemanticsAction.tap), isFalse);
        expect(
          _descendantsOf(macSelected)
              .where((n) => n.getSemanticsData().flagsCollection.isButton),
          isEmpty,
        );

        final macDisabled = tester.getSemantics(
          find.byKey(const ValueKey('mac-disabled')),
        );
        final macDisabledData = macDisabled.getSemanticsData();
        expect(
          macDisabledData.flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(macDisabledData.flagsCollection.isChecked, CheckedState.isFalse);
        expect(macDisabledData.flagsCollection.isReadOnly, isTrue);
        expect(_isDisabledNode(macDisabled), isFalse);

        final macInvalid = tester.getSemantics(
          find.byKey(const ValueKey('mac-invalid')),
        );
        expect(
          macInvalid
              .getSemanticsData()
              .flagsCollection
              .isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          macInvalid.getSemanticsData().flagsCollection.isReadOnly,
          isTrue,
        );

        // Static and interactive rows share identical height on desktop.
        expect(
          tester.getSize(find.byKey(const ValueKey('mac-selected'))).height,
          closeTo(
            tester
                .getSize(find.byKey(const ValueKey('mac-interactive')))
                .height,
            0.01,
          ),
        );

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await tester.pumpWidget(buildGroup('android'));
        await tester.pumpAndSettle();

        final androidSelected = tester.getSemantics(
          find.byKey(const ValueKey('android-selected')),
        );
        expect(
          androidSelected
              .getSemanticsData()
              .flagsCollection
              .isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          androidSelected.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        expect(_isDisabledNode(androidSelected), isTrue);

        // Static and interactive rows share identical height under mobile TapTargetSize.padded.
        final androidStaticHeight = tester
            .getSize(find.byKey(const ValueKey('android-selected')))
            .height;
        final androidInteractiveHeight = tester
            .getSize(find.byKey(const ValueKey('android-interactive')))
            .height;
        expect(androidStaticHeight, greaterThanOrEqualTo(48));
        expect(androidStaticHeight, closeTo(androidInteractiveHeight, 0.01));
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'SegmentedControl and GlyphSegmentedControl expose mutually exclusive radio selection without nested buttons',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var mode = 'a';
        var tab = 0;

        await tester.pumpWidget(
          _wrapApp(
            StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  SegmentedControl<String>(
                    segments: const [('a', 'Alpha'), ('b', 'Beta')],
                    value: mode,
                    onChanged: (v) => setState(() => mode = v),
                  ),
                  const SizedBox(height: 12),
                  GlyphSegmentedControl<int>(
                    segments: const [
                      GlyphSegment(
                        value: 0,
                        glyph: AppGlyphs.chat,
                        label: 'Chat',
                      ),
                      GlyphSegment(
                        value: 1,
                        glyph: AppGlyphs.folder,
                        label: 'Files',
                      ),
                    ],
                    value: tab,
                    onChanged: (v) => setState(() => tab = v),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final alpha = tester.getSemantics(find.bySemanticsLabel('Alpha'));
        final beta = tester.getSemantics(find.bySemanticsLabel('Beta'));
        expect(
          alpha.getSemanticsData().flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          alpha.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        expect(
          beta.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        expect(_descendantsOf(alpha), isEmpty);

        tester.semantics.tap(find.semantics.byLabel('Beta'));
        await tester.pumpAndSettle();
        expect(mode, 'b');
        expect(
          tester
              .getSemantics(find.bySemanticsLabel('Beta'))
              .getSemanticsData()
              .flagsCollection
              .isChecked,
          CheckedState.isTrue,
        );

        final chat = tester.getSemantics(find.bySemanticsLabel('Chat'));
        final files = tester.getSemantics(find.bySemanticsLabel('Files'));
        expect(
          chat.getSemanticsData().flagsCollection.isInMutuallyExclusiveGroup,
          isTrue,
        );
        expect(
          chat.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        expect(
          files.getSemanticsData().flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        expect(_descendantsOf(chat), isEmpty);

        tester.semantics.tap(find.semantics.byLabel('Files'));
        await tester.pumpAndSettle();
        expect(tab, 1);
        expect(
          tester
              .getSemantics(find.bySemanticsLabel('Files'))
              .getSemanticsData()
              .flagsCollection
              .isChecked,
          CheckedState.isTrue,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'SearchField exposes clear button outside the text field semantics node and labels the input',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      try {
        String? lastChanged;

        await tester.pumpWidget(
          _wrapApp(
            SearchField(
              key: const ValueKey('search'),
              controller: controller,
              hintText: 'Search messages',
              onChanged: (v) => lastChanged = v,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final fieldNode = tester.getSemantics(find.byType(TextField));
        expect(
          fieldNode.getSemanticsData().flagsCollection.isTextField,
          isTrue,
        );
        expect(fieldNode.label, contains('Search messages'));

        await tester.enterText(find.byType(TextField), 'hello');
        await tester.pumpAndSettle();

        final clearNode = tester.getSemantics(
          find.bySemanticsLabel('Clear search'),
        );
        expect(clearNode.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(
          _ancestorsOf(clearNode)
              .any((n) => n.getSemanticsData().flagsCollection.isTextField),
          isFalse,
        );

        tester.semantics.tap(find.semantics.byLabel('Clear search'));
        await tester.pumpAndSettle();
        expect(controller.text, isEmpty);
        expect(lastChanged, isEmpty);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'disabled buttons avoid kDisabled restriction on macOS while keeping disabled state on Android',
    (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      try {
        Widget buildButtons(Key rowKey) => _wrapApp(
          Row(
            key: rowKey,
            children: const [
              IconButton(
                key: ValueKey('disabled-icon'),
                onPressed: null,
                icon: Icon(Icons.send_rounded, semanticLabel: 'Send'),
              ),
              FilledButton(
                key: ValueKey('disabled-filled'),
                onPressed: null,
                child: Text('Submit'),
              ),
              TonalButton(
                key: ValueKey('disabled-tonal'),
                label: 'Check',
                onPressed: null,
              ),
            ],
          ),
        );

        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await tester.pumpWidget(buildButtons(const ValueKey('macos-row')));
        await tester.pumpAndSettle();

        for (final (key, expectedLabel) in const [
          ('disabled-icon', 'Send'),
          ('disabled-filled', 'Submit'),
          ('disabled-tonal', 'Check'),
        ]) {
          final node = tester.getSemantics(find.byKey(ValueKey(key)));
          final data = node.getSemanticsData();
          expect(data.flagsCollection.isButton, isTrue);
          expect(data.flagsCollection.isReadOnly, isTrue);
          expect(_isDisabledNode(node), isFalse);
          expect(data.label, expectedLabel);
        }

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await tester.pumpWidget(buildButtons(const ValueKey('android-row')));
        await tester.pumpAndSettle();

        final androidIcon = tester.getSemantics(find.bySemanticsLabel('Send'));
        expect(_isDisabledNode(androidIcon), isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'OptionsValueButton(embedded: true) merges value label into parent row without nested button',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var pressed = 0;
        await tester.pumpWidget(
          _wrapApp(
            generateGroup([
              DecorationListItem(
                key: const ValueKey('options-row'),
                title: const Text('Language'),
                onPressed: () => pressed++,
                trailing: OptionsValueButton(
                  label: 'System',
                  onPressed: () => pressed++,
                  embedded: true,
                ),
              ),
            ]),
          ),
        );
        await tester.pumpAndSettle();

        final rowNode = tester.getSemantics(
          find.bySemanticsLabel(RegExp('Language')),
        );
        expect(rowNode.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(rowNode.label, contains('Language'));
        expect(rowNode.label, contains('System'));
        expect(
          _descendantsOf(rowNode)
              .where((n) => n.getSemanticsData().flagsCollection.isButton),
          isEmpty,
        );

        tester.semantics.tap(find.semantics.byLabel(RegExp('Language')));
        await tester.pumpAndSettle();
        expect(pressed, 1);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'FormSelectField shares InputDecorationTheme geometry, exposes single-layer button semantics, and supports keyboard open',
    (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      try {
        var selected = 'Alpha';
        late Color expectedFill;
        late EdgeInsets expectedPadding;

        await tester.pumpWidget(
          _wrapApp(
            StatefulBuilder(
              builder: (context, setState) {
                final inputTheme = InputDecorationTheme.of(context);
                expectedFill = inputTheme.fillColor!;
                expectedPadding = inputTheme.contentPadding!.resolve(
                  TextDirection.ltr,
                );
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const TextField(key: ValueKey('sibling-field')),
                      const SizedBox(height: 12),
                      FormSelectField(
                        key: const ValueKey('select-field'),
                        value: selected,
                        semanticLabel: 'Mode',
                        items: [
                          PopupMenuItem(
                            label: 'Alpha',
                            checked: selected == 'Alpha',
                            onPressed: () => setState(() => selected = 'Alpha'),
                          ),
                          PopupMenuItem(
                            label: 'Beta',
                            checked: selected == 'Beta',
                            onPressed: () => setState(() => selected = 'Beta'),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final selectFinder = find.byKey(const ValueKey('select-field'));
        final surface = tester.widget<PressSurface>(
          find.descendant(
            of: selectFinder,
            matching: find.byType(PressSurface),
          ),
        );
        expect(surface.fill, expectedFill);
        expect(surface.side, BorderSide.none);
        expect(surface.padding, expectedPadding);
        expect(surface.shape, AppShape.md);
        expect(
          find.descendant(
            of: selectFinder,
            matching: find.byWidgetPredicate(
              (w) => w is GlyphIcon && w.glyph == Glyphs.picker,
            ),
          ),
          findsOneWidget,
        );

        final fieldHeight = tester
            .getSize(find.byKey(const ValueKey('sibling-field')))
            .height;
        final selectHeight = tester.getSize(selectFinder).height;
        expect(selectHeight, closeTo(fieldHeight, 1.0));

        final node = tester.getSemantics(
          find.descendant(
            of: selectFinder,
            matching: find.byType(PressSurface),
          ),
        );
        final data = node.getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.label, contains('Mode'));
        expect(data.label, contains('Alpha'));
        expect(
          _descendantsOf(node)
              .where((n) => n.getSemanticsData().flagsCollection.isButton),
          isEmpty,
        );

        // Keyboard Tab focus renders the focused border and Enter activation opens the popup menu.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final focusedSurface = tester.widget<PressSurface>(
          find.descendant(
            of: selectFinder,
            matching: find.byType(PressSurface),
          ),
        );
        final focusedExpected = InputDecorationTheme.of(
          tester.element(selectFinder),
        ).focusedBorder!.borderSide;
        expect(focusedSurface.side, focusedExpected);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenu), findsOneWidget);

        await tester.tap(find.text('Beta'));
        await tester.pumpAndSettle();
        expect(selected, 'Beta');

        // Disabled FormSelectField uses readOnly on macOS to prevent AXUnknown.
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await tester.pumpWidget(
          _wrapApp(
            const FormSelectField(
              key: ValueKey('disabled-select'),
              value: 'Locked',
              semanticLabel: 'Mode',
              enabled: false,
              items: [PopupMenuItem(label: 'Locked', onPressed: null)],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final disabledNode = tester.getSemantics(
          find.byKey(const ValueKey('disabled-select')),
        );
        final disabledFlags = disabledNode.getSemanticsData().flagsCollection;
        expect(disabledFlags.isButton, isTrue);
        expect(disabledFlags.isReadOnly, isTrue);
        expect(_isDisabledNode(disabledNode), isFalse);
      } finally {
        semantics.dispose();
      }
    },
  );
}
