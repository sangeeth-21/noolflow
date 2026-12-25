// Renders the real screens with fake server data and saves them as PNGs, so the
// UI can be reviewed without a phone. Skipped in normal test runs.
//
//   NOOLFLOW_SHOTS=/some/folder flutter test test/screenshots_test.dart --update-goldens
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noolflow/accounts.dart';
import 'package:noolflow/api.dart';
import 'package:noolflow/i18n.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/navigation.dart';
import 'package:noolflow/orders.dart';
import 'package:noolflow/screens/entry_form_screen.dart';
import 'package:noolflow/screens/fuel_screen.dart';
import 'package:noolflow/screens/home_shell.dart';
import 'package:noolflow/screens/login_screen.dart';
import 'package:noolflow/screens/order_detail_screen.dart';
import 'package:noolflow/screens/order_form_screen.dart';
import 'package:noolflow/screens/party_ledger_screen.dart';
import 'package:noolflow/screens/settings_screen.dart';
import 'package:noolflow/screens/payment_form_screen.dart';
import 'package:noolflow/theme.dart';
import 'package:noolflow/update_ui.dart';
import 'package:noolflow/updater.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

final outDir = Platform.environment['NOOLFLOW_SHOTS'];
const flutterRoot = '/opt/homebrew/share/flutter';

// ---------------------------------------------------------------- fake data

Map<String, dynamic> order(int no, {String mode = 'two_way', String status = 'delivered', double profit = 4700}) => {
      'id': 'o$no',
      'orderNo': no,
      'orderDate': '2026-11-${20 + no}',
      'mode': mode,
      'status': status,
      'supplier': {'id': 's1', 'name': 'Sri Ganesh Spinning Mills'},
      'customer': {'id': 'c1', 'name': 'Lakshmi Textiles'},
      'vehicle': {'id': 'v1', 'number': 'TN 39 AB 1234'},
      'driver': {'id': 'd1', 'name': 'Murugan K'},
      'warehouse': mode == 'two_way' ? {'id': 'w1', 'name': 'Tiruppur Godown'} : null,
      'yarnWeightKg': 500,
      'bundles': 10,
      'kgPerBundle': 50,
      'dropArea': 'Kumaran Road, Gate 2',
      'loadingCharge': 300,
      'yarnPricePerKg': 200,
      'yarnProfitPerKg': mode == 'two_way' ? 2 : 0,
      'transportCharge': 5000,
      'driverSalary': 1500,
      'otherExpenses': 0,
      'yarnCost': 100000,
      'yarnProfit': mode == 'two_way' ? 1000 : 0,
      'transportProfit': 3200,
      'profit': profit,
      'customerBill': mode == 'two_way' ? 106000 : 5000,
      'taxPercent': mode == 'two_way' ? 5 : 0,
      'taxAmount': mode == 'two_way' ? 5300 : 0,
      'billWithTax': mode == 'two_way' ? 111300 : 5000,
      'commissionPerKg': mode == 'two_way' ? 1 : 0,
      'commissionType': 'earned',
      'commission': mode == 'two_way' ? 500 : 0,
      'notes': '40s combed cotton',
      'billNo': 'INV-10$no',
      'transportPerBundle': 500,
      'loadingPerBundle': 30,
      'commissionPerBundle': mode == 'two_way' ? 50 : null,
      'dieselCharge': 0,
      'yarnPayment': mode == 'one_way' ? {'amount': 100000, 'status': no == 2 ? 'paid' : 'pending', 'paidAt': 1795800000} : null,
    };

Map<String, dynamic> dropJson(int seq, String cid, String name, int bundles, String area, String bill, String status) => {
      'id': 'dr$seq', 'seq': seq, 'customer': {'id': cid, 'name': name},
      'bundles': bundles, 'kgPerBundle': 50, 'weightKg': bundles * 50, 'dropArea': area, 'warehouse': null, 'billNo': bill,
      'transportPerBundle': 500, 'transportCharge': bundles * 500, 'yarnCost': bundles * 50 * 200, 'yarnProfit': 0,
      'bill': bundles * 500, 'taxAmount': 0, 'billWithTax': bundles * 500,
      'yarnPayment': yarnPay(bundles * 50 * 224.0, bundles * 50 * 200.0, bundles * 50 * 24.0, status, 'dr$seq'),
    };

