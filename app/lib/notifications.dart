import 'dart:async';
import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'api.dart';

class AppNotification {
  final String id;
  final String type; // info | update | alert
  final String title;
  final String body;
  final Map<String, dynamic>? data;
  final bool personal;
  final DateTime createdAt;
  bool read;

  AppNotification({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    required this.data,
    required this.personal,
    required this.createdAt,
    this.read = false,
  });

  factory AppNotification.fromApi(Map<String, dynamic> j) => AppNotification(
        id: j['id'] as String,
        type: (j['type'] as String?) ?? 'info',
        title: j['title'] as String,
        body: j['body'] as String,
        data: (j['data'] as Map?)?.cast<String, dynamic>(),
        personal: j['personal'] as bool? ?? false,
        createdAt: DateTime.fromMillisecondsSinceEpoch(((j['createdAt'] as num).toInt()) * 1000),
      );

  factory AppNotification.fromStore(Map<String, dynamic> j) =>
      AppNotification.fromApi(j)..read = j['read'] as bool? ?? false;

  Map<String, dynamic> toStore() => {
        'id': id,
        'type': type,
        'title': title,
        'body': body,
        'data': data,
        'personal': personal,
        'createdAt': createdAt.millisecondsSinceEpoch ~/ 1000,
        'read': read,
      };
}

// Keys shared by the app and the background task (both read/write SharedPreferences).
const _inboxKey = 'notif.inbox';
const _sinceKey = 'notif.since'; // foreground cursor (broadcast + personal)
const _bgSinceKey = 'notif.bgSince'; // background cursor (broadcast only)
const _askedKey = 'notif.permissionAsked';
const _maxInbox = 100;
const _bgTask = 'noolflow.notifications.poll';
const _channel = AndroidNotificationChannel(
  'noolflow_general',
  'Noolflow notifications',
  description: 'Announcements, account alerts and app updates',
  importance: Importance.high, // heads-up pop-up
);

/// Fetches new notifications from the Cloudflare backend, shows them as pop-ups,
/// and keeps a local inbox. Runs in the app and in a background task.
class NotificationCenter extends ChangeNotifier {
  NotificationCenter._();
  static final NotificationCenter instance = NotificationCenter._();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static const _native = MethodChannel('com.noolflow.app/updater');

  List<AppNotification> items = [];
  int get unread => items.where((n) => !n.read).length;

  /// Called when the user taps a notification (system pop-up or inbox).
  void Function(AppNotification n)? onOpen;

  Timer? _timer;
  bool _polling = false;

  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // ---------------- Setup ----------------

  Future<void> init() async {
    if (!supported) return;
    await _initPlugin(onTap: _onSystemTap);
    await _loadInbox();

    // Opened by tapping a notification while the app was closed?
    final launch = await _plugin.getNotificationAppLaunchDetails();
    final response = launch?.notificationResponse;
    if (launch?.didNotificationLaunchApp == true && response != null) {
      // Let the first screen build before navigating.
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSystemTap(response));
    }

