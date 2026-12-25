import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/orders.dart';
import 'package:noolflow/screens/challan_sheet.dart';
import 'package:noolflow/screens/order_detail_screen.dart';
import 'package:noolflow/screens/order_form_screen.dart';
import 'package:noolflow/screens/orders_view.dart';
import 'package:noolflow/theme.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

Map<String, dynamic> _order({double profit = 3000, String status = 'pending', String mode = 'one_way'}) => {
      'id': 'o1',
      'orderNo': 12,
      'orderDate': '2026-11-15',
      'mode': mode,
      'status': status,
      'supplier': {'id': 's1', 'name': 'Sri Spinning Mills'},
      'customer': {'id': 'c1', 'name': 'Lakshmi Textiles'},
      'vehicle': {'id': 'v1', 'number': 'TN 38 AB 1234'},
      'driver': {'id': 'd1', 'name': 'Murugan'},
      'yarnWeightKg': 1000,
      'yarnPricePerKg': 150,
      'yarnProfitPerKg': 0,
      'transportCharge': 5000,
      'driverSalary': 1500,
      'otherExpenses': 500,
      'yarnCost': 150000,
      'yarnProfit': 0,
      'transportProfit': profit,
      'profit': profit,
      'customerBill': 5000,
      'notes': null,
    };

