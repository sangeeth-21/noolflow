import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'api.dart';
import 'app_info.dart';
import 'notifications.dart';

/// Runs in its own isolate when a push arrives while the app is closed or in the
/// background. Android has already shown the notification; we only record it in
/// the inbox so it isn't shown again.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    await NotificationCenter.recordPush(message.data, popUp: false);
  } catch (_) {}
}

/// Firebase Cloud Messaging: delivers notifications instantly, even when the app
/// is closed. Inactive (falls back to polling) until google-services.json is added.
class PushService {
  PushService._();

  static const broadcastTopic = 'all';
  static bool _ready = false;

  static Future<void> init() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await Firebase.initializeApp();
    } catch (e) {
      debugPrint('Firebase not configured (add android/app/google-services.json): $e');
      return;
    }

    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
    final fm = FirebaseMessaging.instance;
    final center = NotificationCenter.instance;

    // App open: Android doesn't display pushes, so show our own pop-up.
    FirebaseMessaging.onMessage.listen((m) => center.receivePush(m.data));
    // Tapped in the tray while the app was in the background.
    FirebaseMessaging.onMessageOpenedApp.listen((m) => center.openFromPush(m.data));
    // Tapped while the app was fully closed (it launched the app).
    final initial = await fm.getInitialMessage();
    if (initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => center.openFromPush(initial.data));
    }

    // Classic FCM registration tokens: proven with the HTTP v1 `message.token`
    // target the backend uses. (The newer register()/onRegistered API returns
    // installation IDs instead; switch the backend too before migrating.)
    // ignore: deprecated_member_use
    fm.onTokenRefresh.listen((t) => _register(t));
    try {
      await fm.subscribeToTopic(broadcastTopic);
      _ready = true;
      await center.setPushActive();
      await registerToken();
    } catch (e) {
      debugPrint('Push registration failed, polling stays on: $e');
    }
  }

  /// Send this device's push token to the backend. Called on start and whenever
  /// the user signs in or out, so personal notifications follow the signed-in user.
  static Future<void> registerToken() async {
    if (!_ready) return;
    try {
      // ignore: deprecated_member_use
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null) await _register(token);
    } catch (e) {
      debugPrint('Could not get push token: $e');
    }
  }

  static Future<void> _register(String token) async {
    try {
      final info = await AppInfo.load();
      await ApiClient.instance.registerPushToken(token, platform: info.platform, appVersion: info.version);
    } catch (_) {
      // Offline: retried on next start / sign-in.
    }
  }
}
