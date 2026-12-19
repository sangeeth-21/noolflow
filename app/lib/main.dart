import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'api.dart';
import 'navigation.dart';
import 'notifications.dart';
import 'push.dart';
import 'screens/notifications_screen.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'theme.dart';
import 'update_ui.dart';
import 'updater.dart';
import 'widgets.dart';
import 'i18n.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  ));
  // Signed out remotely (another device, password change, account disabled) -> back to login.
  ApiClient.instance.onSessionExpired = goToLogin;

  // Pop-up notifications: tapping an "update" one opens the updater, others open the inbox.
  final notifications = NotificationCenter.instance;
  notifications.onOpen = _openNotification;
  try {
    await notifications.init();
  } catch (e) {
    debugPrint('Notifications init failed: $e');
  }
  // Firebase push (instant, works while closed). Re-link the device on sign-in/out.
  ApiClient.instance.onAuthChanged = PushService.registerToken;
  await PushService.init();
  await Lang.instance.load(); // saved English / Tamil choice
  runApp(const NoolflowApp());
}

Future<void> _openNotification(AppNotification n) async {
  if (n.type == 'update' && UpdateController.instance.supported) {
    final updates = UpdateController.instance;
    if (updates.info == null || updates.status == UpdateStatus.error) await updates.check();
    final ctx = navigatorKey.currentState?.overlay?.context;
    if (ctx != null && ctx.mounted && updates.info != null) {
      showUpdateSheet(ctx);
      return;
    }
  }
  navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => const NotificationsScreen()));
}

class NoolflowApp extends StatefulWidget {
  const NoolflowApp({super.key});

  @override
  State<NoolflowApp> createState() => _NoolflowAppState();
}

class _NoolflowAppState extends State<NoolflowApp> with WidgetsBindingObserver {
  final _updates = UpdateController.instance;
  int? _promptedBuild;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updates.addListener(_maybePromptUpdate);
    NotificationCenter.instance.startForegroundPolling();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates.removeListener(_maybePromptUpdate);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _updates.onResume();
      _updates.autoCheck();
      NotificationCenter.instance.startForegroundPolling(); // polls now, then every minute
    } else if (state == AppLifecycleState.paused) {
      NotificationCenter.instance.stopForegroundPolling(); // background task takes over
    }
  }

  /// Pop up the update sheet automatically, once per release: as soon as a
  /// mandatory update is found, or when a downloaded update is ready to install.
  void _maybePromptUpdate() {
    final info = _updates.info;
    if (info == null || _promptedBuild == info.build) return;
    final s = _updates.status;
    // Required updates are handled by the full-screen UpdateGate instead.
    if (info.mandatory || s != UpdateStatus.ready) return;
    final ctx = navigatorKey.currentState?.overlay?.context;
    if (ctx == null) return;
    _promptedBuild = info.build;
    showUpdateSheet(ctx);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Lang.instance,
        builder: (context, _) => MaterialApp(
        title: 'Noolflow',
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        theme: buildTheme(),
        home: const AuthGate(),
        // A required update blocks the whole app (above every screen).
        builder: (context, child) {
          // Text a little smaller than the phone default so figures fit on one line.
          // Still follows the phone's font-size setting (it's scaled, not fixed).
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(textScaler: _SmallerText(mq.textScaler)),
            child: UpdateGate(child: child ?? const SizedBox.shrink()),
          );
        },
        // Material widgets (date pickers, dialogs, …) follow the app language too.
        locale: Lang.instance.locale,
        supportedLocales: Lang.supported,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
      ),
      );
}

/// Decides where to start: dashboard if a saved session is still valid, else login.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
    UpdateController.instance.autoCheck();
  }

  Future<void> _start() async {
    setState(() => _error = null);
    try {
      final user = await ApiClient.instance.restoreSession();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
          PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (_, _, _) => user == null ? const LoginScreen() : HomeShell(initialUser: user),
        transitionsBuilder: (_, anim, _, child) => FadeTransition(opacity: anim, child: child),
      ), (_) => false);
    } on ApiException catch (e) {
      // A saved session exists but couldn't be verified (e.g. offline): let the user retry.
      if (mounted) setState(() => _error = tr(e.message));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const BrandLogo(size: 96),
              const SizedBox(height: 28),
              if (_error == null)
                const SizedBox(
                    width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, color: Brand.orange))
              else ...[
                ErrorBanner(_error!),
                const SizedBox(height: 16),
                SizedBox(width: 200, child: PrimaryButton(label: tr('Try again'), onPressed: _start)),
              ],
            ]),
          ),
        ),
      );
}

/// The phone's text scale × 0.92.
class _SmallerText extends TextScaler {
  final TextScaler base;
  const _SmallerText(this.base);

  @override
  double scale(double fontSize) => base.scale(fontSize) * 0.92;

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => base.scale(14) / 14 * 0.92;

  @override
  bool operator ==(Object other) => other is _SmallerText && other.base == base;

  @override
  int get hashCode => base.hashCode;
}
