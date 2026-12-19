import 'package:flutter/material.dart';

import '../api.dart';
import '../ledger.dart';
import '../notifications.dart';
import '../theme.dart';
import 'dashboard_screen.dart';
import 'ledger_screen.dart';
import 'order_form_screen.dart';
import 'pending_screen.dart';
import 'settings_screen.dart';
import '../i18n.dart';

/// Signed-in shell: bottom navigation between Dashboard, Ledger, Contacts and Pending.
/// Settings opens from the profile picture on the dashboard.
class HomeShell extends StatefulWidget {
  final User initialUser;
  final int initialTab;
  const HomeShell({super.key, required this.initialUser, this.initialTab = 0});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const _dashboard = 0, _ledger = 1, _parties = 2, _pending = 3;

  late int _index = widget.initialTab;
  final _section = ValueNotifier<LedgerKind>(LedgerKind.supplier);
  // Bumped each time Pending is opened so it shows fresh figures.
  int _pendingVisits = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _askForNotifications());
  }

  @override
  void dispose() {
    _section.dispose();
    super.dispose();
  }

  void _select(int i) {
    if (i == _index && i != _pending) return;
    setState(() {
      if (i == _pending) _pendingVisits++;
      _index = i;
    });
  }

  /// Parties tab → a section (customers, suppliers, drivers, vehicles, warehouses).
  void _openParties(LedgerKind k) {
    _section.value = k;
    _select(_parties);
  }

  /// Explain first, then show Android's permission dialog (only once).
  Future<void> _askForNotifications() async {
    final center = NotificationCenter.instance;
    if (!center.supported || await center.permissionGranted() || await center.hasAskedPermission()) return;
    if (!mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        icon: Container(
          padding: const EdgeInsets.all(14),
          decoration: const BoxDecoration(color: Brand.orangeSoft, shape: BoxShape.circle),
          child: const Icon(Icons.notifications_active_rounded, color: Brand.orange, size: 30),
        ),
        title: Text(tr('Turn on notifications?'),
            textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
        content: Text(
          tr('Get a pop-up when there’s a new app version, an announcement, or an important account alert.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Brand.textMuted, height: 1.45),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: TextButton.styleFrom(foregroundColor: Brand.textMuted),
            child: Text(tr('Not now')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(minimumSize: const Size(120, 44)),
            child: Text(tr('Turn on')),
          ),
        ],
      ),
    );
    if (yes == true) {
      await center.requestPermission();
    } else {
      await center.markPermissionAsked();
    }
  }

  // The bottom bar has an empty slot in the middle (index 2) for the New order button.
  static const _newOrderSlot = 2;
  int get _barIndex => _index < _newOrderSlot ? _index : _index + 1;

  void _onBarTap(int i) {
    if (i == _newOrderSlot) return _newOrder();
    _select(i < _newOrderSlot ? i : i - 1);
  }

  void _openSettings() =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(user: widget.initialUser)));

  void _newOrder() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OrderFormScreen()));

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return PopScope(
      // Back button on the other tabs returns to Dashboard instead of closing the app.
      canPop: _index == _dashboard,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(_dashboard);
      },
      child: Scaffold(
        body: IndexedStack(
          index: _index,
          children: [
            DashboardScreen(
              initialUser: widget.initialUser,
              onOpenLedger: _openParties,
              onOpenOrders: () => _select(_ledger),
              onOpenSettings: _openSettings,
            ),
            const LedgerScreen(),
            PartiesScreen(section: _section),
            PendingScreen(key: ValueKey('pending-$_pendingVisits'), user: widget.initialUser),
          ],
        ),
        // Big orange New order button, sitting on the middle of the bottom bar.
        floatingActionButton: keyboardOpen ? null : _NewOrderButton(onPressed: _newOrder),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
        bottomNavigationBar: DecoratedBox(
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: Brand.border))),
          child: NavigationBar(
            selectedIndex: _barIndex,
            onDestinationSelected: _onBarTap,
            destinations: [
              NavigationDestination(
                  icon: Icon(Icons.space_dashboard_outlined),
                  selectedIcon: Icon(Icons.space_dashboard_rounded),
                  label: tr('Dashboard')),
              NavigationDestination(
                  icon: Icon(Icons.menu_book_outlined), selectedIcon: Icon(Icons.menu_book_rounded), label: tr('Ledger')),
              // Space under the New order button (tapping its label also opens a new order).
              NavigationDestination(icon: const SizedBox(width: 24, height: 24), label: tr('New order')),
              NavigationDestination(
                  icon: Icon(Icons.groups_outlined), selectedIcon: Icon(Icons.groups_rounded), label: tr('Contacts')),
              NavigationDestination(
                  icon: Icon(Icons.pending_actions_outlined),
                  selectedIcon: Icon(Icons.pending_actions_rounded),
                  label: tr('Pending')),
            ],
          ),
        ),
      ),
    );
  }
}

class _NewOrderButton extends StatelessWidget {
  final VoidCallback onPressed;
  const _NewOrderButton({required this.onPressed});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tr('New order'),
        child: Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Brand.orange,
            border: Border.all(color: Colors.white, width: 4),
            boxShadow: [BoxShadow(color: Brand.orange.withValues(alpha: 0.35), blurRadius: 14, offset: const Offset(0, 5))],
          ),
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: const Icon(Icons.add_rounded, color: Colors.white, size: 32),
            ),
          ),
        ),
      );
}
