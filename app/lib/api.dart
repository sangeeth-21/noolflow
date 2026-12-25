import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'app_info.dart';

/// Backend deployed on Cloudflare Workers.
const String apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'https://noolflow-api.tamizhanskgaming.workers.dev',
);

DateTime _fromEpoch(Object? s) => DateTime.fromMillisecondsSinceEpoch(((s as num?) ?? 0).toInt() * 1000);

class User {
  final String id;
  final String phone;
  final String name;
  final DateTime createdAt;

  User({required this.id, required this.phone, required this.name, required this.createdAt});

  factory User.fromJson(Map<String, dynamic> j) => User(
        id: j['id'] as String,
        phone: j['phone'] as String,
        name: j['name'] as String,
        createdAt: _fromEpoch(j['created_at']),
      );

  /// +919876543210 -> +91 98765 43210
  String get formattedPhone {
    final m = RegExp(r'^\+91(\d{5})(\d{5})$').firstMatch(phone);
    return m == null ? phone : '+91 ${m[1]} ${m[2]}';
  }

  String get firstName => name.trim().split(RegExp(r'\s+')).first;

  String get initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
  }
}

class DeviceSession {
  final String id;
  final String deviceName;
  final String? platform;
  final String? appVersion;
  final String? location;
  final DateTime createdAt;
  final DateTime lastUsedAt;
  final bool current;

  DeviceSession.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        deviceName = j['deviceName'] as String,
        platform = j['platform'] as String?,
        appVersion = j['appVersion'] as String?,
        location = j['location'] as String?,
        createdAt = _fromEpoch(j['createdAt']),
        lastUsedAt = _fromEpoch(j['lastUsedAt']),
        current = j['current'] as bool? ?? false;
}

class UpdateInfo {
  final String version;
  final int build;
  final String notes;
  final int size;
  final String sha256;
  final String downloadUrl;
  final bool mandatory;

  UpdateInfo.fromJson(Map<String, dynamic> latest, {required this.mandatory})
      : version = latest['version'] as String,
        build = (latest['build'] as num).toInt(),
        notes = (latest['notes'] as String?) ?? '',
        size = (latest['size'] as num).toInt(),
        sha256 = latest['sha256'] as String,
        downloadUrl = latest['downloadUrl'] as String;
}

class ApiException implements Exception {
  final String message;
  final int? status;
  ApiException(this.message, [this.status]);
  @override
  String toString() => message;
}

/// Talks to the backend and keeps tokens in the device's encrypted storage.
class ApiClient {
  ApiClient._();
  static final ApiClient instance = ApiClient._();

  static const _accessKey = 'access_token';
  static const _refreshKey = 'refresh_token';
  static const _timeout = Duration(seconds: 20);

  final _storage = const FlutterSecureStorage();
  // Created on first use (tests swap in a fake before that).
  late http.Client _http = http.Client();
  String? _accessToken;
  String? _refreshToken;
  Future<bool>? _refreshing;

  /// Bumped on every sign-in and sign-out. A response that belongs to an older
  /// session (still in flight when the user signed out) is ignored instead of
  /// being mistaken for "your session expired".
  int _epoch = 0;

  @visibleForTesting
  set httpClient(http.Client client) => _http = client;

  /// Called when the session ends unexpectedly (signed out from another device,
  /// password changed elsewhere, account disabled…). The app sends the user to login.
  void Function(String message)? onSessionExpired;

  bool get isSignedIn => _refreshToken != null;

  /// Called after sign-in and sign-out (used to re-link the push token).
  void Function()? onAuthChanged;

  // ---------- Auth ----------

  Future<User> login(String phone, String password) async {
    final info = await AppInfo.load();
    final data = await _send('POST', '/api/auth/login', body: {
      'phone': phone,
      'password': password,
      'device': {'name': info.deviceName, 'platform': info.platform, 'appVersion': info.version},
    });
    _epoch++;
    await _saveTokens(data);
    onAuthChanged?.call();
    return User.fromJson(data['user'] as Map<String, dynamic>);
  }

