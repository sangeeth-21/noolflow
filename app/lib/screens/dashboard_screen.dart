import 'package:flutter/material.dart';

import '../accounts.dart';
import '../api.dart';
import '../ledger.dart';
import '../notifications.dart';
import '../orders.dart';
import '../theme.dart';
import '../update_ui.dart';
import '../updater.dart';
import '../widgets.dart';
import 'entry_form_screen.dart';
import 'notifications_screen.dart';
import 'fuel_screen.dart';
import 'order_form_screen.dart';
import 'orders_view.dart';
import '../i18n.dart';

class DashboardScreen extends StatefulWidget {
  final User initialUser;

  /// Open a Directory section in the Ledger tab.
  final ValueChanged<LedgerKind>? onOpenLedger;

  /// Open Ledger → Orders.
  final VoidCallback? onOpenOrders;

  /// Switch to the Settings tab.
  final VoidCallback? onOpenSettings;

  const DashboardScreen({
    super.key,
    required this.initialUser,
    this.onOpenLedger,
    this.onOpenOrders,
    this.onOpenSettings,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late User _user = widget.initialUser;
  final _store = LedgerStore.instance;
  final _orders = OrdersStore.instance;
  List<Order>? _recent;
  int _seenRevision = -1;
  String _period = 'month'; // balance section: today | month | all

  @override
  void initState() {
    super.initState();
    _orders.addListener(_onOrdersChanged);
    _refresh();
    UpdateController.instance.autoCheck();
  }

  @override
  void dispose() {
    _orders.removeListener(_onOrdersChanged);
    super.dispose();
  }

  void _onOrdersChanged() {
    if (_orders.revision != _seenRevision) _loadRecent();
  }

  Future<void> _loadRecent() async {
    _seenRevision = _orders.revision;
    try {
      final r = await _orders.list(limit: 3);
      if (mounted) setState(() => _recent = r.items);
    } catch (_) {
      if (mounted) setState(() => _recent ??= []);
    }
  }

  Future<void> _refresh() async {
    final summary = _store.loadSummary();
    AccountsStore.instance.loadBalances();
    final recent = _loadRecent();
    User? fresh;
    try {
      fresh = await ApiClient.instance.me();
    } catch (_) {}
    await Future.wait([summary, recent]);
    if (mounted && fresh != null) setState(() => _user = fresh!);
  }

  void _add(LedgerKind k) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => EntryFormScreen(kind: k)));

