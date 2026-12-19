import 'package:flutter/material.dart';

import '../api.dart';
import '../app_info.dart';
import '../navigation.dart';
import '../notifications.dart';
import '../prefs.dart';
import '../theme.dart';
import '../update_ui.dart';
import '../updater.dart';
import '../widgets.dart';
import 'change_password_screen.dart';
import 'notifications_screen.dart';
import 'sessions_screen.dart';
import '../i18n.dart';

class SettingsScreen extends StatefulWidget {
  final User user;
  final bool showBack;
  const SettingsScreen({super.key, required this.user, this.showBack = true});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  AppInfo? _app;
  bool _autoCheck = true;
  bool _autoDownload = true;
  int? _sessionCount;
  bool? _serverOnline;
  bool _signingOut = false;
  bool? _notificationsOn;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _load();
    // Coming back from Android's notification settings: refresh the switch.
    _lifecycle = AppLifecycleListener(onResume: _refreshNotificationStatus);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refreshNotificationStatus() async {
    final on = await NotificationCenter.instance.permissionGranted();
    if (mounted) setState(() => _notificationsOn = on);
  }

  Future<void> _load() async {
    final api = ApiClient.instance;
    final app = await AppInfo.load();
    final autoCheck = await Prefs.autoCheckUpdates();
    final autoDownload = await Prefs.autoDownloadUpdates();
    final notificationsOn = await NotificationCenter.instance.permissionGranted();
    if (!mounted) return;
    setState(() {
      _notificationsOn = notificationsOn;
      _app = app;
      _autoCheck = autoCheck;
      _autoDownload = autoDownload;
    });
    final online = await api.health();
    List<DeviceSession>? sessions;
    try {
      sessions = await api.sessions();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _serverOnline = online;
      _sessionCount = sessions?.length;
    });
  }

  /// Turning on asks Android for permission; if it was blocked (or to turn off),
  /// open the system notification settings for this app.
  Future<void> _toggleNotifications() async {
    final center = NotificationCenter.instance;
    if (_notificationsOn != true) {
      final granted = await center.requestPermission();
      if (!granted) await center.openSystemSettings();
    } else {
      await center.openSystemSettings();
    }
    await _refreshNotificationStatus();
  }

  Future<void> _signOut({required bool everywhere}) async {
    final ok = await confirmDialog(
      context,
      title: everywhere ? tr('Sign out everywhere?') : tr('Sign out?'),
      message: everywhere
          ? tr('You will be signed out on all devices, including this one.')
          : tr('You will need your mobile number and password to sign in again.'),
      confirm: tr('Sign out'),
      destructive: true,
    );
    if (!ok) return;
    setState(() => _signingOut = true);
    final api = ApiClient.instance;
    if (everywhere) {
      try {
        await api.revokeOtherSessions();
      } catch (_) {}
    }
    await api.logout();
    goToLogin();
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.user;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Settings')), automaticallyImplyLeading: widget.showBack),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
        children: [
          // ---------- Profile ----------
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
            child: Row(children: [
              CircleAvatar(
                radius: 30,
                backgroundColor: Brand.orange,
                child: Text(u.initials,
                    style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(u.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text(u.formattedPhone,
                      style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(tr('Member since {date}', {'date': formatDate(u.createdAt)}),
                      style: const TextStyle(color: Color(0xFF8E9AB5), fontSize: 12.5, fontWeight: FontWeight.w500)),
                ]),
              ),
            ]),
          ),

          // ---------- Security ----------
          SectionLabel(tr('Security')),
          AppCard(
            child: Column(children: [
              SettingsTile(
                icon: Icons.password_rounded,
                title: tr('Change password'),
                subtitle: tr('Other devices will be signed out'),
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => const ChangePasswordScreen()))
                    .then((_) => _load()),
              ),
              const TileDivider(),
              SettingsTile(
                icon: Icons.devices_rounded,
                color: Brand.navy,
                title: tr('Active sessions'),
                subtitle: _sessionCount == null
                    ? tr('Devices where you’re signed in')
                    : tr('{n} device(s) signed in', {'n': _sessionCount}),
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => const SessionsScreen()))
                    .then((_) => _load()),
              ),
            ]),
          ),

          // ---------- Language ----------
          SectionLabel(tr('Language')),
          AppCard(
            child: Row(children: [
              for (final (code, label) in const [('en', 'English'), ('ta', 'தமிழ்')])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Material(
                      color: Lang.instance.code == code ? Brand.navy : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => Lang.instance.set(code),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            if (Lang.instance.code == code) ...[
                              const Icon(Icons.check_circle_rounded, color: Brand.orange, size: 18),
                              const SizedBox(width: 8),
                            ],
                            Text(label,
                                style: TextStyle(
                                  color: Lang.instance.code == code ? Colors.white : Brand.navy,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                )),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),

          // ---------- Notifications ----------
          SectionLabel(tr('Notifications')),
          AppCard(
            child: Column(children: [
              SettingsTile(
                icon: Icons.notifications_active_outlined,
                title: tr('Pop-up notifications'),
                subtitle: _notificationsOn == null
                    ? tr('Checking…')
                    : (_notificationsOn! ? tr('On: you’ll get alerts and update notices') : tr('Off: tap to turn on')),
                trailing: Switch(
                  value: _notificationsOn ?? false,
                  activeTrackColor: Brand.orange,
                  onChanged: (_) => _toggleNotifications(),
                ),
                onTap: _toggleNotifications,
              ),
              const TileDivider(),
              ListenableBuilder(
                listenable: NotificationCenter.instance,
                builder: (context, _) {
                  final unread = NotificationCenter.instance.unread;
                  return SettingsTile(
                    icon: Icons.inbox_outlined,
                    color: Brand.navy,
                    title: tr('Notification inbox'),
                    subtitle: unread == 0 ? tr('All caught up') : tr('{n} unread', {'n': unread}),
                    onTap: () => Navigator.of(context)
                        .push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
                  );
                },
              ),
            ]),
          ),

          // ---------- Updates ----------
          SectionLabel(tr('App updates')),
          AppCard(
            child: Column(children: [
              _UpdateTile(app: _app),
              const TileDivider(),
              SettingsTile(
                icon: Icons.autorenew_rounded,
                color: Brand.navy,
                title: tr('Check automatically'),
                subtitle: tr('Look for new versions when the app opens'),
                trailing: Switch(
                  value: _autoCheck,
                  activeTrackColor: Brand.orange,
                  onChanged: (v) {
                    setState(() => _autoCheck = v);
                    Prefs.setAutoCheckUpdates(v);
                  },
                ),
              ),
              const TileDivider(),
              SettingsTile(
                icon: Icons.download_for_offline_outlined,
                color: Brand.navy,
                title: tr('Download automatically'),
                subtitle: tr('Get updates ready in the background'),
                trailing: Switch(
                  value: _autoDownload,
                  activeTrackColor: Brand.orange,
                  onChanged: (v) {
                    setState(() => _autoDownload = v);
                    Prefs.setAutoDownloadUpdates(v);
                  },
                ),
              ),
            ]),
          ),

          // ---------- About ----------
          SectionLabel(tr('About')),
          AppCard(
            child: Column(children: [
              SettingsTile(
                icon: Icons.info_outline_rounded,
                color: Brand.navy,
                title: tr('App version'),
                subtitle: _app?.label ?? '…',
              ),
              const TileDivider(),
              SettingsTile(
                icon: Icons.cloud_outlined,
                color: _serverOnline == false ? Brand.error : Brand.success,
                title: tr('Server'),
                subtitle: _serverOnline == null ? tr('Checking…') : (_serverOnline! ? tr('Connected') : tr('Unreachable')),
              ),
              const TileDivider(),
              SettingsTile(
                icon: Icons.phone_android_rounded,
                color: Brand.navy,
                title: tr('This device'),
                subtitle: _app?.deviceName ?? '…',
              ),
            ]),
          ),

          // ---------- Sign out ----------
          SectionLabel(tr('Account')),
          AppCard(
            child: Column(children: [
              SettingsTile(
                icon: Icons.logout_rounded,
                color: Brand.error,
                title: tr('Sign out'),
                showChevron: false,
                onTap: _signingOut ? null : () => _signOut(everywhere: false),
              ),
              const TileDivider(),
              SettingsTile(
                icon: Icons.phonelink_erase_rounded,
                color: Brand.error,
                title: tr('Sign out of all devices'),
                showChevron: false,
                onTap: _signingOut ? null : () => _signOut(everywhere: true),
              ),
            ]),
          ),
          const SizedBox(height: 28),
          const Center(child: BrandLockup(logoSize: 22, fontSize: 15)),
        ],
      ),
    );
  }
}

