import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/screens/fuel_screen.dart';
import 'package:noolflow/theme.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

void main() {
  testWidgets('fuel form needs a vehicle, a petrol bunk and an amount', (tester) async {
    await tester.pumpWidget(_wrap(const FuelFormScreen()));
    final save = find.text('Save fuel');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Enter an amount more than 0', skipOffstage: false), findsOneWidget);
    expect(find.text('Choose vehicle', skipOffstage: false), findsOneWidget);
    expect(find.text('Choose petrol bunk', skipOffstage: false), findsOneWidget);
  });

  testWidgets('opened from a petrol bunk: bunk is chosen, rate per litre is shown', (tester) async {
    final bunk = LedgerEntry(LedgerKind.bunk, {'id': 'b1', 'name': 'Sri Murugan Fuels'});
    await tester.pumpWidget(_wrap(FuelFormScreen(bunk: bunk)));
    expect(find.text('Sri Murugan Fuels'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Litres (optional)'), '40');
    await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '3800');
    await tester.pump();
    expect(find.text('₹95 per litre'), findsOneWidget);
  });

  test('fuel entry reads the API shape', () {
    final f = FuelEntry({
      'id': 'f1',
      'fillDate': '2026-12-05',
      'vehicle': {'id': 'v1', 'number': 'TN 38 AB 1234'},
      'bunk': {'id': 'b1', 'name': 'Sri Murugan Fuels'},
      'litres': 40,
      'amount': 3800,
      'rate': 95,
      'billNo': '',
      'notes': null,
    });
    expect(f.vehicleNumber, 'TN 38 AB 1234');
    expect(f.bunkName, 'Sri Murugan Fuels');
    expect(f.litres, 40);
    expect(f.billNo, isNull);
    expect(litresText(42.5), '42.5 L');
    expect(litresText(40.0), '40 L');
  });
}
