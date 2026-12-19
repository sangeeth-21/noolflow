import 'package:flutter/material.dart';

import 'accounts.dart';
import 'ledger.dart';
import 'orders.dart';
import 'screens/login_screen.dart';

final navigatorKey = GlobalKey<NavigatorState>();

/// Clear the whole navigation stack and show the login screen.
void goToLogin([String? message]) {
  LedgerStore.instance.reset();
  OrdersStore.instance.reset();
  AccountsStore.instance.reset();
  navigatorKey.currentState?.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => LoginScreen(message: message)),
    (_) => false,
  );
}