/// Shows the current version and a "Check for updates" action that reflects live status.
class _UpdateTile extends StatelessWidget {
  final AppInfo? app;
  const _UpdateTile({required this.app});

  @override
  Widget build(BuildContext context) {
    final u = UpdateController.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        if (!u.supported) {
          return SettingsTile(
            icon: Icons.system_update_rounded,
            title: tr('Updates'),
            subtitle: tr('Updates for this platform come from the app store'),
          );
        }
        final info = u.info;
        String subtitle;
        Widget? trailing;
        VoidCallback? onTap = () => u.check();

        switch (u.status) {
          case UpdateStatus.checking:
            subtitle = tr('Checking…');
            trailing = const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: Brand.orange));
            onTap = null;
          case UpdateStatus.upToDate:
            subtitle = tr('You’re on the latest version');
            trailing = const Icon(Icons.check_circle_rounded, color: Brand.success);
          case UpdateStatus.downloading:
            subtitle = tr('Downloading {v} · {p}%', {'v': info?.version, 'p': (u.progress * 100).round()});
            trailing = SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                  strokeWidth: 2.5, value: u.progress == 0 ? null : u.progress, color: Brand.orange),
            );
            onTap = () => showUpdateSheet(context);
          case UpdateStatus.available:
          case UpdateStatus.ready:
          case UpdateStatus.needsPermission:
          case UpdateStatus.installing:
            subtitle = u.status == UpdateStatus.available
                ? tr('Version {v} available', {'v': info?.version})
                : tr('Version {v} ready to install', {'v': info?.version});
            trailing = Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: Brand.orange, borderRadius: BorderRadius.circular(99)),
              child: Text(tr('Update'), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5)),
            );
            onTap = () => showUpdateSheet(context);
          case UpdateStatus.error:
            subtitle = u.error != null ? tr(u.error!) : tr('Could not check for updates');
          case UpdateStatus.idle:
            subtitle = tr('Current version {v}', {'v': app?.version ?? ''});
        }

        return SettingsTile(
          icon: Icons.system_update_rounded,
          title: tr('Check for updates'),
          subtitle: subtitle,
          trailing: trailing,
          onTap: onTap,
        );
      },
    );
  }
}
