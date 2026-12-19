import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/accounts.dart';
import 'package:noolflow/api.dart';
import 'package:noolflow/bill.dart';
import 'package:noolflow/ledger.dart';

Map<String, dynamic> orderLine(String date, String ref, double debit, double balance, {String? billNo, double tax = 0}) => {
      'id': 'o:$ref', 'type': 'order', 'date': date, 'ref': ref, 'description': 'Order', 'debit': debit, 'credit': 0,
      'balance': balance, 'orderId': ref,
      'meta': {
        'other': 'Sri Ganesh Spinning Mills', 'weightKg': 500, 'vehicle': 'TN39AB1234', 'mode': 'two_way',
        'dropArea': 'Gate 2', 'bundles': 10, 'kgPerBundle': 50, 'salary': 1500, 'loading': 0, 'tax': tax,
        'warehouse': 'Tiruppur Godown', 'billNo': billNo, 'transport': 5000, 'yarnValue': 101000, 'taxRate': tax > 0 ? 5 : 0,
      },
    };

Map<String, dynamic> payLine(String date, double credit, double balance) => {
      'id': 'p:$date', 'type': 'payment', 'date': date, 'ref': 'bank', 'description': 'Payment received', 'debit': 0,
      'credit': credit, 'balance': balance,
      'payment': {'id': 'p', 'method': 'bank', 'note': 'NEFT', 'amount': credit, 'side': 'credit', 'entryType': 'payment'},
    };

Statement customerStatement(List<Map<String, dynamic>> newestFirst, double balance) => Statement.fromJson(LedgerKind.customer, {
      'party': {'id': 'c1', 'name': 'Lakshmi Textiles', 'phone': '+919840012301'},
      'opening': 0, 'debit': 0, 'credit': 0, 'closing': balance, 'balance': balance, 'entries': newestFirst,
    });

void main() {
  final me = User(id: 'u', phone: '+919842798736', name: 'SKTex', createdAt: DateTime(2026));

  test('only bills since the account was last settled are sent', () {
    final st = customerStatement([
      payLine('2026-11-25', 50000, 61050), // newest
      orderLine('2026-11-21', '#3', 111050, 111050, billNo: 'INV-103', tax: 5050),
      payLine('2026-11-10', 2000, 0), // settled here
      orderLine('2026-11-01', '#1', 2000, 2000),
    ], 61050);
    expect(openEntries(st).map((e) => e.ref), ['#3', 'bank']);
  });

  test('bill: bill no., yarn, tax on yarn, payment and balance', () {
    final st = customerStatement([
      payLine('2026-11-25', 50000, 61050),
      orderLine('2026-11-21', '#3', 111050, 111050, billNo: 'INV-103', tax: 5050),
    ], 61050);
    final text = buildBill(st: st, from: me, today: DateTime(2026, 11, 30));
    expect(text, contains('*SKTex*'));
    expect(text, contains('To: *Lakshmi Textiles*'));
    expect(text, contains('*1. Bill no. INV-103*  (#3 · 21 Nov 2026)'));
    expect(text, contains('Yarn: 10 × 50 kg (500 kg)'));
    expect(text, contains('Drop: Tiruppur Godown, Gate 2'));
    expect(text, contains('Transport: ₹5,000'));
    expect(text, contains('Yarn value: ₹1,01,000'));
    expect(text, contains('GST 5% on yarn: ₹5,050'));
    expect(text, contains('*Amount: ₹1,11,050*'));
    expect(text, contains('Payment received · 25 Nov 2026 · Bank transfer: ₹50,000'));
    expect(text, contains('*To receive ₹61,050*'));
  });

  test('no bill no. typed → order number is used', () {
    final st = customerStatement([orderLine('2026-11-21', '#7', 5000, 5000)], 5000);
    expect(buildBill(st: st, from: me), contains('*1. Bill no. #7*'));
  });

  test('WhatsApp number: adds 91 to a 10-digit number', () {
    expect(whatsAppNumber('+919840012301'), '919840012301');
    expect(whatsAppNumber('98400 12301'), '919840012301');
    expect(whatsAppNumber('123'), isNull);
    expect(whatsAppNumber(null), isNull);
  });
}
