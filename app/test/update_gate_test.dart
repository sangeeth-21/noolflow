import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/api.dart';
import 'package:noolflow/theme.dart';
import 'package:noolflow/update_ui.dart';
import 'package:noolflow/updater.dart';

/// A required update must block the whole app, whatever screen is showing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final updates = UpdateController.instance;
  UpdateInfo info({required bool mandatory}) => UpdateInfo.fromJson(
        {'version': '1.0.9', 'build': 10, 'notes': 'Important fixes', 'size': 57000000, 'sha256': 'x', 'downloadUrl': 'https://example.invalid/a.apk'},
        mandatory: mandatory,
      );

  Widget app() => MaterialApp(
        theme: buildTheme(),
        builder: (context, child) => UpdateGate(child: child!),
        home: const Scaffold(body: Center(child: Text('APP CONTENT'))),
      );

  tearDown(() => updates.debugSet(null, UpdateStatus.idle));

  testWidgets('no update: the app is usable', (tester) async {
    await tester.pumpWidget(app());
    expect(find.text('APP CONTENT'), findsOneWidget);
    expect(find.text('Update required'), findsNothing);
  });

  testWidgets('optional update does not block the app', (tester) async {
    await tester.pumpWidget(app());
    updates.debugSet(info(mandatory: false), UpdateStatus.ready);
    await tester.pump();
    expect(updates.mustUpdate, isFalse);
    expect(find.text('Update required'), findsNothing);
  });

  testWidgets('required update covers the app and offers install when ready', (tester) async {
    await tester.pumpWidget(app());
    updates.debugSet(info(mandatory: true), UpdateStatus.downloading, newProgress: 0.42);
    await tester.pump();
    expect(updates.mustUpdate, isTrue);
    expect(find.text('Update required'), findsOneWidget);
    expect(find.text('Downloading… 42%'), findsOneWidget);
    // The app underneath can't be tapped.
    expect(find.text('APP CONTENT').hitTestable(), findsNothing);

    updates.debugSet(info(mandatory: true), UpdateStatus.ready);
    await tester.pump();
    expect(find.text('Install update'), findsOneWidget);
  });

  testWidgets('navigation cannot dismiss it (it sits above the navigator)', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      theme: buildTheme(),
      builder: (context, child) => UpdateGate(child: child!),
      home: const Scaffold(body: Text('FIRST')),
    ));
    updates.debugSet(info(mandatory: true), UpdateStatus.available);
    await tester.pump();
    nav.currentState!.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('SECOND'))), (_) => false);
    await tester.pumpAndSettle();
    expect(find.text('Update required'), findsOneWidget);
    expect(find.text('SECOND').hitTestable(), findsNothing);
  });

  testWidgets('a failed download shows the reason and a retry button', (tester) async {
    await tester.pumpWidget(app());
    updates.debugSet(info(mandatory: true), UpdateStatus.error, err: 'Download failed. Check your internet connection and try again.');
    await tester.pump();
    expect(find.text('Download failed. Check your internet connection and try again.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  test('once installed (up to date) the gate lifts', () {
    updates.debugSet(info(mandatory: true), UpdateStatus.upToDate);
    expect(updates.mustUpdate, isFalse);
    expect(ApiClient.instance, isNotNull);
  });
}
