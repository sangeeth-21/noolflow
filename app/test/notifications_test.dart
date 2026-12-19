import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noolflow/notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> n(String id, int createdAt, {String type = 'info', bool personal = false}) => {
      'id': id,
      'type': type,
      'title': 'Title $id',
      'body': 'Body $id',
      'data': null,
      'personal': personal,
      'createdAt': createdAt,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final shown = <String?>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    shown.clear();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async {
        if (call.method == 'show') shown.add((call.arguments as Map)['title'] as String?);
        return null;
      },
    );
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('first run fills the inbox quietly (no pop-ups, all read)', () async {
    final prefs = await SharedPreferences.getInstance();
    await NotificationCenter.ingestForTest(prefs, [n('a', 100), n('b', 200)], firstRun: true);

    final inbox = NotificationCenter.inboxForTest(prefs);
    expect(inbox.map((x) => x.id), ['b', 'a']); // newest first
    expect(inbox.every((x) => x.read), isTrue);
    expect(shown, isEmpty);
    expect(prefs.getInt('notif.since'), 199);
  });

  test('new notifications pop up once, duplicates are ignored', () async {
    final prefs = await SharedPreferences.getInstance();
    await NotificationCenter.ingestForTest(prefs, [n('a', 100)], firstRun: true);

    await NotificationCenter.ingestForTest(prefs, [n('a', 100), n('c', 300, type: 'update')], firstRun: false);
    expect(shown, ['Title c']);
    final inbox = NotificationCenter.inboxForTest(prefs);
    expect(inbox.map((x) => x.id), ['c', 'a']);
    expect(inbox.first.read, isFalse);
    expect(inbox.first.type, 'update');

    // Same batch again (overlapping poll): nothing new shown.
    await NotificationCenter.ingestForTest(prefs, [n('c', 300, type: 'update')], firstRun: false);
    expect(shown, ['Title c']);
  });

  test('background cursor never moves the foreground cursor', () async {
    final prefs = await SharedPreferences.getInstance();
    await NotificationCenter.ingestForTest(prefs, [n('a', 100)], firstRun: true);
    await NotificationCenter.ingestForTest(prefs, [n('bcast', 500)], firstRun: false, cursorKey: 'notif.bgSince');

    expect(prefs.getInt('notif.bgSince'), 499);
    expect(prefs.getInt('notif.since'), 99, reason: 'a personal notification at t=300 must still be fetched');
  });

  test('inbox is capped at 100 items', () async {
    final prefs = await SharedPreferences.getInstance();
    await NotificationCenter.ingestForTest(prefs, [for (var i = 0; i < 130; i++) n('x$i', 1000 + i)], firstRun: true);
    final inbox = NotificationCenter.inboxForTest(prefs);
    expect(inbox.length, 100);
    expect(inbox.first.id, 'x129');
  });
}
