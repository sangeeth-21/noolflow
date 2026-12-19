import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Installed app version + a friendly device name (shown in "Active sessions").
class AppInfo {
  final String version; // e.g. 1.0.1
  final int build; // e.g. 2 (Android versionCode)
  final String platform; // android | ios | web
  final String deviceName; // e.g. "realme RMX3870"

  const AppInfo({required this.version, required this.build, required this.platform, required this.deviceName});

  static Future<AppInfo>? _cached;
  static Future<AppInfo> load() => _cached ??= _load();

  static Future<AppInfo> _load() async {
    final pkg = await PackageInfo.fromPlatform();
    final build = int.tryParse(pkg.buildNumber) ?? 0;
    final device = DeviceInfoPlugin();
    String platform = 'unknown';
    String name = 'Unknown device';
    try {
      if (kIsWeb) {
        platform = 'web';
        name = (await device.webBrowserInfo).browserName.name;
        name = 'Web (${name[0].toUpperCase()}${name.substring(1)})';
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        platform = 'android';
        final a = await device.androidInfo;
        final brand = a.brand.isEmpty ? '' : '${a.brand[0].toUpperCase()}${a.brand.substring(1)} ';
        name = '$brand${a.model}'.trim();
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        platform = 'ios';
        final i = await device.iosInfo;
        name = i.name.isNotEmpty ? i.name : i.model;
      }
    } catch (_) {}
    return AppInfo(version: pkg.version, build: build, platform: platform, deviceName: name);
  }

  String get label => '$version ($build)';
}
