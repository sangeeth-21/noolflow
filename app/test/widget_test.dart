import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/api.dart';
import 'package:noolflow/screens/change_password_screen.dart';
import 'package:noolflow/screens/login_screen.dart';
import 'package:noolflow/theme.dart';
import 'package:noolflow/widgets.dart';

Widget _wrap(Widget child) => MaterialApp(theme: buildTheme(), home: child);

void main() {
  testWidgets('login uses mobile number and has no sign-up option', (tester) async {
    await tester.pumpWidget(_wrap(const LoginScreen()));

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Mobile number'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Password'), findsOneWidget);
    expect(find.textContaining('Create'), findsNothing);
    expect(find.textContaining('Sign up'), findsNothing);
    expect(find.textContaining('Email'), findsNothing);
  });

  testWidgets('login validates empty and invalid mobile numbers', (tester) async {
    await tester.pumpWidget(_wrap(const LoginScreen()));
    final submit = find.widgetWithText(FilledButton, 'Sign in');

    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pump();
    expect(find.text('Enter your mobile number'), findsOneWidget);
    expect(find.text('Enter your password'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Mobile number'), '12345');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pump();
    expect(find.text('Enter a valid 10-digit mobile number'), findsOneWidget);
  });

  testWidgets('mobile field accepts digits only, max 10', (tester) async {
    await tester.pumpWidget(_wrap(const LoginScreen()));
    final field = find.widgetWithText(TextFormField, 'Mobile number');
    await tester.enterText(field, '98a76-5432109999');
    final text = tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).controller.text;
    expect(text, '9876543210');
  });

  testWidgets('change password shows rule checklist and checks confirmation', (tester) async {
    await tester.pumpWidget(_wrap(const ChangePasswordScreen()));
    await tester.enterText(find.widgetWithText(TextFormField, 'Current password'), 'OldPass123');
    await tester.enterText(find.widgetWithText(TextFormField, 'New password'), 'NewPass123');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm new password'), 'Different1A');
    await tester.pump();
    expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(4));

    final submit = find.widgetWithText(FilledButton, 'Update password');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pump();
    expect(find.text('Passwords don’t match'), findsOneWidget);
  });

  test('phone formatting and initials', () {
    final u = User(id: '1', phone: '+919876543210', name: 'Asha Kumar Rao', createdAt: DateTime(2026));
    expect(u.formattedPhone, '+91 98765 43210');
    expect(u.initials, 'AR');
    expect(u.firstName, 'Asha');
  });

  test('timeAgo', () {
    expect(timeAgo(DateTime.now()), 'Just now');
    expect(timeAgo(DateTime.now().subtract(const Duration(minutes: 5))), '5 min ago');
    expect(timeAgo(DateTime.now().subtract(const Duration(hours: 3))), '3 h ago');
  });
}
