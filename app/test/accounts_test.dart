import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/accounts.dart';
import 'package:noolflow/i18n.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/screens/payment_form_screen.dart';
import 'package:noolflow/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => Lang.instance.set('en'));

  test('balance wording by party type', () {
    expect(balanceLabel(LedgerKind.customer, 157576.25), 'To receive ₹1,57,576.25');
    expect(balanceLabel(LedgerKind.supplier, 50075), 'To pay ₹50,075');
    expect(balanceLabel(LedgerKind.driver, -500), 'Advance ₹500');
    expect(balanceLabel(LedgerKind.customer, 0), 'Settled');
  });

  test('balance wording in Tamil', () async {
    await Lang.instance.set('ta');
    expect(balanceLabel(LedgerKind.customer, 5000), 'வர வேண்டியது ₹5,000');
    expect(balanceLabel(LedgerKind.supplier, 5000), 'கொடுக்க வேண்டியது ₹5,000');
  });

  test('statement parsing (same shape as the API)', () {
    final st = Statement.fromJson(LedgerKind.customer, {
      'party': {'kind': 'customer', 'id': 'c1', 'name': 'Lakshmi Tex', 'phone': '+919840000002'},
      'opening': 5000,
      'debit': 157576.25,
      'credit': 5000,
      'closing': 157576.25,
      'balance': 157576.25,
      'entries': [
        {
          'id': 'o:1', 'type': 'order', 'date': '2026-11-15', 'ref': '#2', 'description': 'x',
          'debit': 157576.25, 'credit': 0, 'balance': 157576.25, 'orderId': 'o1',
          'meta': {'other': 'Sri Mills', 'weightKg': 1000.5, 'vehicle': 'TN 38 AB 1234', 'mode': 'two_way'},
        },
        {
          'id': 'p:1', 'type': 'payment', 'date': '2026-11-01', 'ref': 'upi', 'description': 'x',
          'debit': 0, 'credit': 5000, 'balance': 0,
          'payment': {'id': 'p1', 'method': 'upi', 'note': 'part', 'amount': 5000},
        },
      ],
    });
    expect(st.name, 'Lakshmi Tex');
    expect([st.opening, st.debit, st.credit, st.balance], [5000, 157576.25, 5000, 157576.25]);
    expect(st.entries.first.isPayment, isFalse);
    expect(st.entries.first.orderId, 'o1');
    expect(st.entries.last.isPayment, isTrue);
    expect(st.entries.last.method, PayMethod.upi);
    expect(st.entries.last.paymentId, 'p1');
  });

  testWidgets('credit on a party = payment received (default), amount required', (tester) async {
    await tester.pumpWidget(_wrap(const PaymentFormScreen(kind: LedgerKind.customer, partyId: 'c1', partyName: 'Lakshmi Tex', side: 'credit')));
    expect(find.text('Payment received'), findsOneWidget);
    expect(find.text('Credit'), findsOneWidget);
    expect(find.text('Lakshmi Tex'), findsOneWidget);
    for (final m in PayMethod.values) {
      expect(find.widgetWithText(ChoiceChip, m.label), findsOneWidget);
    }
    final save = find.widgetWithText(FilledButton, 'Save entry');
    await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Enter an amount more than 0'), findsOneWidget);
  });

  testWidgets('debit on a party defaults to an adjustment that needs a reason', (tester) async {
    await tester.pumpWidget(_wrap(const PaymentFormScreen(kind: LedgerKind.customer, partyId: 'c1', partyName: 'Lakshmi Tex', side: 'debit')));
    expect(find.text('Debit entry'), findsOneWidget);
    expect(find.text('Charge / amount due'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, PayMethod.cash.label), findsNothing); // no payment method for adjustments
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '750');
    final save = find.widgetWithText(FilledButton, 'Save entry');
    await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Enter a reason for this entry'), findsOneWidget);
  });

  testWidgets('debit on a mill = payment made', (tester) async {
    await tester.pumpWidget(_wrap(const PaymentFormScreen(kind: LedgerKind.supplier, partyId: 's1', partyName: 'Sri Mills', side: 'debit')));
    expect(find.text('Payment made'), findsOneWidget);
    expect(find.text('Payment / advance'), findsOneWidget);
  });

  test('which side a normal payment goes on', () {
    expect(paymentSide(LedgerKind.customer), 'credit');
    expect(paymentSide(LedgerKind.supplier), 'debit');
    expect(paymentSide(LedgerKind.driver), 'debit');
  });
}
