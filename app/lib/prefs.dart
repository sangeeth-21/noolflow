import 'package:shared_preferences/shared_preferences.dart';

/// Small, non-sensitive app settings (tokens live in secure storage, not here).
class Prefs {
  static const _autoCheck = 'updates.autoCheck';
  static const _autoDownload = 'updates.autoDownload';

  static Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  static Future<bool> autoCheckUpdates() async => (await _p).getBool(_autoCheck) ?? true;
  static Future<void> setAutoCheckUpdates(bool v) async => (await _p).setBool(_autoCheck, v);

  static Future<bool> autoDownloadUpdates() async => (await _p).getBool(_autoDownload) ?? true;
  static Future<void> setAutoDownloadUpdates(bool v) async => (await _p).setBool(_autoDownload, v);
}
