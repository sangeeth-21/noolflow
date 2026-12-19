import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets.dart';
import '../i18n.dart';

/// Lists every device signed in to this account, with the option to sign them out.
class SessionsScreen extends StatefulWidget {
  final bool showBack;
  const SessionsScreen({super.key, this.showBack = true});

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<DeviceSession>? _sessions;
  String? _error;
  final Set<String> _busy = {};
  bool _revokingAll = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await ApiClient.instance.sessions();
      if (mounted) setState(() => (_sessions = s, _error = null));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = tr(e.message));
    }
  }

  Future<void> _revoke(DeviceSession s) async {
    final ok = await confirmDialog(
      context,
      title: tr('Sign out this device?'),
      message: tr('“{name}” will be signed out right away.', {'name': s.deviceName}),
      confirm: tr('Sign out'),
      destructive: true,
    );
    if (!ok) return;
    setState(() => _busy.add(s.id));
    try {
      await ApiClient.instance.revokeSession(s.id);
      if (!mounted) return;
      setState(() => _sessions?.removeWhere((x) => x.id == s.id));
      showSnack(context, tr('{name} signed out', {'name': s.deviceName}));
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    } finally {
      if (mounted) setState(() => _busy.remove(s.id));
    }
  }

  Future<void> _revokeOthers() async {
    final ok = await confirmDialog(
      context,
      title: tr('Sign out other devices?'),
      message: tr('Every device except this one will be signed out.'),
      confirm: tr('Sign out all'),
      destructive: true,
    );
    if (!ok) return;
    setState(() => _revokingAll = true);
    try {
      final n = await ApiClient.instance.revokeOtherSessions();
      if (!mounted) return;
      showSnack(context, n == 0 ? tr('No other devices were signed in') : tr('Signed out {n} device(s)', {'n': n}));
      await _load();
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    } finally {
      if (mounted) setState(() => _revokingAll = false);
    }
  }

  IconData _iconFor(DeviceSession s) => switch (s.platform) {
        'android' => Icons.phone_android_rounded,
        'ios' => Icons.phone_iphone_rounded,
        'web' => Icons.language_rounded,
        _ => Icons.devices_other_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    final others = sessions?.where((s) => !s.current).length ?? 0;

    return Scaffold(
      appBar: AppBar(title: Text(tr('Active sessions')), automaticallyImplyLeading: widget.showBack),
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
          children: [
            Text(
              tr('These devices are signed in to your account. If you don’t recognise one, sign it out and change your password.'),
              style: TextStyle(color: Brand.textMuted, height: 1.45, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 20),
            if (_error != null && sessions == null) ...[
              ErrorBanner(_error!),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _load, child: Text(tr('Try again'))),
            ] else if (sessions == null)
              const Padding(
                padding: EdgeInsets.only(top: 60),
                child: Center(child: CircularProgressIndicator(color: Brand.orange)),
              )
            else ...[
              for (final s in sessions) ...[
                AppCard(
                  padding: const EdgeInsets.all(16),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: s.current ? Brand.orangeSoft : Brand.navySoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(_iconFor(s), color: s.current ? Brand.orange : Brand.navy, size: 22),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Flexible(
                            child: Text(s.deviceName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 15)),
                          ),
                          if (s.current) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(color: Brand.orange, borderRadius: BorderRadius.circular(99)),
                              child: Text(tr('This device'),
                                  style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                            ),
                          ],
                        ]),
                        const SizedBox(height: 4),
                        Text(
                          [
                            if (s.location != null) s.location!,
                            s.current ? tr('Active now') : tr('Active {when}', {'when': timeAgo(s.lastUsedAt).toLowerCase()}),
                          ].join(' · '),
                          style: const TextStyle(color: Brand.textMuted, fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            tr('Signed in {date}', {'date': formatDate(s.createdAt)}),
                            if (s.appVersion != null) 'v${s.appVersion}',
                          ].join(' · '),
                          style: const TextStyle(color: Brand.textMuted, fontSize: 12),
                        ),
                      ]),
                    ),
                    if (!s.current)
                      _busy.contains(s.id)
                          ? const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                  width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.error)),
                            )
                          : IconButton(
                              tooltip: tr('Sign out this device'),
                              onPressed: () => _revoke(s),
                              icon: const Icon(Icons.logout_rounded, color: Brand.error),
                            ),
                  ]),
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 8),
              if (others > 0)
                OutlinedButton.icon(
                  onPressed: _revokingAll ? null : _revokeOthers,
                  icon: const Icon(Icons.phonelink_erase_rounded),
                  label: Text(_revokingAll ? tr('Signing out…') : tr('Sign out all other devices')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Brand.error,
                    minimumSize: const Size.fromHeight(52),
                    side: BorderSide(color: Brand.error.withValues(alpha: 0.4)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    textStyle: const TextStyle(fontFamily: Brand.font, fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
