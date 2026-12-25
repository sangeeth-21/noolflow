import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noolflow/api.dart';
import 'package:noolflow/orders.dart';
import 'package:noolflow/screens/order_detail_screen.dart';
import 'package:noolflow/screens/orders_view.dart';
import 'package:noolflow/screens/yarn_payment_sheet.dart';
import 'package:noolflow/theme.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Yarn payment (party → mill, one-way orders) in full or in parts, each part logged.
Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

/// One-way order, one party owing ₹21,000 (₹20,000 yarn + 5% GST), with [payments] made so far.
Map<String, dynamic> _order(List<Map<String, dynamic>> payments) {
  final paid = payments.fold<double>(0, (s, p) => s + (p['amount'] as num));
  final status = paid >= 21000 ? 'paid' : (paid > 0 ? 'partial' : 'pending');
  final yp = {
    'amount': 21000, 'yarnValue': 20000, 'tax': 1000, 'paid': paid, 'balance': 21000 - paid, 'status': status,
    'paidAt': status == 'paid' ? 1797000000 : null, 'payments': payments,
  };
  return {
    'id': 'o1', 'orderNo': 7, 'orderDate': '2026-12-20', 'mode': 'one_way', 'status': 'delivered',
    'supplier': {'id': 's1', 'name': 'Sri Mills'}, 'customer': {'id': 'c1', 'name': 'Lakshmi Tex'},
    'vehicle': {'id': 'v1', 'number': 'TN38AB1234'}, 'driver': {'id': 'd1', 'name': 'Murugan'},
    'yarnWeightKg': 100, 'yarnPricePerKg': 200, 'taxPercent': 5, 'yarnCost': 20000, 'profit': 100, 'customerBill': 100,
    'yarnPayment': yp,
    'drops': [
      {'id': 'dr1', 'seq': 1, 'customer': {'id': 'c1', 'name': 'Lakshmi Tex'}, 'weightKg': 100, 'yarnCost': 20000, 'yarnPayment': yp},
    ],
  };
}

