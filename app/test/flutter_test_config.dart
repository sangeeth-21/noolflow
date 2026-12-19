import 'dart:async';

import 'package:intl/date_symbol_data_local.dart';

/// Runs before every test file: load English + Tamil date formats, as the app
/// does at startup (Lang.load).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await initializeDateFormatting('en');
  await initializeDateFormatting('ta');
  await testMain();
}