void main() {
  group('Profit maths (must match the server)', () {
    test('one way = transport − salary − other; yarn profit ignored', () {
      final p = ProfitPreview.calc(
          mode: OrderMode.oneWay, weightKg: 1000, pricePerKg: 150, profitPerKg: 9, transport: 5000, salary: 1500, other: 500);
      expect(p.transportProfit, 3000);
      expect(p.yarnProfit, 0);
      expect(p.profit, 3000);
      expect(p.customerBill, 5000);
    });

    test('two way adds weight × profit per kg (fractional kg)', () {
      final p = ProfitPreview.calc(
          mode: OrderMode.twoWay, weightKg: 1000.5, pricePerKg: 150, profitPerKg: 2.5, transport: 5000, salary: 1500, other: 0);
      expect(p.yarnCost, 150075);
      expect(p.yarnProfit, 2501.25);
      expect(p.profit, 6001.25);
      expect(p.customerBill, 157576.25);
    });

    test('loading charge is an expense (paid to the driver)', () {
      final p = ProfitPreview.calc(
          mode: OrderMode.twoWay, weightKg: 500, pricePerKg: 200, profitPerKg: 2, transport: 5000, salary: 1500, loading: 300, other: 0);
      expect(p.transportProfit, 3200);
      expect(p.profit, 4200);
      expect(p.customerBill, 106000); // loading doesn't change the bill
    });

    test('tax is on the yarn value only (not transport) and never changes profit', () {
      final p = ProfitPreview.calc(
          mode: OrderMode.twoWay, weightKg: 500, pricePerKg: 200, profitPerKg: 2, transport: 5000, salary: 1500, loading: 300, other: 0,
          taxPercent: 5);
      expect(p.customerBill, 106000);
      expect(p.tax, 5050); // 5% of yarn 1,00,000 + yarn profit 1,000 — transport 5,000 not taxed
      expect(p.billWithTax, 111050);
      expect(p.profit, 4200);
    });

    test('commission earned adds to profit; paid reduces it', () {
      final earned = ProfitPreview.calc(
          mode: OrderMode.twoWay, weightKg: 500, pricePerKg: 200, profitPerKg: 2, transport: 5000, salary: 1500, loading: 300, other: 0,
          commissionPerKg: 1);
      expect(earned.commission, 500);
      expect(earned.profit, 4700);
      final paid = ProfitPreview.calc(
          mode: OrderMode.oneWay, weightKg: 136.5, pricePerKg: 0, profitPerKg: 0, transport: 1000, salary: 500, other: 0,
          taxPercent: 12, commissionPerKg: 0.5, commissionPaid: true);
      expect(paid.commission, -68.25);
      expect(paid.profit, 431.75);
      expect(paid.tax, 0); // one-way: no yarn on our bill, so no tax
      expect(paid.customerBill, 1000); // commission never changes the bill
    });

    test('loss when salary exceeds transport', () {
      final p = ProfitPreview.calc(
          mode: OrderMode.oneWay, weightKg: 200, pricePerKg: 0, profitPerKg: 0, transport: 1000, salary: 1500, other: 0);
      expect(p.profit, -500);
    });
  });

  group('Formatting', () {
    test('Indian rupee grouping, decimals only when needed', () {
      expect(rupee(150075), '₹1,50,075');
      expect(rupee(2501.25), '₹2,501.25');
      expect(signedRupee(-500), '−₹500');
      expect(signedRupee(3000), '+₹3,000');
      expect(kg(1000.5), '1,000.5 kg');
    });
  });

  group('Date filter', () {
    final now = DateTime(2026, 11, 27); // a Friday
    test('presets', () {
      expect(DateFilter.preset(DatePreset.today, now: now).fromIso, '2026-11-27');
      expect(DateFilter.preset(DatePreset.yesterday, now: now).toIso, '2026-11-26');
      final week = DateFilter.preset(DatePreset.thisWeek, now: now);
      expect([week.fromIso, week.toIso], ['2026-11-23', '2026-11-27']); // Monday → today
      final month = DateFilter.preset(DatePreset.thisMonth, now: now);
      expect([month.fromIso, month.toIso], ['2026-11-01', '2026-11-27']);
      final last = DateFilter.preset(DatePreset.lastMonth, now: now);
      expect([last.fromIso, last.toIso], ['2026-10-01', '2026-10-31']);
      expect(DateFilter.preset(DatePreset.all, now: now).fromIso, isNull);
    });

    test('last month across a year boundary', () {
      final f = DateFilter.preset(DatePreset.lastMonth, now: DateTime(2027, 1, 10));
      expect([f.fromIso, f.toIso], ['2026-12-01', '2026-12-31']);
    });

    test('custom range', () {
      final f = DateFilter.custom(DateTimeRange(start: DateTime(2026, 11, 5), end: DateTime(2026, 11, 9)));
      expect([f.fromIso, f.toIso], ['2026-11-05', '2026-11-09']);
      expect(f.label, '5 Nov – 9 Nov 2026');
    });
  });

  group('Order form', () {
    testWidgets('two-way shows profit per kg; one-way hides it', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      expect(find.text('One way profit'), findsOneWidget);
      expect(find.text('Two way profit'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Your profit per kg'), findsNothing);

      await tester.tap(find.text('Two way profit'));
      await tester.pump();
      final margin = find.widgetWithText(TextFormField, 'Your profit per kg');
      await tester.scrollUntilVisible(margin, 200, scrollable: find.byType(Scrollable).first);
      expect(margin, findsOneWidget);
    });

    testWidgets('yarn by bundles: 10 × 50 kg shows 500 kg', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      final bundles = find.widgetWithText(TextFormField, 'Bundles');
      await tester.scrollUntilVisible(bundles, 200, scrollable: find.byType(Scrollable).first);
      await tester.enterText(bundles, '10');
      await tester.enterText(find.widgetWithText(TextFormField, 'Kg per bundle'), '50');
      await tester.pump();
      expect(find.text('Total yarn weight'), findsOneWidget);
      expect(find.text('500 kg'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Kg per bundle'), '45.5');
      await tester.enterText(bundles, '3');
      await tester.pump();
      expect(find.text('136.5 kg'), findsOneWidget);
    });

    testWidgets('per-bundle transport, loading and commission; one-way GST stays off our bill', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      Future<void> type(String label, String value) async {
        final f = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(f);
        await tester.enterText(f, value);
        await tester.pumpAndSettle();
      }

      // 12 bundles; transport ₹60/bundle = ₹720; loading ₹10/bundle = ₹120;
      // commission ₹15/bundle = ₹180 from mill. Driver salary is per day and fuel
      // is entered separately, so neither is on the order form.
      await type('Bundles', '12');
      await type('Kg per bundle', '40');
      await type('Transport charge per bundle', '60');
      expect(find.text('12 bundles × ₹60 = ₹720 · paid by the party'), findsOneWidget);
      await type('Loading charge per bundle (optional)', '10');
      expect(find.text('12 bundles × ₹10 = ₹120 · paid to the driver'), findsOneWidget);
      await type('Commission per bundle', '15');
      expect(find.text('12 bundles × ₹15 = ₹180 · added to the mill’s account'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Driver salary (this trip)', skipOffstage: false), findsNothing);
      expect(find.widgetWithText(TextFormField, 'Diesel / petrol (optional)', skipOffstage: false), findsNothing);

      // profit = 720 − 120 + 180 = 780; party bill = transport only (no commission)
      expect(find.text('₹780'), findsOneWidget);
      expect(find.text('Party bill ₹720'), findsOneWidget);
      expect(find.text('I pay it (reduces profit)'), findsNothing); // commission always comes from the mill

      // One-way: GST goes on the yarn the party pays the mill, never on our transport bill.
      await type('Yarn price per kg', '200'); // 480 kg × ₹200 = ₹96,000
      await type('Tax (GST) %', '12');
      expect(find.text('GST ₹11,520 on the yarn (₹96,000) the party pays the mill. Not on transport.'), findsOneWidget);
      expect(find.text('Party bill ₹720'), findsOneWidget);
      expect(find.text('₹780'), findsOneWidget);
    });

    testWidgets('one bundle shows singular wording', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextFormField, 'Bundles'), '1');
      await tester.enterText(find.widgetWithText(TextFormField, 'Transport charge per bundle'), '500');
      await tester.pumpAndSettle();
      expect(find.text('1 bundle × ₹500 = ₹500 · paid by the party', skipOffstage: false), findsOneWidget);
    });

    testWidgets('bill no field is on the form', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      expect(find.widgetWithText(TextFormField, 'Bill no. (optional)'), findsOneWidget);
    });

    testWidgets('every required field is checked, even those scrolled out of view', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      // Tap Create from the top of the form: Transport charge etc. are far below the fold.
      await tester.tap(find.widgetWithText(FilledButton, 'Create order'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a mill, party, vehicle and driver.'), findsOneWidget);
      expect(find.text('Enter the drop area or choose a warehouse', skipOffstage: false), findsOneWidget);
      // Bundles, Kg per bundle, Transport charge (driver salary is per day now)
      expect(find.text('Required', skipOffstage: false), findsNWidgets(3));
    });

    testWidgets('a wrong value below the fold blocks saving and is scrolled into view', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      await tester.tap(find.textContaining('Two way').first); // tax (on yarn) is only for two-way
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextFormField, 'Tax (GST) %'), '150');
      await tester.tap(find.widgetWithText(FilledButton, 'Create order'));
      await tester.pumpAndSettle();
      expect(find.text('Must be 100 or less', skipOffstage: false), findsOneWidget);
    });

    testWidgets('saving without parties shows a clear message', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create order'));
      await tester.pump();
      expect(find.text('Choose a mill, party, vehicle and driver.'), findsOneWidget);
    });
  });

  group('Yarn payment (party → mill)', () {
    Map<String, dynamic> withYarn(String status) =>
        {..._order(), 'yarnPayment': {'amount': 120000, 'status': status, 'paidAt': status == 'paid' ? 1795800000 : null}};

    testWidgets('order card shows the yarn amount and Pending', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(withYarn('pending'))))));
      expect(find.text('Yarn to mill ₹1,20,000'), findsOneWidget);
      expect(find.text('Pending'), findsNWidgets(2)); // order status + yarn status
    });

    testWidgets('order card shows Paid', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(withYarn('paid'))))));
      expect(find.text('Paid'), findsOneWidget);
    });

    testWidgets('order details: yarn payment section (paid / pending)', (tester) async {
      tester.view.physicalSize = const Size(800, 4000); // whole (lazy) list built
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(OrderDetailScreen(order: Order(withYarn('paid')))));
      expect(find.text('YARN PAYMENT (PARTY → MILL)'), findsOneWidget);
      expect(find.text('₹1,20,000'), findsOneWidget);
      expect(find.textContaining('Paid in full on'), findsOneWidget);
      expect(find.text('Record payment'), findsNothing);
      await tester.pumpWidget(_wrap(OrderDetailScreen(key: UniqueKey(), order: Order(withYarn('pending')))));
      expect(find.textContaining('The party pays the mill directly', skipOffstage: false), findsOneWidget);
    });

    testWidgets('two-way orders have no yarn payment section', (tester) async {
      await tester.pumpWidget(_wrap(OrderDetailScreen(order: Order(_order(mode: 'two_way')))));
      expect(find.text('YARN PAYMENT (PARTY → MILL)'), findsNothing);
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(_order(mode: 'two_way'))))));
      expect(find.textContaining('Yarn to mill'), findsNothing);
    });
  });

  group('Several parties in one order', () {
    Map<String, dynamic> drop(int seq, String name, double kgs, String bill, String status) => {
          'id': 'dr$seq',
          'seq': seq,
          'customer': {'id': 'c$seq', 'name': name},
          'weightKg': kgs,
          'bundles': kgs ~/ 50,
          'kgPerBundle': 50,
          'dropArea': seq == 1 ? 'Tiruppur' : 'Palladam',
          'billNo': bill,
          'transportCharge': kgs * 5,
          'yarnCost': kgs * 150,
          'yarnProfit': 0,
          'bill': kgs * 5,
          'taxAmount': 0,
          'billWithTax': kgs * 5,
          'yarnPayment': {
            'amount': kgs * 168, // ₹150/kg + 12% GST
            'yarnValue': kgs * 150,
            'tax': kgs * 18,
            'status': status,
            'paidAt': status == 'paid' ? 1795800000 : null,
          },
        };
    Map<String, dynamic> twoDrops() => {
          ..._order(),
          'taxPercent': 12,
          'yarnPayment': {'amount': 168000, 'status': 'pending', 'paidAt': null},
          'drops': [drop(1, 'Lakshmi Textiles', 600, 'B1', 'pending'), drop(2, 'Murugan Knits', 400, 'B2', 'paid')],
        };

    testWidgets('order card lists every party, drop and bill no', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(twoDrops())))));
      expect(find.textContaining('Lakshmi Textiles + Murugan Knits', findRichText: true), findsOneWidget);
      expect(find.text('Tiruppur · Palladam'), findsOneWidget);
      expect(find.text('Bill no. B1, B2'), findsOneWidget);
      expect(find.text('1/2 paid'), findsOneWidget);
    });

    testWidgets('order details: one row and one yarn payment per party, with GST', (tester) async {
      // Tall screen so the whole (lazy) list is built.
      tester.view.physicalSize = const Size(800, 5000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrap(OrderDetailScreen(order: Order(twoDrops()))));
      expect(find.text('Party 1', skipOffstage: false), findsOneWidget);
      expect(find.text('Party 2', skipOffstage: false), findsOneWidget);
      expect(find.text('₹1,00,800', skipOffstage: false), findsOneWidget); // 600 kg × ₹150 + 12% GST
      expect(find.text('₹67,200', skipOffstage: false), findsOneWidget); // 400 kg × ₹150 + 12% GST
      expect(find.textContaining('+ GST 12% ₹10,800', skipOffstage: false), findsOneWidget);
      expect(find.text('Record payment', skipOffstage: false), findsOneWidget); // party 1 still to pay
      expect(find.textContaining('Paid in full on', skipOffstage: false), findsOneWidget); // party 2
    });

    testWidgets('order form: add a second party to the same trip, then remove it', (tester) async {
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      expect(find.text('Party & drop'), findsOneWidget);
      final add = find.text('Add another party (same trip)');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.text('Party 1', skipOffstage: false), findsOneWidget);
      expect(find.text('Party 2', skipOffstage: false), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Bundles', skipOffstage: false), findsNWidgets(2));
      final remove = find.byTooltip('Remove this party').last;
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Party & drop', skipOffstage: false), findsOneWidget);
    });
  });

  group('Delivery challan no.', () {
    Map<String, dynamic> withDrops() => {
          ..._order(),
          'drops': [
            {'id': 'dr1', 'seq': 1, 'customer': {'id': 'c1', 'name': 'Lakshmi Textiles'}, 'weightKg': 600, 'billNo': 'B1', 'challanNo': 'DC-1'},
            {'id': 'dr2', 'seq': 2, 'customer': {'id': 'c2', 'name': 'Murugan Knits'}, 'weightKg': 400, 'billNo': 'B2'},
          ],
        };

    testWidgets('marking delivered asks each party’s challan no.', (tester) async {
      Map<String, String>? result;
      await tester.pumpWidget(_wrap(Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await askChallans(context, Order(withDrops())),
            child: const Text('go'),
          ),
        ),
      )));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Mark #12 delivered'), findsOneWidget);
      expect(find.text('DC-1'), findsOneWidget); // saved one is filled in
      await tester.enterText(find.widgetWithText(TextField, 'Challan no. · Murugan Knits'), 'DC-2');
      await tester.tap(find.text('Mark delivered'));
      await tester.pumpAndSettle();
      expect(result, {'dr1': 'DC-1', 'dr2': 'DC-2'});
    });

    testWidgets('cancel leaves the status alone', (tester) async {
      Map<String, String>? result = {};
      await tester.pumpWidget(_wrap(Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await askChallans(context, Order(withDrops())),
            child: const Text('go'),
          ),
        ),
      )));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    });

    testWidgets('challan no. shows on the order card and the form has the field', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(withDrops())))));
      expect(find.text('Bill no. B1, B2 · Challan no. DC-1'), findsOneWidget);
      await tester.pumpWidget(_wrap(const OrderFormScreen()));
      await tester.pump();
      expect(find.widgetWithText(TextFormField, 'Challan no. (optional)', skipOffstage: false), findsOneWidget);
    });
  });

  group('Order list widgets', () {
    testWidgets('order card shows route, profit and status', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(_order())))));
      expect(find.text('#12'), findsOneWidget);
      expect(find.textContaining('Sri Spinning Mills'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);
      expect(find.textContaining('Profit ₹3,000', findRichText: true), findsOneWidget);
    });

    testWidgets('loss order is labelled as loss', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(body: OrderCard(order: Order(_order(profit: -500))))));
      expect(find.textContaining('Loss ₹500', findRichText: true), findsOneWidget);
    });

    testWidgets('P&L card', (tester) async {
      await tester.pumpWidget(_wrap(Scaffold(
        body: PnlCard(
          title: 'This month',
          totals: OrderTotals.fromJson(
              {'orders': 3, 'profit': 8501.25, 'income': 13501.25, 'expenses': 5000, 'grossProfit': 9001.25, 'grossLoss': 500, 'weightKg': 2200.5}),
        ),
      )));
      expect(find.text('Net profit'), findsOneWidget);
      expect(find.text('₹8,501.25'), findsOneWidget);
      expect(find.text('₹500'), findsOneWidget);
    });
  });
}