Map<String, dynamic> _pay(String id, double amount, String date, String method, [String? note]) =>
    {'id': id, 'dropId': 'dr1', 'amount': amount, 'date': date, 'method': method, 'note': note, 'createdAt': 1797000000};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = ApiClient.instance;
  late List<Map<String, dynamic>> sent; // bodies of POST …/yarn-payments
  late List<String> deleted;

  http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'Noolflow', packageName: 'com.noolflow.app', version: '1.6.0', buildNumber: '18', buildSignature: '');
    sent = [];
    deleted = [];
    api.httpClient = MockClient((req) async {
      final key = '${req.method} ${req.url.path}';
      if (key == 'POST /api/auth/login') {
        return json(200, {'user': {'id': 'u1', 'phone': '+919876543210', 'name': 'U', 'created_at': 1}, 'accessToken': 'a', 'refreshToken': 'r'});
      }
      if (key == 'POST /api/ledger/orders/o1/yarn-payments') {
        final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
        sent.add(body);
        final amount = body['full'] == true ? 21000.0 : (body['amount'] as num).toDouble();
        return json(201, {'item': _order([_pay('p1', amount, body['date'] as String, body['method'] as String, body['note'] as String?)])});
      }
      if (req.method == 'DELETE' && req.url.path.startsWith('/api/ledger/orders/o1/yarn-payments/')) {
        deleted.add(req.url.pathSegments.last);
        return json(200, {'item': _order([])});
      }
      return json(404, {'message': 'no route $key'});
    });
    api.onSessionExpired = null;
    api.onAuthChanged = null;
    await api.login('9876543210', 'x');
  });

  /// Pumps a button that opens the sheet for [o]; the returned list gets the sheet's result.
  Future<List<Order?>> openSheet(WidgetTester tester, Order o) async {
    tester.view.physicalSize = const Size(900, 2000); // whole sheet on screen
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final result = <Order?>[];
    await tester.pumpWidget(_wrap(Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result.add(await recordYarnPayment(context, o, o.drops.first)),
          child: const Text('go'),
        ),
      ),
    )));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('full payment sends full: true and pays the whole balance', (tester) async {
    final result = await openSheet(tester, Order(_order([])));
    expect(find.text('Yarn payment to mill'), findsOneWidget);
    expect(find.text('Paid ₹0 of ₹21,000'), findsOneWidget);
    expect(find.text('Pays the full balance'), findsOneWidget); // Full is the default
    await tester.tap(find.text('UPI'));
    await tester.tap(find.text('Save as paid in full'));
    await tester.pumpAndSettle();
    expect(sent.single['full'], true);
    expect(sent.single.containsKey('amount'), isFalse);
    expect(sent.single['method'], 'upi');
    expect(sent.single['dropId'], 'dr1');
    expect(RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(sent.single['date'] as String), isTrue);
    expect(result.single?.drops.first.yarnPaid, isTrue);
  });

  testWidgets('partial payment sends the amount and note; more than the balance is refused', (tester) async {
    final result = await openSheet(tester, Order(_order([_pay('p0', 5000, '2026-12-21', 'cash')])));
    expect(find.text('Balance ₹16,000'), findsOneWidget);
    await tester.tap(find.text('Partial payment'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount paid now'), '20000');
    await tester.tap(find.text('Save payment'));
    await tester.pumpAndSettle();
    expect(find.text('More than the balance ₹16,000'), findsOneWidget);
    expect(sent, isEmpty);

    await tester.enterText(find.widgetWithText(TextFormField, 'Amount paid now'), '6000');
    await tester.enterText(find.widgetWithText(TextField, 'Note (optional)'), 'Cheque 4411');
    await tester.tap(find.text('Save payment'));
    await tester.pumpAndSettle();
    expect(sent.single, containsPair('full', false));
    expect(sent.single['amount'], 6000);
    expect(sent.single['note'], 'Cheque 4411');
    expect(result.single?.drops.first.yarnPartial, isTrue);
  });

  testWidgets('order details: part paid shows progress, the payment log and Add payment', (tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final o = Order(_order([_pay('p1', 5000, '2026-12-21', 'upi', 'UPI ref 9'), _pay('p2', 6000, '2026-12-23', 'cash')]));
    await tester.pumpWidget(_wrap(OrderDetailScreen(order: o)));
    expect(find.text('Part paid', skipOffstage: false), findsOneWidget);
    expect(find.text('Paid ₹11,000 of ₹21,000', skipOffstage: false), findsOneWidget);
    expect(find.text('Balance ₹10,000', skipOffstage: false), findsOneWidget);
    expect(find.text('21 Dec 2026 · UPI', skipOffstage: false), findsOneWidget);
    expect(find.text('23 Dec 2026 · Cash', skipOffstage: false), findsOneWidget);
    expect(find.text('UPI ref 9', skipOffstage: false), findsOneWidget);
    expect(find.text('Add payment', skipOffstage: false), findsOneWidget);

    // Remove a payment entered by mistake.
    await tester.tap(find.byTooltip('Delete').first);
    await tester.pumpAndSettle();
    expect(find.text('Delete this payment?'), findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(deleted, ['p1']);
    expect(find.text('Record payment', skipOffstage: false), findsOneWidget); // nothing paid now
  });

  testWidgets('paid in full: no pay button, paid date shown', (tester) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_wrap(OrderDetailScreen(order: Order(_order([_pay('p1', 21000, '2026-12-24', 'bank')])))));
    expect(find.text('Record payment', skipOffstage: false), findsNothing);
    expect(find.text('Add payment', skipOffstage: false), findsNothing);
    expect(find.textContaining('Paid in full on', skipOffstage: false), findsOneWidget);
  });

  testWidgets('order card: part paid shows what is still due', (tester) async {
    await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(_order([_pay('p1', 5000, '2026-12-21', 'cash')]))))));
    expect(find.text('Yarn to mill: ₹16,000 of ₹21,000 due'), findsOneWidget);
    expect(find.text('Part paid'), findsOneWidget);
  });
}
