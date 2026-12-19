import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/i18n.dart';
import 'package:noolflow/i18n_ta.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/orders.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every tr('…') literal in lib/ (plus enum labels translated through getters).
Set<String> usedKeys() {
  final keys = <String>{};
  final re = RegExp(r"tr\('((?:[^'\\]|\\.)*)'");
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart') || f.path.contains('i18n')) continue;
    for (final m in re.allMatches(f.readAsStringSync())) {
      keys.add(m.group(1)!);
    }
  }
  return keys;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every UI string has a Tamil translation', () {
    final enumLabels = <String>[
      for (final k in LedgerKind.values) ...[k.singularEn, k.pluralEn],
      for (final m in OrderMode.values) ...[m.labelEn, m.descriptionEn],
      for (final s in OrderStatus.values) s.labelEn,
    ];
    final missing = {...usedKeys(), ...enumLabels}.where((k) => !taStrings.containsKey(k)).toList()..sort();
    expect(missing, isEmpty, reason: 'Add these to lib/i18n_ta.dart:\n${missing.join('\n')}');
  });

  test('Tamil translations keep the same {placeholders}', () {
    final ph = RegExp(r'\{\w+\}');
    final bad = taStrings.entries
        .where((e) => (ph.allMatches(e.key).map((m) => m[0]).toList()..sort()).join() !=
            (ph.allMatches(e.value).map((m) => m[0]).toList()..sort()).join())
        .map((e) => e.key)
        .toList();
    expect(bad, isEmpty);
  });

  test('no Tamil translation is left empty or still in English', () {
    final english = RegExp(r'^[\x00-\x7F]+$');
    final allowed = {'TN 01 AB 1234', 'UPI', '{kg} × {rate} = {amount}'};
    final untranslated =
        taStrings.entries.where((e) => e.value.trim().isEmpty || (english.hasMatch(e.value) && !allowed.contains(e.key))).map((e) => e.key);
    expect(untranslated, isEmpty);
  });

  group('switching language', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() async => Lang.instance.set('en'));

    test('tr() follows the selected language and fills placeholders', () async {
      expect(tr('Settings'), 'Settings');
      expect(tr('Order {no} created', {'no': '#7'}), 'Order #7 created');

      await Lang.instance.set('ta');
      expect(Lang.instance.isTamil, isTrue);
      expect(tr('Settings'), 'அமைப்புகள்');
      expect(tr('Order {no} created', {'no': '#7'}), 'ஆர்டர் #7 உருவாக்கப்பட்டது');
      expect(LedgerKind.customer.singular, 'பார்ட்டி');
      expect(OrderStatus.delivered.label, 'ஒப்படைக்கப்பட்டது');
      expect(tr('Add {kind}', {'kind': LedgerKind.driver.singular}), 'ஓட்டுநர் சேர்');
    });

    test('choice is saved on the device', () async {
      await Lang.instance.set('ta');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('app.language'), 'ta');
    });

    test('unknown text falls back to English', () async {
      await Lang.instance.set('ta');
      expect(tr('Some brand-new text'), 'Some brand-new text');
    });
  });
}
