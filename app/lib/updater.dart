import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'app_info.dart';
import 'prefs.dart';

enum UpdateStatus { idle, checking, upToDate, available, downloading, ready, needsPermission, installing, error }

/// In-app updater: checks the Cloudflare backend for a newer release, downloads
/// the APK from R2, verifies its SHA-256, and installs it with Android's PackageInstaller.
class UpdateController extends ChangeNotifier {
  UpdateController._() {
    _channel.setMethodCallHandler(_onNativeCall);
  }
  static final UpdateController instance = UpdateController._();

  static const _channel = MethodChannel('com.noolflow.app/updater');
  static const _recheckEvery = Duration(minutes: 30);

  UpdateStatus status = UpdateStatus.idle;
  UpdateInfo? info;
  double progress = 0; // 0..1 while downloading
  String? error;
  DateTime? lastChecked;
  File? _apk;
  bool _busy = false;

  /// In-app install is Android-only (iOS updates go through the App Store).
  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get hasUpdate => info != null && status != UpdateStatus.upToDate && status != UpdateStatus.idle;

  void _set(UpdateStatus s, {String? err}) {
    status = s;
    error = err;
    notifyListeners();
  }

  /// Automatic check (app start / resume). Respects the user's settings and
  /// doesn't hit the server more than every 30 minutes.
  Future<void> autoCheck() async {
    if (!supported || _busy) return;
    if (lastChecked != null && DateTime.now().difference(lastChecked!) < _recheckEvery) return;
    // With "Check automatically" off we still ask the server, but only act on a
    // required update: those can't be skipped.
    await check(silent: true, requiredOnly: !await Prefs.autoCheckUpdates());
  }

  /// True while a required update is pending: the app is blocked until it's installed.
  bool get mustUpdate =>
      supported && (info?.mandatory ?? false) && status != UpdateStatus.upToDate && status != UpdateStatus.idle;

  @visibleForTesting
  void debugSet(UpdateInfo? newInfo, UpdateStatus newStatus, {double newProgress = 0, String? err}) {
    info = newInfo;
    progress = newProgress;
    _set(newStatus, err: err);
  }

  /// Ask the server for a newer build. With [silent], errors don't surface in the UI.
  Future<void> check({bool silent = false, bool requiredOnly = false}) async {
    if (!supported || _busy) return;
    _busy = true;
    if (!silent) _set(UpdateStatus.checking);
    try {
      final app = await AppInfo.load();
      final latest = await ApiClient.instance.checkForUpdate(platform: app.platform, build: app.build);
      lastChecked = DateTime.now();
      if (latest == null) {
        info = null;
        await _cleanupDownloads();
        _set(UpdateStatus.upToDate);
        return;
      }
      if (requiredOnly && !latest.mandatory) {
        if (info == null) _set(UpdateStatus.idle);
        return;
      }
      info = latest;
      _set(UpdateStatus.available);
      _busy = false;
      if (latest.mandatory || await Prefs.autoDownloadUpdates()) await download();
    } catch (e) {
      if (silent) {
        if (status == UpdateStatus.checking) _set(UpdateStatus.idle);
      } else {
        _set(UpdateStatus.error, err: e is ApiException ? e.message : 'Could not check for updates.');
      }
    } finally {
      _busy = false;
    }
  }

  /// Download the APK (resumes from cache if already downloaded and verified).
  Future<void> download() async {
    final u = info;
    if (!supported || u == null || _busy) return;
    _busy = true;
    progress = 0;
    _set(UpdateStatus.downloading);
    try {
      final dir = Directory('${(await getApplicationCacheDirectory()).path}/updates');
      await dir.create(recursive: true);
      final target = File('${dir.path}/noolflow-${u.build}.apk');

      if (await target.exists() && await _sha256Of(target) == u.sha256) {
        _apk = target;
        progress = 1;
        _set(UpdateStatus.ready);
        return;
      }

      final part = File('${target.path}.part');
      final client = http.Client();
      try {
        final res = await client.send(http.Request('GET', Uri.parse(u.downloadUrl))).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) throw const HttpException('download failed');
        final total = res.contentLength ?? u.size;

        final sink = part.openWrite();
        final digest = _DigestSink();
        final hasher = sha256.startChunkedConversion(digest);
        var received = 0;
        var lastNotify = DateTime.now();
        try {
          await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            hasher.add(chunk);
            received += chunk.length;
            if (DateTime.now().difference(lastNotify).inMilliseconds > 120) {
              progress = total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0;
              lastNotify = DateTime.now();
              notifyListeners();
            }
          }
        } finally {
          await sink.close();
        }
        hasher.close();

        if (digest.value.toString() != u.sha256) {
          await part.delete();
          throw const FormatException('checksum mismatch');
        }
        if (await target.exists()) await target.delete();
        _apk = await part.rename(target.path);
      } finally {
        client.close();
      }
      progress = 1;
      _set(UpdateStatus.ready);
    } on FormatException {
      _set(UpdateStatus.error, err: 'The download was corrupted. Please try again.');
    } catch (_) {
      _set(UpdateStatus.error, err: 'Download failed. Check your internet connection and try again.');
    } finally {
      _busy = false;
    }
  }

  /// Hand the verified APK to Android. Asks for "Install unknown apps" first if needed.
  Future<void> install() async {
    if (!supported || _apk == null) return;
    try {
      final allowed = await _channel.invokeMethod<bool>('canInstall') ?? false;
      if (!allowed) {
        _set(UpdateStatus.needsPermission);
        return;
      }
      _set(UpdateStatus.installing);
      await _channel.invokeMethod('install', {'path': _apk!.path});
    } on PlatformException catch (e) {
      _set(UpdateStatus.error, err: e.message ?? 'Could not start the installer.');
    }
  }

  Future<void> openInstallPermissionSettings() => _channel.invokeMethod('openInstallSettings');

  /// Called when the app returns to the foreground (e.g. after granting permission).
  Future<void> onResume() async {
    if (status == UpdateStatus.needsPermission) {
      final allowed = await _channel.invokeMethod<bool>('canInstall') ?? false;
      if (allowed) await install();
    } else if (status == UpdateStatus.installing) {
      // User dismissed the system dialog without choosing: let them try again.
      _set(UpdateStatus.ready);
    }
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    if (call.method != 'onInstallStatus') return;
    final args = Map<String, dynamic>.from(call.arguments as Map);
    switch (args['status']) {
      case 'pending':
        break; // system confirmation dialog is showing
      case 'success':
        break; // Android restarts the app on the new version
      case 'cancelled':
        _set(UpdateStatus.ready);
      default:
        _set(UpdateStatus.error, err: args['message'] as String? ?? 'The update could not be installed.');
    }
  }

  Future<String> _sha256Of(File f) async => (await sha256.bind(f.openRead()).first).toString();

  Future<void> _cleanupDownloads() async {
    if (!supported) return;
    try {
      final dir = Directory('${(await getApplicationCacheDirectory()).path}/updates');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}
