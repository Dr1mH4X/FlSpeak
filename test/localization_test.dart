// 回归用例校验 SDK 与 material_ui 两套本地化类型同时可查。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart' as sdk_cupertino;
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as sdk;
import 'package:flutter/widgets.dart' show BuildContext, Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as ui;

import 'dart:convert';
import 'dart:io';

import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';

/// Extracts ICU argument names from an ARB message and validates brace and
/// plural/select structure. Returns occurrences in source order.
List<String> _icuArgumentNames(String message) {
  final names = <String>[];
  var index = 0;

  void skipWhitespace() {
    while (index < message.length && message.codeUnitAt(index) <= 0x20) {
      index++;
    }
  }

  String readIdentifier() {
    final start = index;
    if (index >= message.length) {
      throw FormatException('missing identifier at $index');
    }
    final first = message.codeUnitAt(index);
    final validFirst =
        (first >= 0x41 && first <= 0x5A) ||
        (first >= 0x61 && first <= 0x7A) ||
        first == 0x5F;
    if (!validFirst) {
      throw FormatException('invalid identifier at $index');
    }
    index++;
    while (index < message.length) {
      final unit = message.codeUnitAt(index);
      final valid =
          (unit >= 0x30 && unit <= 0x39) ||
          (unit >= 0x41 && unit <= 0x5A) ||
          (unit >= 0x61 && unit <= 0x7A) ||
          unit == 0x5F;
      if (!valid) break;
      index++;
    }
    return message.substring(start, index);
  }

  late void Function(bool branch) parseMessage;
  parseMessage = (bool branch) {
    while (index < message.length) {
      final char = message[index];
      if (char == '}') {
        if (branch) return;
        throw const FormatException('unexpected closing brace');
      }
      if (char != '{') {
        index++;
        continue;
      }
      index++;
      skipWhitespace();
      names.add(readIdentifier());
      skipWhitespace();
      if (index >= message.length) {
        throw const FormatException('unterminated placeholder');
      }
      if (message[index] == '}') {
        index++;
        continue;
      }
      if (message[index] != ',') {
        throw FormatException('expected comma or } at $index');
      }
      index++;
      skipWhitespace();
      final type = readIdentifier();
      skipWhitespace();
      if (type == 'plural' || type == 'select' || type == 'selectordinal') {
        if (index >= message.length || message[index] != ',') {
          throw FormatException('$type requires options at $index');
        }
        index++;
        var hasOther = false;
        while (true) {
          skipWhitespace();
          if (index >= message.length) {
            throw FormatException('unterminated $type argument');
          }
          if (message[index] == '}') {
            index++;
            break;
          }
          if (message[index] == ',') {
            index++;
            continue;
          }
          final start = index;
          if (message[index] == '=') {
            index++;
            while (index < message.length &&
                message.codeUnitAt(index) >= 0x30 &&
                message.codeUnitAt(index) <= 0x39) {
              index++;
            }
            if (index == start + 1) {
              throw FormatException('invalid numeric selector at $start');
            }
          } else {
            readIdentifier();
          }
          final selector = message.substring(start, index);
          if (selector == 'other') hasOther = true;
          skipWhitespace();
          if (index >= message.length || message[index] != '{') {
            throw FormatException('missing $type branch at $index');
          }
          index++;
          parseMessage(true);
          if (index >= message.length || message[index] != '}') {
            throw FormatException('unterminated $type branch');
          }
          index++;
          continue;
        }
        if (!hasOther) {
          throw FormatException('$type argument requires an other branch');
        }
        continue;
      }
      // Simple typed argument (number/date/time) with optional style.
      var depth = 0;
      while (index < message.length) {
        final char = message[index];
        if (char == '{') {
          depth++;
        } else if (char == '}') {
          if (depth == 0) {
            index++;
            break;
          }
          depth--;
        }
        index++;
      }
      if (depth != 0) {
        throw const FormatException('unterminated argument');
      }
    }
  };

  parseMessage(false);
  if (index != message.length) {
    throw FormatException('trailing content at $index');
  }
  return names;
}

void _validateArbPair(
  String templatePath,
  String templateRaw,
  String localePath,
  String localeRaw,
) {
  final template = (jsonDecode(templateRaw) as Map).cast<String, dynamic>();
  final locale = (jsonDecode(localeRaw) as Map).cast<String, dynamic>();
  final templateKeys = template.keys
      .where((key) => !key.startsWith('@'))
      .toSet();
  final localeKeys = locale.keys.where((key) => !key.startsWith('@')).toSet();

  expect(
    localeKeys.difference(templateKeys),
    isEmpty,
    reason: '$localePath has keys missing from $templatePath',
  );
  expect(
    templateKeys.difference(localeKeys),
    isEmpty,
    reason: '$localePath is missing keys from $templatePath',
  );

  for (final key in templateKeys.intersection(localeKeys)) {
    final templateValue = template[key];
    final localeValue = locale[key];
    expect(
      templateValue,
      isA<String>(),
      reason: '$templatePath key "$key" must be a string',
    );
    expect(
      localeValue,
      isA<String>(),
      reason: '$localePath key "$key" must be a string',
    );

    final templateArgs = _icuArgumentNames(templateValue as String);
    final localeArgs = _icuArgumentNames(localeValue as String);
    expect(
      templateArgs.toSet().toList()..sort(),
      equals(localeArgs.toSet().toList()..sort()),
      reason: 'placeholder sets differ for key "$key"',
    );

    for (final (path, map, message) in [
      (templatePath, template, templateValue),
      (localePath, locale, localeValue),
    ]) {
      final metadata = map['@$key'];
      if (metadata is! Map) continue;
      final placeholders = metadata['placeholders'];
      if (placeholders is! Map) continue;
      final declared = placeholders.keys.cast<String>().toSet();
      final actual = _icuArgumentNames(message).toSet();
      expect(
        declared,
        equals(actual),
        reason: '$path metadata placeholders differ for key "$key"',
      );
    }
  }
}

void main() {
  testWidgets('registers material_ui and Flutter SDK localizations', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      ui.MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: ui.Builder(
          builder: (value) {
            context = value;
            return const ui.SizedBox.shrink();
          },
        ),
      ),
    );

    expect(ui.MaterialLocalizations.of(context), isNotNull);
    expect(sdk.MaterialLocalizations.of(context), isNotNull);
    expect(sdk_cupertino.CupertinoLocalizations.of(context), isNotNull);
  });

  test('ARB files keep key, placeholder, and ICU structure in sync', () {
    final arbs =
        Directory('assets/arb')
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.arb'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    final template = arbs.where((file) => file.path.endsWith('intl_en.arb'));
    expect(template, hasLength(1));
    final templateRaw = template.single.readAsStringSync();

    for (final file in arbs) {
      if (file == template.single) continue;
      _validateArbPair(
        template.single.path,
        templateRaw,
        file.path,
        file.readAsStringSync(),
      );
    }
  });

  test(
    'ICU structural validation rejects unbalanced or malformed messages',
    () {
      expect(_icuArgumentNames('Hello {name}'), ['name']);
      expect(
        _icuArgumentNames('{count, plural, =1{One} other{{count} items}}'),
        ['count', 'count'],
      );
      expect(() => _icuArgumentNames('Hello {name'), throwsFormatException);
      expect(
        () => _icuArgumentNames('{count, plural, =1{One}}'),
        throwsFormatException,
      );
      expect(
        () => _icuArgumentNames('{count, plural, other{One}'),
        throwsFormatException,
      );
    },
  );
}
