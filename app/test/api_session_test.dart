import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noolflow/api.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Sign-in / sign-out behaviour of the API client, against a fake server.
/// Covers the bug where signing out showed "You were signed out. Please sign in
/// again." because a request that was still in flight came back rejected.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = ApiClient.instance;

  late List<String> expired; // messages passed to onSessionExpired
  late List<String> calls; // "METHOD /path" seen by the fake server
  late Map<String, FutureOr<http.Response> Function(http.Request)> routes;
  var loginNo = 0;

  http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  http.Response tokens() {
    loginNo++;
    return json(200, {
      'user': {'id': 'u$loginNo', 'phone': '+919876543210', 'name': 'User $loginNo', 'created_at': 1},
      'accessToken': 'access-$loginNo',
      'refreshToken': 'refresh-$loginNo',
    });
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'Noolflow', packageName: 'com.noolflow.app', version: '1.0.9', buildNumber: '10', buildSignature: '');
    expired = [];
    calls = [];
    routes = {
      'POST /api/auth/login': (_) => tokens(),
      'POST /api/auth/logout': (_) => json(200, {'ok': true}),
      'POST /api/auth/refresh': (_) => json(401, {'message': 'Session expired. Please sign in again.'}),
    };
    api.httpClient = MockClient((req) async {
      final key = '${req.method} ${req.url.path}';
      calls.add(key);
      final handler = routes[key];
      if (handler == null) return json(404, {'message': 'no route $key'});
      return handler(req);
    });
    api.onSessionExpired = expired.add;
    api.onAuthChanged = null;
    await api.logout(); // start every test signed out
    calls.clear();
    expired.clear();
  });

  test('a request still in flight when you sign out is not reported as "session expired"', () async {
    await api.login('9876543210', 'pw');
    final held = Completer<http.Response>();
    routes['GET /api/auth/sessions'] = (_) => held.future;

    final inFlight = api.sessions(); // e.g. Settings loading the device list
    await pumpEventQueue();
    await api.logout(); // user taps "Sign out"
    held.complete(json(401, {'message': 'Session signed out'})); // the old request now fails

    await expectLater(inFlight, throwsA(isA<ApiException>().having((e) => e.status, 'status', 401)));
    expect(expired, isEmpty, reason: 'the login screen must not show "You were signed out"');
    expect(calls, isNot(contains('POST /api/auth/refresh')), reason: 'no refresh attempt for a session we ended ourselves');
    expect(api.isSignedIn, isFalse);
  });

  test('a late reply from the old session cannot disturb a new sign-in', () async {
    await api.login('9876543210', 'pw');
    final held = Completer<http.Response>();
    routes['GET /api/auth/sessions'] = (_) => held.future;
    final inFlight = api.sessions();
    await pumpEventQueue();

    await api.logout();
    await api.login('9842798736', 'pw'); // someone else signs in on the same phone
    held.complete(json(401, {'message': 'Session signed out'}));

    await expectLater(inFlight, throwsA(isA<ApiException>()));
    expect(expired, isEmpty);
    expect(calls, isNot(contains('POST /api/auth/refresh')));
    expect(api.isSignedIn, isTrue, reason: 'the new session stays signed in');
  });

  test('a refresh that finishes after sign-out does not sign you back in', () async {
    await api.login('9876543210', 'pw');
    final refresh = Completer<http.Response>();
    routes['GET /api/auth/me'] = (_) => json(401, {'message': 'Invalid or expired token'});
    routes['POST /api/auth/refresh'] = (_) => refresh.future;

    final me = api.me(); // access token expired -> refresh starts
    await pumpEventQueue();
    expect(calls, contains('POST /api/auth/refresh'));
    await api.logout();
    refresh.complete(json(200, {'accessToken': 'new-access', 'refreshToken': 'new-refresh'}));

    await expectLater(me, throwsA(isA<ApiException>()));
    expect(api.isSignedIn, isFalse);
    expect(await const FlutterSecureStorage().read(key: 'refresh_token'), isNull);
    expect(expired, isEmpty);
  });

  test('a session ended elsewhere is still reported (once)', () async {
    await api.login('9876543210', 'pw');
    routes['GET /api/auth/me'] = (_) => json(401, {'message': 'Session signed out'});

    await expectLater(api.me(), throwsA(isA<ApiException>()));
    expect(expired, ['You were signed out. Please sign in again.']);
    expect(api.isSignedIn, isFalse);
  });

  test('an expired access token is refreshed and the request retried', () async {
    await api.login('9876543210', 'pw');
    var first = true;
    routes['GET /api/auth/me'] = (req) {
      if (first) {
        first = false;
        return json(401, {'message': 'Invalid or expired token'});
      }
      expect(req.headers['Authorization'], 'Bearer fresh-access');
      return json(200, {
        'user': {'id': 'u', 'phone': '+919876543210', 'name': 'Asha', 'created_at': 1}
      });
    };
    routes['POST /api/auth/refresh'] = (_) => json(200, {'accessToken': 'fresh-access', 'refreshToken': 'fresh-refresh'});

    final user = await api.me();
    expect(user.name, 'Asha');
    expect(expired, isEmpty);
    expect(api.isSignedIn, isTrue);
  });

  test('sign out works with no internet and clears saved tokens', () async {
    await api.login('9876543210', 'pw');
    expect(await const FlutterSecureStorage().read(key: 'refresh_token'), isNotNull);
    routes['POST /api/auth/logout'] = (_) => throw http.ClientException('offline');

    await api.logout();
    expect(api.isSignedIn, isFalse);
    expect(await const FlutterSecureStorage().read(key: 'access_token'), isNull);
    expect(await const FlutterSecureStorage().read(key: 'refresh_token'), isNull);
    expect(expired, isEmpty);
  });

  test('sign out tells the server with the old token, after clearing it locally', () async {
    await api.login('9876543210', 'pw');
    String? sentAuth;
    bool? signedInDuringCall;
    routes['POST /api/auth/logout'] = (req) {
      sentAuth = req.headers['Authorization'];
      signedInDuringCall = api.isSignedIn;
      return json(200, {'ok': true});
    };
    await api.logout();
    expect(sentAuth, startsWith('Bearer access-'));
    expect(signedInDuringCall, isFalse);
  });
}
