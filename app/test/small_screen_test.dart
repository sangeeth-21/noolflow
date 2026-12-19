import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/i18n.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/orders.dart';
import 'package:noolflow/screens/payment_form_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:noolflow/screens/order_detail_screen.dart';
import 'package:noolflow/screens/order_form_screen.dart';
import 'package:noolflow/screens/orders_view.dart';
import 'package:noolflow/theme.dart';

/// Renders key screens at a typical phone size (360×780 dp) and a large
/// accessibility font, failing on any layout overflow.
void main() {
  Future<void> phone(WidgetTester tester, Widget child, {double textScale = 1.0}) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      builder: (context, w) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: w!),
      home: child,
    ));
    await tester.pump();
  }

  final big = Order({
    'id': 'o1',
    'orderNo': 1234,
    'orderDate': '2026-11-15',
    'mode': 'two_way',
    'status': 'in_transit',
    'supplier': {'id': 's1', 'name': 'Sri Lakshmi Narasimha Spinning Mills Private Limited'},
    'customer': {'id': 'c1', 'name': 'Tiruppur Knitwear Exporters Association'},
    'vehicle': {'id': 'v1', 'number': 'TN 38 AB 1234'},
    'driver': {'id': 'd1', 'name': 'Murugan Ramasamy Subramanian'},
    'yarnWeightKg': 125000.75,
    'bundles': 2500,
    'kgPerBundle': 50.0003,
    'dropArea': 'Tiruppur, Kumaran Road, Near New Bus Stand, Opposite Textile Market Gate 3',
    'loadingCharge': 12500,
    'warehouse': {'id': 'w1', 'name': 'Sri Venkateswara Cold Storage and Warehousing Company'},
    'taxPercent': 12.5,
    'taxAmount': 5105186.74,
    'billWithTax': 45946680.68,
    'commissionPerKg': 1.25,
    'commissionType': 'paid',
    'commission': 156250.94,
    'yarnPricePerKg': 312.5,
    'yarnProfitPerKg': 12.75,
    'transportCharge': 185000,
    'driverSalary': 25000,
    'otherExpenses': 18000,
    'yarnCost': 39062734.38,
    'yarnProfit': 1593759.56,
    'transportProfit': 142000,
    'profit': 1735759.56,
    'customerBill': 40841493.94,
    'notes': 'Deliver before 6 pm',
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => Lang.instance.set('en'));

  for (final (lang, scale) in [('en', 1.0), ('en', 1.3), ('ta', 1.0), ('ta', 1.3)]) {
    testWidgets('[$lang] order form fits (text ×$scale)', (t) async {
      await Lang.instance.set(lang);
      await phone(t, const OrderFormScreen(), textScale: scale);
      await t.tap(find.text(tr('{mode} profit', {'mode': OrderMode.twoWay.label})));
      await t.pump();
    });

    testWidgets('[$lang] order detail fits with long names and big amounts (text ×$scale)', (t) async {
      await Lang.instance.set(lang);
      await phone(t, OrderDetailScreen(order: big), textScale: scale);
      await t.scrollUntilVisible(find.text(tr('Party pays')).last, 300, scrollable: find.byType(Scrollable).first);
    });

    testWidgets('[$lang] order card + P&L card fit (text ×$scale)', (t) async {
      await Lang.instance.set(lang);
      await phone(
        t,
        Scaffold(
          body: ListView(padding: const EdgeInsets.all(20), children: [
            PnlCard(
              title: '1 Nov – 27 Nov 2026',
              totals: OrderTotals.fromJson({
                'orders': 1234,
                'profit': -1234567.89,
                'income': 98765432.1,
                'expenses': 99999999.99,
                'grossProfit': 87654321,
                'grossLoss': 88888888.88,
                'weightKg': 1234567.891,
              }),
            ),
            const SizedBox(height: 10),
            OrderCard(order: big),
          ]),
        ),
        textScale: scale,
      );
    });

    testWidgets('[$lang] filled order form (tax, commission, warehouse) fits (text ×$scale)', (t) async {
      await Lang.instance.set(lang);
      await phone(t, OrderFormScreen(existing: big), textScale: scale);
      await t.drag(find.byType(Scrollable).first, const Offset(0, -3000));
      await t.pump();
    });

    testWidgets('[$lang] payment form fits (text ×$scale)', (t) async {
      await Lang.instance.set(lang);
      await phone(t, const PaymentFormScreen(kind: LedgerKind.supplier, partyId: 's1', partyName: 'Sri Lakshmi Narasimha Spinning Mills'), textScale: scale);
    });
  }
}