/// Yarn payment of one drop: paid in full (one bank payment), part paid (two payments) or pending.
Map<String, dynamic> yarnPay(double due, double value, double tax, String status, String dropId) {
  final payments = switch (status) {
    'paid' => [
        {'id': 'yp1', 'dropId': dropId, 'amount': due, 'date': '2026-12-06', 'method': 'bank', 'note': 'NEFT ref 55120', 'createdAt': 1795800000},
      ],
    'partial' => [
        {'id': 'yp2', 'dropId': dropId, 'amount': 30000, 'date': '2026-12-07', 'method': 'upi', 'note': 'UPI ref 88213', 'createdAt': 1795800000},
        {'id': 'yp3', 'dropId': dropId, 'amount': 20000, 'date': '2026-12-12', 'method': 'cash', 'note': null, 'createdAt': 1795900000},
      ],
    _ => <Map<String, dynamic>>[],
  };
  final paid = payments.fold<double>(0, (s, p) => s + (p['amount'] as num));
  return {
    'amount': due, 'yarnValue': value, 'tax': tax, 'paid': paid, 'balance': due - paid, 'status': status,
    'paidAt': status == 'paid' ? 1795800000 : null, 'payments': payments,
  };
}

/// One trip, two parties (one-way, 12% GST on the yarn the parties pay the mill).
Map<String, dynamic> multiOrder() => {
      ...order(4, mode: 'one_way', status: 'in_transit', profit: 4600),
      'orderDate': '2026-12-05',
      'yarnWeightKg': 800, 'bundles': 16, 'transportCharge': 8000, 'loadingCharge': 480, 'driverSalary': 0,
      'yarnCost': 160000, 'customerBill': 8000, 'billWithTax': 8000, 'taxPercent': 12, 'transportProfit': 4600,
      'billNo': 'INV-201',
      'yarnPayment': {'amount': 179200, 'tax': 19200, 'paid': 162000, 'balance': 17200, 'status': 'partial', 'paidAt': null},
      'drops': [
        {...dropJson(1, 'c1', 'Lakshmi Textiles', 10, 'Kumaran Road, Gate 2', 'INV-201', 'paid'), 'challanNo': 'DC-5501'},
        dropJson(2, 'c2', 'Sri Murugan Knits', 6, 'Avinashi Road', 'INV-202', 'partial'),
      ],
    };

final fuel = [
  {'id': 'f1', 'fillDate': '2026-12-05', 'vehicle': {'id': 'v1', 'number': 'TN 39 AB 1234'},
    'bunk': {'id': 'b1', 'name': 'Sri Murugan Fuels'}, 'litres': 120, 'amount': 11280, 'rate': 94, 'billNo': 'F-5521', 'notes': null},
  {'id': 'f2', 'fillDate': '2026-12-01', 'vehicle': {'id': 'v1', 'number': 'TN 39 AB 1234'},
    'bunk': {'id': 'b1', 'name': 'Sri Murugan Fuels'}, 'litres': 150, 'amount': 14100, 'rate': 94, 'billNo': 'F-5490', 'notes': 'Weekly fill'},
];

final totals = {
  'orders': 3, 'cancelled': 0, 'lossOrders': 1, 'weightKg': 1500, 'income': 16500, 'expenses': 6400,
  'transportCharge': 15000, 'driverSalary': 4500, 'loadingCharge': 900, 'otherExpenses': 1000, 'yarnProfit': 1000,
  'transportProfit': 8600, 'profit': 10100, 'grossProfit': 10600, 'grossLoss': 500, 'customerBilled': 116000,
  'commissionEarned': 500, 'commissionPaid': 0, 'taxCollected': 5300,
  'fuel': 25380, 'fuelLitres': 270, 'fuelFills': 2, 'daySalary': 4000, 'salaryDays': 5,
};

final lists = {
  'customers': [
    {'id': 'c1', 'name': 'Lakshmi Textiles', 'phone': '+919840012301', 'address': '45, Kumaran Road, Tiruppur'},
    {'id': 'c2', 'name': 'Sri Murugan Knits', 'phone': '+919840012302', 'address': 'Avinashi Road, Coimbatore'},
  ],
  'suppliers': [
    {'id': 's1', 'name': 'Sri Ganesh Spinning Mills', 'phone': '+919840012303', 'address': 'SIDCO Estate, Palladam'},
  ],
  'drivers': [
    {'id': 'd1', 'name': 'Murugan K', 'phone': '+919840012305', 'licenseNo': 'TN3920190012345', 'vehicleCount': 1, 'dailySalary': 800},
  ],
  'bunks': [
    {'id': 'b1', 'name': 'Sri Murugan Fuels', 'phone': '+919840012309', 'address': 'Avinashi Road, Tiruppur'},
  ],
  'vehicles': [
    {'id': 'v1', 'number': 'TN 39 AB 1234', 'type': 'Lorry', 'capacity': '10 tons',
      'driver': {'id': 'd1', 'name': 'Murugan K', 'phone': '+919840012305'}},
  ],
  'warehouses': [
    {'id': 'w1', 'name': 'Tiruppur Godown', 'phone': '+919840055555', 'address': 'SIDCO Industrial Estate, Tiruppur'},
    {'id': 'w2', 'name': 'Erode Depot', 'phone': null, 'address': null},
  ],
};

