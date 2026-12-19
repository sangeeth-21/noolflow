import 'package:flutter/material.dart';

import '../notifications.dart';
import '../theme.dart';
import '../widgets.dart';
import '../i18n.dart';

/// Inbox of every notification received on this device.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _center = NotificationCenter.instance;

  @override
  void initState() {
    super.initState();
    _center.poll();
  }

  @override
  void dispose() {
    // Everything that was on screen counts as seen.
    _center.markAllRead();
    super.dispose();
  }

  (IconData, Color) _style(String type) => switch (type) {
        'update' => (Icons.system_update_rounded, Brand.orange),
        'alert' => (Icons.warning_amber_rounded, Brand.error),
        _ => (Icons.notifications_none_rounded, Brand.navy),
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Notifications')),
        actions: [
          ListenableBuilder(
            listenable: _center,
            builder: (context, _) => _center.items.isEmpty
                ? const SizedBox.shrink()
                : PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert_rounded, color: Brand.navy),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    onSelected: (v) async {
                      if (v == 'read') await _center.markAllRead();
                      if (v == 'clear' &&
                          context.mounted &&
                          await confirmDialog(context,
                              title: tr('Clear all notifications?'),
                              message: tr('This removes them from this device.'),
                              confirm: tr('Clear'),
                              destructive: true)) {
                        await _center.clear();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'read', child: Text(tr('Mark all as read'))),
                      PopupMenuItem(value: 'clear', child: Text(tr('Clear all'))),
                    ],
                  ),
          ),
        ],
      ),
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: _center.poll,
        child: ListenableBuilder(
          listenable: _center,
          builder: (context, _) {
            final items = _center.items;
            if (items.isEmpty) {
              return ListView(children: [
                SizedBox(height: 120),
                Icon(Icons.notifications_off_outlined, size: 56, color: Brand.border),
                SizedBox(height: 16),
                Center(
                  child: Text(tr('No notifications yet'),
                      style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 16)),
                ),
                SizedBox(height: 6),
                Center(
                  child: Text(tr('Announcements and updates will show up here.'),
                      style: TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500)),
                ),
              ]);
            }
            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final n = items[i];
                final (icon, color) = _style(n.type);
                return Material(
                  color: n.read ? Colors.white : Brand.orangeSoft.withValues(alpha: 0.55),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: n.read ? Brand.border : Brand.orange.withValues(alpha: 0.25)),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      _center.markRead(n);
                      _center.onOpen?.call(n);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                          child: Icon(icon, color: color, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Expanded(
                                child: Text(n.title,
                                    style: TextStyle(
                                        color: Brand.navy,
                                        fontSize: 15,
                                        fontWeight: n.read ? FontWeight.w600 : FontWeight.w800)),
                              ),
                              if (!n.read)
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: const BoxDecoration(color: Brand.orange, shape: BoxShape.circle),
                                ),
                            ]),
                            const SizedBox(height: 4),
                            Text(n.body, style: const TextStyle(color: Brand.textMuted, height: 1.4, fontSize: 13.5)),
                            const SizedBox(height: 6),
                            Text(
                              [timeAgo(n.createdAt), if (n.personal) tr('Just for you')].join(' · '),
                              style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w500),
                            ),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