    // Background checks (~every 15 min, Android's minimum) while the app is closed.
    // Used only until Firebase push is active (see setPushActive).
    try {
      await Workmanager().initialize(notificationsBackgroundDispatcher);
      await Workmanager().registerPeriodicTask(
        _bgTask,
        _bgTask,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      );
    } catch (e) {
      debugPrint('Background notifications unavailable: $e');
    }
  }

  static Future<void> _initPlugin({void Function(NotificationResponse)? onTap}) async {
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_noolflow')),
      onDidReceiveNotificationResponse: onTap,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_channel);
  }

  /// Poll every minute while the app is in the foreground.
  void startForegroundPolling() {
    if (!supported) return;
    _timer?.cancel();
    poll();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => poll());
  }

  void stopForegroundPolling() {
    _timer?.cancel();
    _timer = null;
  }

  // ---------------- Permission ----------------

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<bool> permissionGranted() async => supported && (await _android?.areNotificationsEnabled() ?? false);

  /// Shows Android's permission dialog. Returns whether notifications are now allowed.
  Future<bool> requestPermission() async {
    if (!supported) return false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_askedKey, true);
    final granted = await _android?.requestNotificationsPermission() ?? false;
    notifyListeners();
    return granted;
  }

  Future<void> markPermissionAsked() async => (await SharedPreferences.getInstance()).setBool(_askedKey, true);

  Future<bool> hasAskedPermission() async => (await SharedPreferences.getInstance()).getBool(_askedKey) ?? false;

  /// For when the user blocked notifications: open this app's notification settings.
  Future<void> openSystemSettings() => _native.invokeMethod('openNotificationSettings');

  // ---------------- Polling ----------------

  /// Fetch new notifications (broadcasts + this user's personal ones) and pop them up.
  Future<void> poll() async {
    if (!supported || _polling) return;
    _polling = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // pick up anything the background task stored
      final since = prefs.getInt(_sinceKey);
      final fresh = await ApiClient.instance.notificationsSince(since ?? 0);
      // With Firebase active, pushes already popped these up: just fill the inbox.
      await _ingest(prefs, fresh, firstRun: since == null, cursorKey: _sinceKey, popUp: !pushActive);
      await _loadInbox();
    } catch (_) {
      // offline or server unreachable: try again next time
    } finally {
      _polling = false;
    }
  }

  /// Merge server results into the stored inbox and show pop-ups for new ones.
  /// Shared by the app and the background isolate.
  static Future<void> _ingest(
    SharedPreferences prefs,
    List<Map<String, dynamic>> fresh, {
    required bool firstRun,
    String? cursorKey,
    bool popUp = true,
  }) async {
    final inbox = _readInbox(prefs);
    final known = inbox.map((n) => n.id).toSet();
    final incoming = fresh.map(AppNotification.fromApi).where((n) => !known.contains(n.id)).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    // First run after install: fill the inbox quietly instead of popping up old messages.
    for (final n in incoming) {
      n.read = firstRun;
      if (!firstRun && popUp) await _show(n);
    }

    final merged = [...incoming.reversed, ...inbox]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await prefs.setString(_inboxKey, jsonEncode(merged.take(_maxInbox).map((n) => n.toStore()).toList()));

    // Advance this cursor to just before the newest item in *this* response
    // (ids de-duplicate the overlap). Each caller keeps its own cursor, so the
    // broadcast-only background task can never skip a personal notification.
    if (cursorKey == null) return;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final newestFresh = fresh.isEmpty ? null : fresh.map((j) => (j['createdAt'] as num).toInt()).reduce((a, b) => a > b ? a : b);
    final previous = prefs.getInt(cursorKey);
    await prefs.setInt(cursorKey, newestFresh != null ? newestFresh - 1 : (previous ?? now - 60));
  }

  // ---------------- Firebase push ----------------

  /// True once Firebase Cloud Messaging is set up on this device.
  bool pushActive = false;

  /// Store a pushed message in the inbox. [popUp] is false when Android already
  /// displayed it (app closed/background) so it never shows twice.
  static Future<AppNotification?> recordPush(Map<String, dynamic> data, {required bool popUp}) async {
    final id = data['id'];
    final title = data['title'];
    if (id is! String || title is! String) return null;
    Map<String, dynamic>? extra;
    try {
      final raw = data['data'];
      if (raw is String && raw.isNotEmpty) extra = (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await _ingest(prefs, [
      {
        'id': id,
        'type': data['type'] ?? 'info',
        'title': title,
        'body': data['body'] ?? '',
        'data': extra,
        'personal': false,
        'createdAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      },
    ], firstRun: false, popUp: popUp);
    return _readInbox(prefs).where((n) => n.id == id).firstOrNull;
  }

  /// A push arrived while the app is open: Android doesn't show it, so we do.
  Future<void> receivePush(Map<String, dynamic> data) async {
    await recordPush(data, popUp: true);
    await _loadInbox();
  }

  /// The user tapped a push in the notification tray.
  Future<void> openFromPush(Map<String, dynamic> data) async {
    final n = await recordPush(data, popUp: false);
    await _loadInbox();
    final item = items.where((x) => x.id == n?.id).firstOrNull;
    if (item == null) return;
    await markRead(item);
    onOpen?.call(item);
  }

  /// Firebase delivers while the app is closed, so the 15-minute background
  /// check isn't needed any more.
  Future<void> setPushActive() async {
    pushActive = true;
    try {
      await Workmanager().cancelByUniqueName(_bgTask);
    } catch (_) {}
  }

  @visibleForTesting
  static Future<void> ingestForTest(SharedPreferences prefs, List<Map<String, dynamic>> fresh,
          {required bool firstRun, String cursorKey = _sinceKey}) =>
      _ingest(prefs, fresh, firstRun: firstRun, cursorKey: cursorKey);

  @visibleForTesting
  static List<AppNotification> inboxForTest(SharedPreferences prefs) => _readInbox(prefs);

  static Future<void> _show(AppNotification n) async {
    await _plugin.show(
      id: n.id.hashCode & 0x7fffffff,
      title: n.title,
      body: n.body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channel.id,
          _channel.name,
          channelDescription: _channel.description,
          importance: Importance.high,
          priority: Priority.high,
          color: const Color(0xFFFE4302),
          styleInformation: BigTextStyleInformation(n.body),
          category: n.type == 'update' ? AndroidNotificationCategory.recommendation : AndroidNotificationCategory.message,
        ),
      ),
      payload: jsonEncode({'id': n.id}),
    );
  }

  // ---------------- Inbox ----------------

  static List<AppNotification> _readInbox(SharedPreferences prefs) {
    final raw = prefs.getString(_inboxKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => AppNotification.fromStore((e as Map).cast<String, dynamic>())).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _loadInbox() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    items = _readInbox(prefs);
    notifyListeners();
  }

  Future<void> _saveInbox() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_inboxKey, jsonEncode(items.map((n) => n.toStore()).toList()));
    notifyListeners();
  }

  Future<void> markRead(AppNotification n) async {
    if (n.read) return;
    n.read = true;
    await _saveInbox();
  }

  Future<void> markAllRead() async {
    if (unread == 0) return;
    for (final n in items) {
      n.read = true;
    }
    await _saveInbox();
  }

  Future<void> clear() async {
    items = [];
    await _saveInbox();
    await _plugin.cancelAll();
  }

  Future<void> _onSystemTap(NotificationResponse r) async {
    await _loadInbox();
    String? id;
    try {
      id = (jsonDecode(r.payload ?? '{}') as Map)['id'] as String?;
    } catch (_) {}
    final n = items.where((x) => x.id == id).firstOrNull;
    if (n == null) return;
    await markRead(n);
    onOpen?.call(n);
  }
}

/// Background entry point (WorkManager). Runs in a separate isolate with no UI,
/// so it calls the API directly and only fetches broadcast notifications.
@pragma('vm:entry-point')
void notificationsBackgroundDispatcher() {
  Workmanager().executeTask((task, _) async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      DartPluginRegistrant.ensureInitialized();
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final fg = prefs.getInt(_sinceKey);
      if (fg == null) return true; // app hasn't run yet; it initialises the inbox itself
      final bg = prefs.getInt(_bgSinceKey) ?? fg;
      final since = bg > fg ? bg : fg;
      final res = await http
          .get(Uri.parse('$apiBaseUrl/api/notifications?since=$since'))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return true;
      final list = ((jsonDecode(res.body) as Map)['notifications'] as List).cast<Map<String, dynamic>>();
      if (list.isEmpty) return true;
      await NotificationCenter._initPlugin();
      await NotificationCenter._ingest(prefs, list, firstRun: false, cursorKey: _bgSinceKey);
    } catch (_) {
      // never fail the task: WorkManager would back off
    }
    return true;
  });
}