  void _newOrder() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const OrderFormScreen()));

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return tr('Good morning');
    if (h < 17) return tr('Good afternoon');
    return tr('Good evening');
  }

  Widget _heading(String text, {String? action, VoidCallback? onAction}) => Padding(
    padding: const EdgeInsets.only(top: 26, bottom: 10),
    child: Row(
      children: [
        Expanded(child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
        if (action != null)
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 32)),
            child: Text(action),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        automaticallyImplyLeading: false,
        title: const BrandLockup(),
        actions: [
          const LanguageButton(),
          ListenableBuilder(
            listenable: NotificationCenter.instance,
            builder: (context, _) {
              final unread = NotificationCenter.instance.unread;
              return IconButton(
                tooltip: tr('Notifications'),
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
                icon: Badge(
                  isLabelVisible: unread > 0,
                  backgroundColor: Brand.orange,
                  label: Text(unread > 9 ? '9+' : '$unread', style: const TextStyle(fontWeight: FontWeight.w700)),
                  child: const Icon(Icons.notifications_none_rounded, color: Brand.navy),
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(right: 16, left: 4),
            child: GestureDetector(
              onTap: widget.onOpenSettings,
              child: CircleAvatar(
                radius: 18,
                backgroundColor: Brand.navy,
                child: Text(
                  _user.initials,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: () async {
          await _refresh();
          await UpdateController.instance.check(silent: true);
        },
        child: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            final s = _store.summary;
            final month = _store.pnl['month'];
            final recent = _recent;
            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                const UpdateBanner(),
                _WelcomeCard(greeting: _greeting, name: _user.name, month: month),
                const SizedBox(height: 14),
                SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _newOrder,
                          icon: const Icon(Icons.add_circle_outline_rounded),
                          label: Text(tr('New order'), maxLines: 1, overflow: TextOverflow.ellipsis),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(56),
                            textStyle: const TextStyle(
                              fontFamily: Brand.font,
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () =>
                            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FuelScreen())),
                        icon: Icon(Icons.local_gas_station_rounded, color: LedgerKind.bunk.color),
                        label: Text(tr('Fuel')),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 56),
                          foregroundColor: Brand.navy,
                          side: const BorderSide(color: Brand.border),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          textStyle: const TextStyle(
                            fontFamily: Brand.font,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // ---------- Recent orders ----------
                _heading(tr('Recent orders'), action: tr('View all'), onAction: widget.onOpenOrders),
                if (recent == null)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: CircularProgressIndicator(color: Brand.orange)),
                  )
                else if (recent.isEmpty)
                  AppCard(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      children: [
                        const Icon(Icons.receipt_long_rounded, color: Brand.orange),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            tr('No orders yet. Tap “New order” to create your first one.'),
                            style: TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500, height: 1.35),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  for (final o in recent)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: OrderCard(order: o),
                    ),

                // ---------- Directory ----------
                _heading(tr('Directory')),
                // Two per row; an odd last tile takes the full width.
                LayoutBuilder(
                  builder: (context, box) {
                    const gap = 10.0;
                    final half = (box.maxWidth - gap) / 2;
                    final kinds = LedgerKind.values;
                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        for (var i = 0; i < kinds.length; i++)
                          SizedBox(
                            width: kinds.length.isOdd && i == kinds.length - 1 ? box.maxWidth : half,
                            height: 68,
                            child: _DirTile(
                              kind: kinds[i],
                              count: s?.count(kinds[i]),
                              onTap: () => widget.onOpenLedger?.call(kinds[i]),
                              onAdd: () => _add(kinds[i]),
                            ),
                          ),
                      ],
                    );
                  },
                ),
                if (s != null && s.unassignedVehicles > 0) ...[
                  const SizedBox(height: 10),
                  Material(
                    color: Brand.orangeSoft,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => widget.onOpenLedger?.call(LedgerKind.vehicle),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            const Icon(Icons.info_outline_rounded, color: Brand.orange),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                s.unassignedVehicles == 1
                                    ? tr('1 vehicle has no driver assigned')
                                    : tr('{n} vehicles have no driver assigned', {'n': s.unassignedVehicles}),
                                style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded, color: Brand.navy),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],

                // ---------- Outstanding (who owes what) ----------
                _heading(tr('Outstanding')),
                ListenableBuilder(
                  listenable: AccountsStore.instance,
                  builder: (context, _) {
                    final a = AccountsStore.instance;
                    return Column(
                      children: [
                        Row(
                          children: [
                            _Outstanding(
                              label: tr('To receive'),
                              // Includes commission suppliers owe you.
                              sub: a.toReceiveSuppliers > 0 ? tr('Parties + commission') : tr('Parties'),
                              value: a.toReceive + a.toReceiveSuppliers,
                              color: Brand.success,
                              onTap: () => widget.onOpenLedger?.call(LedgerKind.customer),
                            ),
                            const SizedBox(width: 10),
                            _Outstanding(
                              label: tr('To pay'),
                              sub: tr('Mills'),
                              value: a.toPaySuppliers,
                              color: Brand.orange,
                              onTap: () => widget.onOpenLedger?.call(LedgerKind.supplier),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            _Outstanding(
                              label: tr('To pay'),
                              sub: tr('Drivers'),
                              value: a.toPayDrivers,
                              color: Brand.orange,
                              onTap: () => widget.onOpenLedger?.call(LedgerKind.driver),
                            ),
                            const SizedBox(width: 10),
                            _Outstanding(
                              label: tr('To pay'),
                              sub: tr('Petrol bunks'),
                              value: a.toPayBunks,
                              color: Brand.orange,
                              onTap: () => widget.onOpenLedger?.call(LedgerKind.bunk),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),

                // ---------- Balance (profit & loss) ----------
                _heading(tr('Balance')),
                _PeriodSwitch(value: _period, onChanged: (v) => setState(() => _period = v)),
                const SizedBox(height: 12),
                _BalanceCard(totals: _store.pnl[_period], onViewAll: widget.onOpenOrders),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _WelcomeCard extends StatelessWidget {
  final String greeting;
  final String name;
  final OrderTotals? month;
  const _WelcomeCard({required this.greeting, required this.name, required this.month});

  @override
  Widget build(BuildContext context) {
    final m = month;
    final loss = (m?.profit ?? 0) < 0;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
      child: Stack(
        children: [
          const Positioned(right: -30, bottom: -30, child: Opacity(opacity: 0.18, child: BrandLogo(size: 150))),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$greeting,',
                  style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 15, fontWeight: FontWeight.w500),
                ),
                // Full business name, on up to two lines (e.g. "Kulavizhaku Amman Transport").
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  loss ? tr('Loss this month') : tr('Profit this month'),
                  style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    m == null ? '–' : rupee(m.profit.abs()),
                    style: TextStyle(
                      color: loss ? const Color(0xFFFF8A80) : Brand.orange,
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _HeroStat(value: m == null ? '–' : '${m.orders}', label: tr('Orders'), color: Colors.white),
                    const SizedBox(width: 28),
                    _HeroStat(value: m == null ? '–' : kg(m.weightKg), label: tr('Yarn moved'), color: Colors.white),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroStat extends StatelessWidget {
  final String value, label;
  final Color color;
  const _HeroStat({required this.value, required this.label, this.color = Brand.orange});

  @override
  Widget build(BuildContext context) => Flexible(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w800),
          ),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );
}

class _DirTile extends StatelessWidget {
  final LedgerKind kind;
  final int? count;
  final VoidCallback onTap, onAdd;
  const _DirTile({required this.kind, required this.count, required this.onTap, required this.onAdd});

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: Brand.border),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      onLongPress: onAdd,
      child: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: kind.color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(kind.icon, color: kind.color, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    count == null ? '–' : '$count',
                    style: const TextStyle(color: Brand.navy, fontSize: 19, fontWeight: FontWeight.w800, height: 1.1),
                  ),
                  Text(
                    kind.plural,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: tr('Add {kind}', {'kind': kind.singular.toLowerCase()}),
              onPressed: onAdd,
              icon: const Icon(Icons.add_circle_rounded, color: Brand.orange, size: 24),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PeriodSwitch extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;
  const _PeriodSwitch({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(14)),
    child: Row(
      children: [
        for (final (k, label) in [('today', tr('Today')), ('month', tr('This month')), ('all', tr('All time'))])
          Expanded(
            child: Material(
              color: value == k ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
              elevation: value == k ? 1 : 0,
              child: InkWell(
                borderRadius: BorderRadius.circular(11),
                onTap: () => onChanged(k),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Center(
                    child: Text(
                      label,
                      style: TextStyle(color: value == k ? Brand.navy : Brand.textMuted, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _BalanceCard extends StatelessWidget {
  final OrderTotals? totals;
  final VoidCallback? onViewAll;
  const _BalanceCard({required this.totals, this.onViewAll});

  @override
  Widget build(BuildContext context) {
    final t = totals;
    if (t == null) {
      return const AppCard(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator(color: Brand.orange)),
      );
    }
    final loss = t.profit < 0;
    Widget line(String label, double v, {Color? color, bool bold = false, bool negative = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: bold ? Brand.navy : Brand.textMuted,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          Text(
            negative && v > 0 ? '−${rupee(v)}' : rupee(v),
            style: TextStyle(color: color ?? Brand.navy, fontWeight: bold ? FontWeight.w800 : FontWeight.w700),
          ),
        ],
      ),
    );

    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _Pill(
                  label: tr('Profit'),
                  value: rupee(t.grossProfit),
                  color: Brand.success,
                  icon: Icons.trending_up_rounded,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _Pill(
                  label: tr('Loss'),
                  value: rupee(t.grossLoss),
                  color: Brand.error,
                  icon: Icons.trending_down_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          line(tr('Transport charges'), t.transportCharge),
          line(tr('Yarn profit'), t.yarnProfit),
          if (t.commissionEarned > 0) line(tr('Commission earned'), t.commissionEarned),
          line(
            t.salaryDays > 0 ? tr('Driver salaries ({n} day(s))', {'n': t.salaryDays}) : tr('Driver salaries'),
            t.driverSalary,
            negative: true,
            color: Brand.error,
          ),
          if (t.loadingCharge > 0) line(tr('Loading charges'), t.loadingCharge, negative: true, color: Brand.error),
          if (t.dieselCharge + t.fuel > 0)
            line(
              t.fuelLitres > 0 ? '${tr('Fuel')} (${litresText(t.fuelLitres)})' : tr('Fuel'),
              t.dieselCharge + t.fuel,
              negative: true,
              color: Brand.error,
            ),
          if (t.otherExpenses > 0) line(tr('Other expenses'), t.otherExpenses, negative: true, color: Brand.error),
          if (t.commissionPaid > 0) line(tr('Commission paid'), t.commissionPaid, negative: true, color: Brand.error),
          const Divider(color: Brand.border),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    loss ? tr('Net loss') : tr('Net profit'),
                    style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                ),
                Text(
                  rupee(t.profit.abs()),
                  style: TextStyle(
                    color: loss ? Brand.error : Brand.success,
                    fontWeight: FontWeight.w800,
                    fontSize: 20,
                  ),
                ),
              ],
            ),
          ),
          Text(
            [
              tr('{n} order(s)', {'n': t.orders}),
              tr('{kg} yarn', {'kg': kg(t.weightKg)}),
              if (t.lossOrders > 0) tr('{n} at a loss', {'n': t.lossOrders}),
              if (t.cancelled > 0) tr('{n} cancelled', {'n': t.cancelled}),
              if (t.taxCollected > 0) tr('tax collected {tax}', {'tax': rupee(t.taxCollected)}),
            ].join(' · '),
            style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
          TextButton(onPressed: onViewAll, child: Text(tr('Open ledger'))),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String label, value;
  final Color color;
  final IconData icon;
  const _Pill({required this.label, required this.value, required this.color, required this.icon});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
    child: Row(
      children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Outstanding extends StatelessWidget {
  final String label, sub;
  final double value;
  final Color color;
  final VoidCallback onTap;
  const _Outstanding({
    required this.label,
    required this.sub,
    required this.value,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Expanded(
    child: Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Brand.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  rupee(value < 0 ? 0 : value),
                  style: const TextStyle(color: Brand.navy, fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