final statement = {
  'party': {'kind': 'customer', 'id': 'c1', 'name': 'Lakshmi Textiles', 'phone': '+919840012301'},
  'opening': 0, 'debit': 116300, 'credit': 50250, 'closing': 66050, 'balance': 66050,
  'entries': [
    {'id': 'p:2', 'type': 'payment', 'date': '2026-11-26', 'ref': 'adjustment', 'description': 'Credit adjustment',
      'debit': 0, 'credit': 250, 'balance': 66050,
      'payment': {'id': 'p2', 'method': 'other', 'note': 'Discount', 'amount': 250, 'side': 'credit', 'entryType': 'adjustment'}},
    {'id': 'p:1', 'type': 'payment', 'date': '2026-11-25', 'ref': 'bank', 'description': 'Payment received',
      'debit': 0, 'credit': 50000, 'balance': 66300,
      'payment': {'id': 'p1', 'method': 'bank', 'note': 'NEFT', 'amount': 50000, 'side': 'credit', 'entryType': 'payment'}},
    {'id': 'o:1', 'type': 'order', 'date': '2026-11-21', 'ref': '#1', 'description': 'x', 'debit': 111300, 'credit': 0,
      'balance': 116300, 'orderId': 'o1',
      'meta': {'other': 'Sri Ganesh Spinning Mills', 'weightKg': 500, 'vehicle': 'TN 39 AB 1234', 'mode': 'two_way',
        'dropArea': 'Kumaran Road, Gate 2', 'bundles': 10, 'kgPerBundle': 50, 'salary': 1500, 'loading': 300,
        'tax': 5300, 'warehouse': 'Tiruppur Godown'}},
    {'id': 'o:2', 'type': 'order', 'date': '2026-11-20', 'ref': '#2', 'description': 'x', 'debit': 5000, 'credit': 0,
      'balance': 5000, 'orderId': 'o2',
      'meta': {'other': 'Sri Ganesh Spinning Mills', 'weightKg': 500, 'vehicle': 'TN 39 AB 1234', 'mode': 'one_way',
        'dropArea': 'Erode', 'bundles': 10, 'kgPerBundle': 50, 'salary': 1500, 'loading': 0, 'tax': 0, 'warehouse': null}},
  ],
};

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> fakeServer(http.Request req) async {
  final p = req.url.path;
  final user = {'id': 'u1', 'phone': '+919876543210', 'name': 'Kulavizhaku Amman Transport', 'created_at': 1790000000};
  if (p == '/api/auth/login') return _json({'user': user, 'accessToken': 'a', 'refreshToken': 'r'});
  if (p == '/api/auth/me') return _json({'user': user});
  if (p == '/health') return _json({'status': 'ok'});
  if (p == '/api/auth/sessions') {
    return _json({'sessions': [
      {'id': 's1', 'deviceName': 'Realme RMX3870', 'platform': 'android', 'appVersion': '1.0.9', 'location': 'Coimbatore, IN',
        'createdAt': 1795000000, 'lastUsedAt': 1795700000, 'current': true},
    ]});
  }
  if (p == '/api/notifications') return _json({'notifications': [], 'serverTime': 1});
  if (p == '/api/ledger/summary') {
    return _json({
      'summary': {'customers': 2, 'suppliers': 1, 'drivers': 1, 'vehicles': 1, 'warehouses': 2, 'bunks': 1, 'unassignedVehicles': 0},
      'pnl': {'today': totals, 'month': totals, 'all': totals},
    });
  }
  if (p == '/api/ledger/balances') {
    return _json({
      'customer': {'c1': 66050, 'c2': 0}, 'supplier': {'s1': 50000}, 'driver': {'d1': -500}, 'bunk': {'b1': 25380},
      'totals': {'toReceive': 66050, 'toPaySuppliers': 50000, 'toPayDrivers': 0, 'toPayBunks': 25380},
    });
  }
  if (p == '/api/ledger/orders') {
    var items = [multiOrder(), order(3, mode: 'one_way', status: 'pending', profit: -500), order(2, mode: 'one_way', status: 'in_transit', profit: 3200), order(1)];
    final st = req.url.queryParameters['status'], yarn = req.url.queryParameters['yarn'];
    if (st != null) items = items.where((o) => o['status'] == st).toList();
    if (yarn != null) items = items.where((o) => (o['yarnPayment'] as Map?)?['status'] == yarn).toList();
    return _json({'items': items, 'totals': totals});
  }
  if (p.startsWith('/api/ledger/orders/')) return _json({'item': order(1)});
  if (p.startsWith('/api/ledger/statement/')) return _json(statement);
  if (p == '/api/ledger/fuel') return _json({'items': fuel, 'totals': {'fills': 2, 'amount': 25380, 'litres': 270}});
  for (final k in lists.keys) {
    if (p == '/api/ledger/$k') return _json({'items': lists[k]!});
  }
  return _json({'message': 'not found: $p'}, 404);
}