  /// Returns the signed-in user, or null if there's no valid saved session.
  Future<User?> restoreSession() async {
    _accessToken = await _storage.read(key: _accessKey);
    _refreshToken = await _storage.read(key: _refreshKey);
    if (_refreshToken == null) return null;
    try {
      return await me(notifyExpiry: false);
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _clearTokens();
        return null;
      }
      rethrow;
    }
  }

  Future<User> me({bool notifyExpiry = true}) async {
    final data = await _send('GET', '/api/auth/me', auth: true, notifyExpiry: notifyExpiry);
    return User.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<void> logout() async {
    // Sign out locally first: from this moment no screen can use the old session,
    // and late replies to its requests are ignored (see _epoch).
    final token = _accessToken;
    _epoch++;
    await _clearTokens();
    onAuthChanged?.call();
    if (token == null) return;
    try {
      // Tell the server (best effort: signing out must work offline too).
      await _http
          .post(Uri.parse('$apiBaseUrl/api/auth/logout'), headers: {'Authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  /// Returns how many other devices were signed out.
  Future<int> changePassword(String current, String next) async {
    final data = await _send('POST', '/api/auth/change-password',
        auth: true, body: {'currentPassword': current, 'newPassword': next});
    return (data['signedOutDevices'] as num?)?.toInt() ?? 0;
  }

  // ---------- Sessions ----------

  Future<List<DeviceSession>> sessions() async {
    final data = await _send('GET', '/api/auth/sessions', auth: true);
    return (data['sessions'] as List).map((s) => DeviceSession.fromJson(s as Map<String, dynamic>)).toList();
  }

  Future<void> revokeSession(String id) => _send('DELETE', '/api/auth/sessions/$id', auth: true);

  Future<int> revokeOtherSessions() async {
    final data = await _send('POST', '/api/auth/sessions/revoke-others', auth: true);
    return (data['signedOutDevices'] as num?)?.toInt() ?? 0;
  }

  // ---------- Transport ledger (customers, suppliers, drivers, vehicles) ----------

  Future<List<Map<String, dynamic>>> ledgerList(String path, {String? query}) async {
    final q = query == null || query.isEmpty ? '' : '?q=${Uri.encodeQueryComponent(query)}';
    final data = await _send('GET', '/api/ledger/$path$q', auth: true);
    return (data['items'] as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> ledgerCreate(String path, Map<String, dynamic> body) async =>
      ((await _send('POST', '/api/ledger/$path', auth: true, body: body))['item'] as Map).cast<String, dynamic>();

  Future<Map<String, dynamic>> ledgerUpdate(String path, String id, Map<String, dynamic> body) async =>
      ((await _send('PATCH', '/api/ledger/$path/$id', auth: true, body: body))['item'] as Map).cast<String, dynamic>();

  Future<void> ledgerDelete(String path, String id) => _send('DELETE', '/api/ledger/$path/$id', auth: true);

  /// Counts + profit/loss for today, this month and all time ([today] is the phone's local date).
  Future<Map<String, dynamic>> ledgerSummary({required String today}) async =>
      (await _send('GET', '/api/ledger/summary?today=$today', auth: true)).cast<String, dynamic>();

  // ---------- Party accounts (credit / debit) ----------

  Future<Map<String, dynamic>> ledgerStatement(String kind, String id, {String? from, String? to}) async {
    final params = {'from': ?from, 'to': ?to};
    final qs = params.isEmpty ? '' : '?${Uri(queryParameters: params).query}';
    return (await _send('GET', '/api/ledger/statement/$kind/$id$qs', auth: true)).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> ledgerBalances() async =>
      (await _send('GET', '/api/ledger/balances', auth: true)).cast<String, dynamic>();

  Future<void> paymentCreate(Map<String, dynamic> body) => _send('POST', '/api/ledger/payments', auth: true, body: body);

  Future<void> paymentUpdate(String id, Map<String, dynamic> body) =>
      _send('PUT', '/api/ledger/payments/$id', auth: true, body: body);

  Future<void> paymentDelete(String id) => _send('DELETE', '/api/ledger/payments/$id', auth: true);

  // ---------- Fuel (filled at petrol bunks on credit) ----------

  Future<Map<String, dynamic>> fuelList({String? from, String? to, String? bunkId}) async {
    final params = {'from': ?from, 'to': ?to, 'bunkId': ?bunkId};
    final qs = params.isEmpty ? '' : '?${Uri(queryParameters: params).query}';
    return (await _send('GET', '/api/ledger/fuel$qs', auth: true)).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> fuelGet(String id) async => _item(await _send('GET', '/api/ledger/fuel/$id', auth: true));

  Future<void> fuelCreate(Map<String, dynamic> body) => _send('POST', '/api/ledger/fuel', auth: true, body: body);

  Future<void> fuelUpdate(String id, Map<String, dynamic> body) => _send('PUT', '/api/ledger/fuel/$id', auth: true, body: body);

  Future<void> fuelDelete(String id) => _send('DELETE', '/api/ledger/fuel/$id', auth: true);

  // ---------- Orders ----------

  Future<({List<Map<String, dynamic>> items, Map<String, dynamic> totals})> ordersList(
      {String? from, String? to, String? query, int? limit, String? status, String? yarn}) async {
    final params = {
      'from': ?from,
      'to': ?to,
      'status': ?status,
      'yarn': ?yarn,
      if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      if (limit != null) 'limit': '$limit',
    };
    final qs = params.isEmpty ? '' : '?${Uri(queryParameters: params).query}';
    final data = await _send('GET', '/api/ledger/orders$qs', auth: true);
    return (
      items: (data['items'] as List).cast<Map<String, dynamic>>(),
      totals: (data['totals'] as Map).cast<String, dynamic>(),
    );
  }

  Map<String, dynamic> _item(Map<String, dynamic> d) => (d['item'] as Map).cast<String, dynamic>();

  Future<Map<String, dynamic>> orderGet(String id) async => _item(await _send('GET', '/api/ledger/orders/$id', auth: true));

  Future<Map<String, dynamic>> orderCreate(Map<String, dynamic> body) async =>
      _item(await _send('POST', '/api/ledger/orders', auth: true, body: body));

  Future<Map<String, dynamic>> orderUpdate(String id, Map<String, dynamic> body) async =>
      _item(await _send('PUT', '/api/ledger/orders/$id', auth: true, body: body));

  Future<Map<String, dynamic>> orderSetStatus(String id, String status, {Map<String, String>? challans}) async =>
      _item(await _send('PATCH', '/api/ledger/orders/$id/status', auth: true, body: {
        'status': status,
        if (challans != null)
          'challans': [for (final e in challans.entries) {'dropId': e.key, 'challanNo': e.value}],
      }));

  /// A party's payment to the mill for one drop's yarn: the whole balance ([full]) or [amount].
  Future<Map<String, dynamic>> orderAddYarnPayment(String id,
          {required String dropId, required bool full, double? amount, required String date, required String method, String? note}) async =>
      _item(await _send('POST', '/api/ledger/orders/$id/yarn-payments', auth: true, body: {
        'dropId': dropId,
        'full': full,
        if (!full) 'amount': amount,
        'date': date,
        'method': method,
        if (note != null && note.isNotEmpty) 'note': note,
      }));

  Future<Map<String, dynamic>> orderDeleteYarnPayment(String id, String paymentId) async =>
      _item(await _send('DELETE', '/api/ledger/orders/$id/yarn-payments/$paymentId', auth: true));

  Future<void> orderDelete(String id) => _send('DELETE', '/api/ledger/orders/$id', auth: true);

  // ---------- Notifications ----------

  /// Broadcasts, plus this user's personal notifications when signed in.
  Future<List<Map<String, dynamic>>> notificationsSince(int since) async {
    final data = await _send('GET', '/api/notifications?since=$since', auth: isSignedIn, notifyExpiry: false);
    return (data['notifications'] as List).cast<Map<String, dynamic>>();
  }

  /// Link this device's Firebase push token to the current session (or to no one when signed out).
  Future<void> registerPushToken(String token, {required String platform, String? appVersion}) async {
    await _send('POST', '/api/push/register',
        auth: isSignedIn,
        notifyExpiry: false,
        body: {'token': token, 'platform': platform, 'appVersion': ?appVersion});
  }

  // ---------- App updates ----------

  /// Returns the update to install, or null if this build is the latest.
  Future<UpdateInfo?> checkForUpdate({required String platform, required int build}) async {
    final data = await _send('GET', '/api/app/latest?platform=$platform&build=$build');
    if (data['updateAvailable'] != true) return null;
    return UpdateInfo.fromJson(data['latest'] as Map<String, dynamic>, mandatory: data['mandatory'] == true);
  }

  Future<bool> health() async {
    try {
      final res = await _http.get(Uri.parse('$apiBaseUrl/health')).timeout(_timeout);
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ---------- Internals ----------

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool auth = false,
    bool retried = false,
    bool notifyExpiry = true,
  }) async {
    final epoch = _epoch;
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (auth && _accessToken != null) 'Authorization': 'Bearer $_accessToken',
    };

    http.Response res;
    try {
      final req = http.Request(method, Uri.parse('$apiBaseUrl$path'))..headers.addAll(headers);
      if (body != null) req.body = jsonEncode(body);
      res = await http.Response.fromStream(await _http.send(req).timeout(_timeout));
    } on TimeoutException {
      throw ApiException('The server took too long to respond. Please try again.');
    } on http.ClientException {
      throw ApiException('Could not reach the server. Check your internet connection and try again.');
    }

    if (res.statusCode == 401 && auth) {
      // The user signed out (or signed in again) while this request was in flight:
      // this 401 is about the old session, not the current one.
      if (epoch != _epoch) throw ApiException('Signed out', 401);
      // Access token expired: refresh once, then retry the original request.
      if (!retried && _refreshToken != null && await _refresh() && epoch == _epoch) {
        return _send(method, path, body: body, auth: auth, retried: true, notifyExpiry: notifyExpiry);
      }
      // The session is gone (signed out elsewhere, password changed, …).
      if (epoch == _epoch && _refreshToken == null && notifyExpiry) {
        onSessionExpired?.call('You were signed out. Please sign in again.');
      }
    }

    Map<String, dynamic> data = {};
    if (res.body.isNotEmpty) {
      try {
        data = jsonDecode(res.body) as Map<String, dynamic>;
      } catch (_) {}
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return data;
    throw ApiException(_messageFor(res.statusCode, data['message'] as String?), res.statusCode);
  }

  String _messageFor(int status, String? serverMessage) {
    if (status == 429) return 'Too many attempts. Please wait a minute and try again.';
    if (status >= 500) return 'Something went wrong on our side. Please try again.';
    return serverMessage ?? 'Request failed ($status).';
  }

  /// Concurrent 401s share one refresh call (refresh tokens are single-use).
  Future<bool> _refresh() => _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);

  Future<bool> _doRefresh() async {
    final epoch = _epoch;
    try {
      final info = await AppInfo.load();
      final res = await _http
          .post(Uri.parse('$apiBaseUrl/api/auth/refresh'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'refreshToken': _refreshToken, 'appVersion': info.version}))
          .timeout(_timeout);
      // Signed out while refreshing: don't bring the old session back.
      if (epoch != _epoch) return false;
      if (res.statusCode != 200) {
        if (res.statusCode == 401) await _clearTokens();
        return false;
      }
      await _saveTokens(jsonDecode(res.body) as Map<String, dynamic>);
      return true;
    } catch (_) {
      return false; // offline: keep tokens, try again later
    }
  }

  Future<void> _saveTokens(Map<String, dynamic> data) async {
    _accessToken = data['accessToken'] as String;
    _refreshToken = data['refreshToken'] as String;
    await _storage.write(key: _accessKey, value: _accessToken);
    await _storage.write(key: _refreshKey, value: _refreshToken);
  }

  Future<void> _clearTokens() async {
    _accessToken = null;
    _refreshToken = null;
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
  }
}
