import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/ledger.dart';
import 'package:noolflow/screens/entry_form_screen.dart';
import 'package:noolflow/theme.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

void main() {
  group('LedgerEntry', () {
    final customer = LedgerEntry(LedgerKind.customer, {
      'id': 'c1',
      'name': 'Ravi Traders',
      'phone': '+919840011111',
      'address': '12 Anna Salai, Chennai',
      'notes': null,
    });
    final vehicle = LedgerEntry(LedgerKind.vehicle, {
      'id': 'v1',
      'number': 'TN 01 AB 1234',
      'type': 'Truck',
      'capacity': '10 tons',
      'driver': {'id': 'd1', 'name': 'Murugan', 'phone': '+919876500001'},
    });
    final noDriver = LedgerEntry(LedgerKind.vehicle, {'id': 'v2', 'number': 'KA 05 MN 4321', 'driver': null});

    test('titles, initials and subtitles', () {
      expect(customer.title, 'Ravi Traders');
      expect(customer.initials, 'RT');
      expect(customer.subtitle, '+91 98400 11111');
      expect(vehicle.title, 'TN 01 AB 1234');
      expect(vehicle.subtitle, 'Truck · 10 tons · Driver: Murugan');
      expect(noDriver.subtitle, 'No driver assigned');
    });

    test('vehicle phone is the driver phone (for tap-to-call)', () {
      expect(vehicle.phone, '+919876500001');
      expect(noDriver.phone, isNull);
    });

    test('search matches name, number, address and ignores spaces', () {
      expect(customer.matches('ravi'), isTrue);
      expect(customer.matches('98400'), isTrue);
      expect(customer.matches('chennai'), isTrue);
      expect(customer.matches('madurai'), isFalse);
      expect(vehicle.matches('tn01ab'), isTrue);
      expect(vehicle.matches('murugan'), isTrue);
    });

    test('phone helpers', () {
      expect(formatPhone('+919876543210'), '+91 98765 43210');
      expect(localDigits('+919876543210'), '9876543210');
    });

    test('summary counts by kind', () {
      final s = LedgerSummary.fromJson(
          {'customers': 3, 'suppliers': 2, 'drivers': 4, 'vehicles': 5, 'warehouses': 6, 'bunks': 7, 'unassignedVehicles': 1});
      expect(LedgerKind.values.map(s.count).toList(), [2, 3, 4, 5, 6, 7]); // mills first, then parties
    });

    test('petrol bunk: has an account, phone optional, icon instead of initials', () {
      final b = LedgerEntry(LedgerKind.bunk, {'id': 'b1', 'name': 'Sri Murugan Fuels', 'address': 'Avinashi Rd', 'phone': null});
      expect(LedgerKind.bunk.hasAccount, isTrue);
      expect(b.initials, '');
      expect(b.subtitle, 'Avinashi Rd');
    });

    test('driver: salary per day in the subtitle', () {
      final d = LedgerEntry(LedgerKind.driver, {'id': 'd1', 'name': 'Ravi', 'phone': '+919876543210', 'dailySalary': 800, 'vehicleCount': 1});
      expect(d.dailySalary, 800);
      expect(d.subtitle, '+91 98765 43210 · ₹800/day · 1 vehicle');
    });

    test('warehouse: no account, address as subtitle, icon instead of initials', () {
      final w = LedgerEntry(LedgerKind.warehouse, {'id': 'w1', 'name': 'Tiruppur Godown', 'address': 'SIDCO, Tiruppur', 'phone': null});
      expect(LedgerKind.warehouse.hasAccount, isFalse);
      expect(LedgerKind.customer.hasAccount && LedgerKind.supplier.hasAccount && LedgerKind.driver.hasAccount, isTrue);
      expect(w.title, 'Tiruppur Godown');
      expect(w.subtitle, 'SIDCO, Tiruppur');
      expect(w.initials, '');
      expect(w.phone, isNull);
      expect(LedgerEntry(LedgerKind.warehouse, {'id': 'w2', 'name': 'Depot'}).subtitle, 'No address added');
    });
  });

  group('Entry form', () {
    for (final kind in [LedgerKind.customer, LedgerKind.supplier, LedgerKind.driver]) {
      testWidgets('${kind.singular}: requires name and a valid mobile number', (tester) async {
        await tester.pumpWidget(_wrap(EntryFormScreen(kind: kind)));
        final save = find.widgetWithText(FilledButton, 'Add ${kind.singular.toLowerCase()}');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pump();
        expect(find.text('Enter a name'), findsOneWidget);
        expect(find.text('Enter a mobile number'), findsOneWidget);

        await tester.enterText(find.widgetWithText(TextFormField, 'Mobile number'), '12345');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pump();
        expect(find.text('Enter a valid 10-digit mobile number'), findsOneWidget);
        expect(find.widgetWithText(TextFormField, 'Address'), findsOneWidget);
      });
    }

    testWidgets('warehouse form: name required, phone optional', (tester) async {
      await tester.pumpWidget(_wrap(const EntryFormScreen(kind: LedgerKind.warehouse)));
      expect(find.text('Add warehouse'), findsWidgets);
      expect(find.widgetWithText(TextFormField, 'Warehouse name'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Contact number (optional)'), findsOneWidget);
      final save = find.widgetWithText(FilledButton, 'Add warehouse');
      await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(save);
      await tester.pump();
      expect(find.text('Enter a name'), findsOneWidget);
      expect(find.text('Enter a mobile number'), findsNothing); // phone isn't required
    });

    testWidgets('driver form has a licence field', (tester) async {
      await tester.pumpWidget(_wrap(const EntryFormScreen(kind: LedgerKind.driver)));
      expect(find.widgetWithText(TextFormField, 'Driving licence number (optional)'), findsOneWidget);
    });

    testWidgets('vehicle form: number required, type chips, driver picker', (tester) async {
      await tester.pumpWidget(_wrap(const EntryFormScreen(kind: LedgerKind.vehicle)));
      await tester.pump();
      expect(find.widgetWithText(TextFormField, 'Vehicle number'), findsOneWidget);
      expect(find.text('Assigned driver'), findsOneWidget);
      for (final t in vehicleTypes) {
        expect(find.widgetWithText(ChoiceChip, t), findsOneWidget);
      }

      await tester.tap(find.widgetWithText(ChoiceChip, 'Lorry'));
      await tester.pump();
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Lorry')).selected, isTrue);

      final save = find.widgetWithText(FilledButton, 'Add vehicle');
      await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(save);
      await tester.pump();
      expect(find.text('Enter the vehicle number'), findsOneWidget);
    });

    testWidgets('edit mode pre-fills and says "Save changes"', (tester) async {
      final e = LedgerEntry(LedgerKind.customer, {
        'id': 'c1',
        'name': 'Ravi Traders',
        'phone': '+919840011111',
        'address': 'Chennai',
      });
      await tester.pumpWidget(_wrap(EntryFormScreen(kind: LedgerKind.customer, existing: e)));
      expect(find.text('Edit party'), findsOneWidget);
      expect(find.text('Ravi Traders'), findsOneWidget);
      expect(find.text('9840011111'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Save changes'), findsOneWidget);
    });
  });
}