// ---------------------------------------------------------------- harness

Future<void> loadFonts() async {
  Future<ByteData> file(String path) async => ByteData.view(Uint8List.fromList(await File(path).readAsBytes()).buffer);
  final jakarta = FontLoader(Brand.font);
  for (final w in [400, 500, 600, 700, 800]) {
    jakarta.addFont(file('assets/fonts/PlusJakartaSans-w$w.ttf'));
  }
  await jakarta.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(file('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'));
  await icons.load();
  final tamil = File('/System/Library/Fonts/Supplemental/Tamil Sangam MN.ttc');
  if (tamil.existsSync()) {
    final t = FontLoader('TamilTest')..addFont(file(tamil.path));
    await t.load();
  }
}

ThemeData shotTheme() {
  final t = buildTheme();
  // Tamil glyphs come from a system font in these renders (the phone has its own).
  return t.copyWith(textTheme: t.textTheme.apply(fontFamilyFallback: const ['TamilTest']));
}

void main() {
  final skip = outDir == null;

  setUpAll(() async {
    if (skip) return;
    await loadFonts();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'Noolflow', packageName: 'com.noolflow.app', version: '1.0.9', buildNumber: '10', buildSignature: '');
    // Flutter tests run as "Android": register the notification plugin and
    // answer "notifications are allowed" so no permission dialog covers the screen.
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'areNotificationsEnabled' ? true : null,
    );
    ApiClient.instance.httpClient = MockClient(fakeServer);
    ApiClient.instance.onSessionExpired = null;
    ApiClient.instance.onAuthChanged = null;
    LedgerStore.instance.reset();
    OrdersStore.instance.reset();
    AccountsStore.instance.reset();
  });

  /// Pump [screen] at phone size, let fake network + images settle, save a PNG.
  Future<void> shot(WidgetTester tester, String name, Widget screen,
      {Future<void> Function()? then, String lang = 'en', Size size = const Size(1080, 2340)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await Lang.instance.set(lang);
    addTearDown(() => Lang.instance.set('en'));
    await tester.runAsync(() => ApiClient.instance.login('9876543210', 'x'));

    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      theme: shotTheme(),
      builder: (context, child) => UpdateGate(child: child!),
      home: screen,
    ));
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    await tester.runAsync(() async {
      final el = tester.element(find.byType(MaterialApp));
      await precacheImage(const AssetImage('assets/logo/logo.png'), el);
    });
    await settle();
    if (then != null) {
      await then();
      await settle();
    }
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('$outDir/$name.png'));
    // Unmount so pending timers/animations don't leak into the next test.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  const me = {'id': 'u1', 'phone': '+919876543210', 'name': 'Kulavizhaku Amman Transport', 'created_at': 1790000000};
  User user() => User.fromJson(me);
  LedgerEntry party() => LedgerEntry(LedgerKind.customer, lists['customers']![0]);

  group('screens', skip: skip ? 'set NOOLFLOW_SHOTS to render screenshots' : null, () {
    testWidgets('01 login', (t) => shot(t, '01_login', const LoginScreen()));
    testWidgets('02 dashboard', (t) => shot(t, '02_dashboard', HomeShell(initialUser: user())));
    testWidgets('03 dashboard bottom', (t) => shot(t, '03_dashboard_bottom', HomeShell(initialUser: user()), then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1400));
        }));
    testWidgets('04 ledger', (t) => shot(t, '04_ledger', HomeShell(initialUser: user(), initialTab: 1)));
    testWidgets('05 parties', (t) => shot(t, '05_parties', HomeShell(initialUser: user(), initialTab: 2)));
    testWidgets('06 parties warehouses', (t) => shot(t, '06_parties_warehouses', HomeShell(initialUser: user(), initialTab: 2), then: () async {
          await t.dragUntilVisible(find.text('Warehouses'), find.byType(ListView).first, const Offset(-200, 0));
          await t.tap(find.text('Warehouses'));
        }));
    testWidgets('07 settings', (t) => shot(t, '07_settings', SettingsScreen(user: user())));
    testWidgets('23 pending vehicles', (t) => shot(t, '23_pending_vehicles', HomeShell(initialUser: user(), initialTab: 3)));
    testWidgets('24 pending parties', (t) => shot(t, '24_pending_parties', HomeShell(initialUser: user(), initialTab: 3), then: () async {
          await t.tap(find.text('Parties'));
        }));
    testWidgets('25 pending mills', (t) => shot(t, '25_pending_mills', HomeShell(initialUser: user(), initialTab: 3), then: () async {
          await t.tap(find.text('Mills'));
        }));
    testWidgets('26 tamil pending', (t) => shot(t, '26_ta_pending', HomeShell(initialUser: user(), initialTab: 3), lang: 'ta'));
    testWidgets('08 order form top', (t) => shot(t, '08_order_form_top', const OrderFormScreen()));
    testWidgets('09 order form filled', (t) => shot(t, '09_order_form_edit_mid', OrderFormScreen(existing: Order(order(1))), then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -520));
        }));
    testWidgets('10 order form tax', (t) => shot(t, '10_order_form_edit_tax', OrderFormScreen(existing: Order(order(1))), then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1750));
        }));
    testWidgets('11 order form errors', (t) => shot(t, '11_order_form_errors', const OrderFormScreen(), then: () async {
          await t.tap(find.widgetWithText(FilledButton, 'Create order'));
        }));
    testWidgets('12 order detail', (t) => shot(t, '12_order_detail', OrderDetailScreen(order: Order(order(1)))));
    testWidgets('21 one-way order detail', (t) => shot(t, '21_order_detail_one_way', OrderDetailScreen(order: Order(order(3, mode: 'one_way', status: 'pending', profit: -500)))));
    testWidgets('22 tamil one-way order detail', (t) => shot(t, '22_ta_order_detail_one_way', OrderDetailScreen(order: Order(order(3, mode: 'one_way', status: 'pending', profit: -500))), lang: 'ta'));
    testWidgets('13 order detail bottom', (t) => shot(t, '13_order_detail_bottom', OrderDetailScreen(order: Order(order(1))), then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1100));
        }));
    testWidgets('14 party ledger', (t) => shot(t, '14_party_ledger', PartyLedgerScreen(entry: party())));
    testWidgets('15 payment form', (t) => shot(t, '15_payment_form',
        const PaymentFormScreen(kind: LedgerKind.customer, partyId: 'c1', partyName: 'Lakshmi Textiles', side: 'credit')));
    testWidgets('16 warehouse form', (t) => shot(t, '16_warehouse_form', const EntryFormScreen(kind: LedgerKind.warehouse)));
    testWidgets('17 update required', (t) async {
      final info = UpdateInfo.fromJson({
        'version': '1.0.9', 'build': 10, 'notes': 'Tax, commission, warehouses and a new Parties tab.', 'size': 57000000,
        'sha256': 'x', 'downloadUrl': 'https://example.invalid/x.apk',
      }, mandatory: true);
      UpdateController.instance.debugSet(info, UpdateStatus.downloading, newProgress: 0.42);
      await shot(t, '17_update_required', HomeShell(initialUser: user()));
      UpdateController.instance.debugSet(null, UpdateStatus.idle);
    });
    testWidgets('18 tamil dashboard', (t) => shot(t, '18_ta_dashboard', HomeShell(initialUser: user()), lang: 'ta'));
    testWidgets('19 tamil order form', (t) => shot(t, '19_ta_order_form', OrderFormScreen(existing: Order(order(1))), lang: 'ta', then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1750));
        }));
    testWidgets('27 multi-party order detail', (t) => shot(t, '27_order_detail_two_parties', OrderDetailScreen(order: Order(multiOrder()))));
    testWidgets('28 multi-party order yarn', (t) => shot(t, '28_order_detail_two_parties_yarn', OrderDetailScreen(order: Order(multiOrder())), then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -700));
        }));
    testWidgets('29 tamil multi-party order', (t) => shot(t, '29_ta_order_detail_two_parties', OrderDetailScreen(order: Order(multiOrder())), lang: 'ta', then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -700));
        }));
    testWidgets('30 order form two parties', (t) => shot(t, '30_order_form_two_parties', OrderFormScreen(existing: Order(multiOrder())), then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
        }));
    testWidgets('31 tamil order form two parties', (t) => shot(t, '31_ta_order_form_two_parties', OrderFormScreen(existing: Order(multiOrder())), lang: 'ta', then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1800));
        }));
    testWidgets('32 fuel list', (t) => shot(t, '32_fuel', const FuelScreen()));
    testWidgets('33 tamil fuel list', (t) => shot(t, '33_ta_fuel', const FuelScreen(), lang: 'ta'));
    testWidgets('34 fuel form', (t) => shot(t, '34_fuel_form', FuelFormScreen(existing: FuelEntry(fuel[0]))));
    testWidgets('35 tamil fuel form', (t) => shot(t, '35_ta_fuel_form', FuelFormScreen(existing: FuelEntry(fuel[0])), lang: 'ta'));
    testWidgets('36 driver form', (t) => shot(t, '36_driver_form', EntryFormScreen(kind: LedgerKind.driver, existing: LedgerEntry(LedgerKind.driver, lists['drivers']![0]))));
    testWidgets('37 tamil dashboard bottom', (t) => shot(t, '37_ta_dashboard_bottom', HomeShell(initialUser: user()), lang: 'ta', then: () async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -1400));
        }));
    testWidgets('38 bunk contacts', (t) => shot(t, '38_bunks', HomeShell(initialUser: user(), initialTab: 2), then: () async {
          await t.dragUntilVisible(find.text('Petrol bunks'), find.byType(ListView).first, const Offset(-200, 0));
          await t.tap(find.text('Petrol bunks'));
        }));
    testWidgets('39 challan sheet', (t) => shot(t, '39_challan_sheet', OrderDetailScreen(order: Order(multiOrder())), then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -700));
          await t.pumpAndSettle();
          await t.tap(find.text('Delivered').first);
        }));
    testWidgets('40 tamil challan sheet', (t) => shot(t, '40_ta_challan_sheet', OrderDetailScreen(order: Order(multiOrder())), lang: 'ta', then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -700));
          await t.pumpAndSettle();
          await t.tap(find.text('ஒப்படைக்கப்பட்டது').first);
        }));
    testWidgets('41 yarn payment sheet full', (t) => shot(t, '41_yarn_sheet_full', OrderDetailScreen(order: Order(multiOrder())), then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -500));
          await t.pumpAndSettle();
          await t.tap(find.text('Add payment'));
        }));
    testWidgets('42 yarn payment sheet partial', (t) => shot(t, '42_yarn_sheet_partial', OrderDetailScreen(order: Order(multiOrder())), then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -500));
          await t.pumpAndSettle();
          await t.tap(find.text('Add payment'));
          await t.pumpAndSettle();
          await t.tap(find.text('Partial payment'));
          await t.pumpAndSettle();
          await t.enterText(find.byType(TextFormField).first, '10000');
        }));
    testWidgets('43 tamil yarn payment sheet', (t) => shot(t, '43_ta_yarn_sheet', OrderDetailScreen(order: Order(multiOrder())), lang: 'ta', then: () async {
          await t.drag(find.byType(ListView).first, const Offset(0, -500));
          await t.pumpAndSettle();
          await t.tap(find.text('பணம் சேர்'));
          await t.pumpAndSettle();
          await t.tap(find.text('பகுதித் தொகை'));
        }));
    testWidgets('44 payment form full/partial', (t) => shot(t, '44_payment_form_split',
        const PaymentFormScreen(kind: LedgerKind.supplier, partyId: 's1', partyName: 'Sri Spinning Mills', due: 48500), then: () async {
          await t.tap(find.text('Full payment'));
        }));
    testWidgets('20 tamil parties', (t) => shot(t, '20_ta_parties', HomeShell(initialUser: user(), initialTab: 2), lang: 'ta'));
  });
}
