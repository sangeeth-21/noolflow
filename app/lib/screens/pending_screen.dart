import 'package:flutter/material.dart';

import '../accounts.dart';
import '../api.dart';
import '../bill.dart';
import '../i18n.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';
import 'challan_sheet.dart';
import 'order_detail_screen.dart';
import 'party_ledger_screen.dart';
import 'yarn_payment_sheet.dart';

enum _Tab { vehicles, parties, mills }

/// Pending tab: what still needs doing.
/// - Vehicles: live trip status of every vehicle, updated right here.
/// - Parties: payments the parties still owe you.
/// - Mills: yarn the parties still owe the mills (one-way), and your mill balances.
class PendingScreen extends StatefulWidget {
  /// The signed-in user: their name and number head the WhatsApp bill.
  final User user;
  const PendingScreen({super.key, required this.user});

  @override
  State<PendingScreen> createState() => _PendingScreenState();
}

class _PendingScreenState extends State<PendingScreen> {
  _Tab _tab = _Tab.vehicles;
  List<Order>? _active; // in transit first, then waiting to start
  List<Order>? _yarn; // one-way orders whose yarn payment is still pending
  String? _error;
  final Set<String> _busy = {};
  late int _seenRevision = OrdersStore.instance.revision;

  @override
  void initState() {
    super.initState();
    OrdersStore.instance.addListener(_onOrdersChanged);
    _load();
  }

  @override
  void dispose() {
    OrdersStore.instance.removeListener(_onOrdersChanged);
    super.dispose();
  }

  void _onOrdersChanged() {
    if (OrdersStore.instance.revision == _seenRevision) return;
    _seenRevision = OrdersStore.instance.revision;
    _load();
  }

  Future<void> _load() async {
    final orders = OrdersStore.instance;
    final ledger = LedgerStore.instance;
    try {
      final r = await Future.wait([
        orders.list(status: OrderStatus.inTransit),
        orders.list(status: OrderStatus.pending),
        orders.list(yarnPaid: false),
        AccountsStore.instance.loadBalances().then((_) => null),
        ledger.load(LedgerKind.customer).then((_) => null),
        ledger.load(LedgerKind.supplier).then((_) => null),
        ledger.load(LedgerKind.vehicle).then((_) => null),
      ]);
      List<Order> items(int i) => (r[i] as ({List<Order> items, OrderTotals totals})).items;
      if (!mounted) return;
      setState(() {
        _active = [...items(0), ...items(1)];
        _yarn = items(2);
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = tr(e.message));
    }
  }

  Future<void> _setStatus(Order o, OrderStatus s) async {
    if (s == o.status || _busy.contains(o.id)) return;
    // Delivered: ask for the delivery challan no. of each party first.
    final challans = s == OrderStatus.delivered ? await askChallans(context, o) : null;
    if (s == OrderStatus.delivered && challans == null) return;
    if (!mounted) return;
    setState(() => _busy.add(o.id));
    try {
      await OrdersStore.instance.setStatus(o, s, challans: challans); // the list reloads through the store listener
      if (mounted) showSnack(context, tr('Order {no}: {status}', {'no': o.number, 'status': s.label}));
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    } finally {
      if (mounted) setState(() => _busy.remove(o.id));
    }
  }

  /// Full or partial payment, with date, method and note (the list reloads through the store listener).
  Future<void> _payYarn(Order o, OrderDrop d) async {
    if (d.id == null) return _openOrder(o);
    final updated = await recordYarnPayment(context, o, d);
    if (updated == null || !mounted) return;
    final nd = updated.drops.firstWhere((x) => x.id == d.id, orElse: () => d);
    showSnack(
        context,
        nd.yarnPaid
            ? tr('Yarn payment of {no} paid in full', {'no': o.number})
            : tr('Payment saved · balance {amount}', {'amount': rupee(nd.yarnBalance)}));
  }

  void _openOrder(Order o) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderDetailScreen(order: o)));

  void _openLedger(LedgerEntry e) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => PartyLedgerScreen(entry: e)));

  /// Builds the bill from the open part of their account and opens WhatsApp
  /// on their number with it typed in.
  Future<void> _sendBill(LedgerEntry e) async {
    if (_busy.contains(e.id)) return;
    setState(() => _busy.add(e.id));
    try {
      final st = await AccountsStore.instance.statement(e.kind, e.id, DateFilter.preset(DatePreset.all));
      final opened = await openWhatsApp(e.phone, buildBill(st: st, from: widget.user));
      if (!opened && mounted) showSnack(context, tr('Couldn’t open WhatsApp'));
    } on ApiException catch (err) {
      if (mounted) showSnack(context, tr(err.message));
    } catch (_) {
      if (mounted) showSnack(context, tr('Couldn’t open WhatsApp'));
    } finally {
      if (mounted) setState(() => _busy.remove(e.id));
    }
  }

  /// Entries of [k] whose balance passes [keep], largest first.
  List<(LedgerEntry, double)> _dues(LedgerKind k, bool Function(double) keep) {
    final list = LedgerStore.instance.list(k) ?? const [];
    final out = [
      for (final e in list)
        if (keep(AccountsStore.instance.balanceOf(k, e.id) ?? 0)) (e, AccountsStore.instance.balanceOf(k, e.id)!),
    ];
    out.sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Pending')), automaticallyImplyLeading: false),
      body: ListenableBuilder(
        listenable: Listenable.merge([AccountsStore.instance, LedgerStore.instance]),
        builder: (context, _) {
          final parties = _dues(LedgerKind.customer, (b) => b > 0.005);
          final mills = _dues(LedgerKind.supplier, (b) => b.abs() > 0.005);
          final counts = {
            _Tab.vehicles: _active?.length,
            _Tab.parties: parties.length,
            _Tab.mills: _yarn == null
                ? null
                : _yarn!.expand((o) => o.drops).where((d) => d.hasYarnPayment && !d.yarnPaid).length +
                      mills.where((m) => m.$2 > 0).length,
          };
          return Column(
            children: [
              // Three equal tabs, so all fit on a narrow phone.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: SizedBox(
                  height: 46,
                  child: Row(
                    children: [
                      for (final t in _Tab.values) ...[
                        if (t != _Tab.vehicles) const SizedBox(width: 8),
                        Expanded(
                          child: _TabPill(
                            label: _tabLabel(t),
                            icon: _tabIcon(t),
                            count: counts[t],
                            selected: t == _tab,
                            onTap: () => setState(() => _tab = t),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  color: Brand.orange,
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
                    children: [
                      if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 12)],
                      if (_active == null && _error == null)
                        const Padding(
                          padding: EdgeInsets.only(top: 80),
                          child: Center(child: CircularProgressIndicator(color: Brand.orange)),
                        )
                      else if (_active != null)
                        ...switch (_tab) {
                          _Tab.vehicles => _vehicles(),
                          _Tab.parties => _parties(parties),
                          _Tab.mills => _mills(mills),
                        },
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _tabLabel(_Tab t) => switch (t) {
    _Tab.vehicles => tr('Vehicles'),
    _Tab.parties => tr('Parties'),
    _Tab.mills => tr('Mills'),
  };

  IconData _tabIcon(_Tab t) => switch (t) {
    _Tab.vehicles => LedgerKind.vehicle.icon,
    _Tab.parties => LedgerKind.customer.icon,
    _Tab.mills => LedgerKind.supplier.icon,
  };

  // ---------------------------------------------------------------- Vehicles

  List<Widget> _vehicles() {
    final active = _active!;
    final onRoad = active.where((o) => o.status == OrderStatus.inTransit).length;
    final waiting = active.length - onRoad;
    final busyVehicles = active.map((o) => o.vehicleId).whereType<String>().toSet();
    final free = (LedgerStore.instance.list(LedgerKind.vehicle) ?? const <LedgerEntry>[])
        .where((v) => !busyVehicles.contains(v.id))
        .toList();
    return [
      Row(
        children: [
          Expanded(
            child: _Stat(label: tr('On the road'), value: '$onRoad', color: OrderStatus.inTransit.color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Stat(label: tr('Waiting'), value: '$waiting', color: OrderStatus.pending.color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Stat(label: tr('Free'), value: '${free.length}', color: Brand.success),
          ),
        ],
      ),
      SectionLabel(tr('Trips not delivered')),
      if (active.isEmpty)
        _Empty(icon: Icons.local_shipping_outlined, text: tr('No vehicle is on a trip right now'))
      else
        for (final o in active)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _TripCard(
              order: o,
              busy: _busy.contains(o.id),
              onOpen: () => _openOrder(o),
              onStatus: (s) => _setStatus(o, s),
            ),
          ),
      if (free.isNotEmpty) ...[
        SectionLabel(tr('Free vehicles')),
        AppCard(
          child: Column(
            children: [
              for (var i = 0; i < free.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: Brand.border),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.local_shipping_rounded, color: Brand.navy),
                  title: Text(
                    free[i].number,
                    style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 14),
                  ),
                  subtitle: Text(
                    free[i].driverName ?? tr('No driver assigned'),
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12.5),
                  ),
                  trailing: _Pill(text: tr('Free'), color: Brand.success),
                ),
              ],
            ],
          ),
        ),
      ],
    ];
  }

  // ---------------------------------------------------------------- Parties

  List<Widget> _parties(List<(LedgerEntry, double)> parties) {
    final total = parties.fold<double>(0, (s, p) => s + p.$2);
    return [
      _TotalCard(
        label: tr('Parties owe you'),
        amount: total,
        note: tr('{n} party(s) with payment pending', {'n': parties.length}),
        color: Brand.orange,
      ),
      SectionLabel(tr('Payment pending')),
      if (parties.isEmpty)
        _Empty(icon: Icons.verified_rounded, text: tr('No payment pending from parties'))
      else
        AppCard(
          child: Column(
            children: [
              for (var i = 0; i < parties.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: Brand.border),
                _DueRow(
                  entry: parties[i].$1,
                  label: balanceLabel(LedgerKind.customer, parties[i].$2),
                  color: Brand.orange,
                  onTap: () => _openLedger(parties[i].$1),
                  onChat: () => _sendBill(parties[i].$1),
                  sending: _busy.contains(parties[i].$1.id),
                ),
              ],
            ],
          ),
        ),
    ];
  }

  // ---------------------------------------------------------------- Mills

  List<Widget> _mills(List<(LedgerEntry, double)> mills) {
    // One card per party whose yarn is not yet paid to the mill.
    final yarn = [
      for (final o in _yarn!)
        for (final d in o.drops)
          if (d.hasYarnPayment && !d.yarnPaid) (o, d),
    ];
    final yarnTotal = yarn.fold<double>(0, (s, x) => s + x.$2.yarnBalance);
    return [
      _TotalCard(
        label: tr('Yarn payment (Party → Mill)'),
        amount: yarnTotal,
        note: tr('{n} payment(s) not yet paid to the mill', {'n': yarn.length}),
        color: Brand.orange,
      ),
      SectionLabel(tr('Yarn payment pending')),
      if (yarn.isEmpty)
        _Empty(icon: Icons.verified_rounded, text: tr('All yarn payments are paid'))
      else
        for (final (o, d) in yarn)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _YarnCard(
              order: o,
              drop: d,
              busy: _busy.contains(d.id ?? o.id),
              onOpen: () => _openOrder(o),
              onPaid: () => _payYarn(o, d),
            ),
          ),
      SectionLabel(tr('Mill balances')),
      if (mills.isEmpty)
        _Empty(icon: Icons.verified_rounded, text: tr('All mill accounts are settled'))
      else
        AppCard(
          child: Column(
            children: [
              for (var i = 0; i < mills.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: Brand.border),
                _DueRow(
                  entry: mills[i].$1,
                  label: balanceLabel(LedgerKind.supplier, mills[i].$2),
                  color: mills[i].$2 > 0 ? Brand.navy : Brand.success,
                  onTap: () => _openLedger(mills[i].$1),
                  onChat: () => _sendBill(mills[i].$1),
                  sending: _busy.contains(mills[i].$1.id),
                ),
              ],
            ],
          ),
        ),
    ];
  }
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

class _TabPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final int? count;
  final bool selected;
  final VoidCallback onTap;
  const _TabPill({
    required this.label,
    required this.icon,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? Brand.navy : Colors.white,
    shape: StadiumBorder(side: BorderSide(color: selected ? Brand.navy : Brand.border)),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: selected ? Colors.white : Brand.navy),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: selected ? Colors.white : Brand.navy,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                if (count != null && count! > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                    decoration: BoxDecoration(color: Brand.orange, borderRadius: BorderRadius.circular(99)),
                    child: Text(
                      '$count',
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Stat({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: color.withValues(alpha: 0.25)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(color: color, fontSize: 22, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Brand.navy, fontSize: 12.5, fontWeight: FontWeight.w700),
        ),
      ],
    ),
  );
}

class _Pill extends StatelessWidget {
  final String text;
  final Color color;
  const _Pill({required this.text, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(99)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          text,
          style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Empty({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
    child: Column(
      children: [
        Icon(icon, color: Brand.success, size: 30),
        const SizedBox(height: 8),
        Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Brand.textMuted, fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );
}

class _TotalCard extends StatelessWidget {
  final String label, note;
  final double amount;
  final Color color;
  const _TotalCard({required this.label, required this.amount, required this.note, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: color, fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            rupee(amount),
            style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          note,
          style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 12.5, fontWeight: FontWeight.w500),
        ),
      ],
    ),
  );
}

/// A vehicle on a trip: vehicle, driver, route and one-tap status buttons.
class _TripCard extends StatelessWidget {
  final Order order;
  final bool busy;
  final VoidCallback onOpen;
  final ValueChanged<OrderStatus> onStatus;
  const _TripCard({required this.order, required this.busy, required this.onOpen, required this.onStatus});

  @override
  Widget build(BuildContext context) {
    final o = order;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Brand.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: o.status.color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.local_shipping_rounded, color: o.status.color, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          o.vehicleNumber,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 15.5),
                        ),
                        Text(
                          o.driverName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${o.number} · ${shortDate(o.orderDate)}',
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: o.supplierName),
                    const WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(Icons.arrow_forward_rounded, size: 15, color: Brand.orange),
                      ),
                    ),
                    TextSpan(text: o.partyNames),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 14),
              ),
              if (o.dropsText != null) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.location_on_rounded, size: 15, color: Brand.orange),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        o.dropsText!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  for (final s in const [OrderStatus.pending, OrderStatus.inTransit, OrderStatus.delivered]) ...[
                    if (s != OrderStatus.pending) const SizedBox(width: 6),
                    Expanded(
                      child: _StatusButton(status: s, selected: o.status == s, onTap: busy ? null : () => onStatus(s)),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusButton extends StatelessWidget {
  final OrderStatus status;
  final bool selected;
  final VoidCallback? onTap;
  const _StatusButton({required this.status, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? status.color : Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: selected ? status.color : Brand.border),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        child: Column(
          children: [
            Icon(status.icon, size: 18, color: selected ? Colors.white : status.color),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                status.label,
                style: TextStyle(
                  color: selected ? Colors.white : Brand.navy,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Yarn a party still owes a mill, with a Mark paid button.
class _YarnCard extends StatelessWidget {
  final Order order;
  final OrderDrop drop;
  final bool busy;
  final VoidCallback onOpen, onPaid;
  const _YarnCard({required this.order, required this.drop, required this.busy, required this.onOpen, required this.onPaid});

  @override
  Widget build(BuildContext context) {
    final o = order;
    final d = drop;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Brand.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: d.customerName),
                          const WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                              padding: EdgeInsets.symmetric(horizontal: 5),
                              child: Icon(Icons.arrow_forward_rounded, size: 14, color: Brand.orange),
                            ),
                          ),
                          TextSpan(text: o.supplierName),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        o.number,
                        shortDate(o.orderDate),
                        kg(d.weightKg),
                        if (d.billNo != null) '${tr('Bill')} ${d.billNo}',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      d.yarnDue > 0 ? rupee(d.yarnBalance) : tr('Price not entered'),
                      style: const TextStyle(color: Brand.orange, fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                    if (d.yarnPartial)
                      Text(
                        tr('Balance · paid {paid} of {due}', {'paid': rupee(d.yarnPaidSoFar), 'due': rupee(d.yarnDue)}),
                        style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
                      )
                    else if (d.yarnTax > 0)
                      Text(
                        tr('incl. GST {tax}', {'tax': rupee(d.yarnTax)}),
                        style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: busy ? null : onPaid,
                style: FilledButton.styleFrom(
                  backgroundColor: Brand.success,
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.add_card_rounded, size: 18),
                label: Text(tr('Pay'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DueRow extends StatelessWidget {
  final LedgerEntry entry;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final VoidCallback onChat;
  final bool sending;
  const _DueRow({
    required this.entry,
    required this.label,
    required this.color,
    required this.onTap,
    required this.onChat,
    this.sending = false,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          CircleAvatar(
            radius: 19,
            backgroundColor: entry.kind.color.withValues(alpha: 0.12),
            child: Text(
              entry.initials,
              style: TextStyle(color: entry.kind.color, fontWeight: FontWeight.w800, fontSize: 13),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 14.5),
                ),
                if (entry.phone != null)
                  Text(
                    formatPhone(entry.phone),
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                const SizedBox(height: 6),
                _Pill(text: label, color: color),
              ],
            ),
          ),
          if (entry.phone != null) ...[
            _RoundAction(
              tooltip: tr('Call'),
              icon: Icons.call_rounded,
              color: Brand.success,
              onTap: () => callNumber(entry.phone),
            ),
            const SizedBox(width: 8),
            _RoundAction(
              tooltip: tr('Send bill on WhatsApp'),
              icon: Icons.chat_rounded,
              color: _whatsAppGreen,
              busy: sending,
              onTap: onChat,
            ),
          ] else
            const Icon(Icons.chevron_right_rounded, color: Brand.textMuted),
        ],
      ),
    ),
  );
}

const _whatsAppGreen = Color(0xFF25D366);

class _RoundAction extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final bool busy;
  const _RoundAction({required this.tooltip, required this.icon, required this.color, required this.onTap, this.busy = false});

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: color.withValues(alpha: 0.12),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: busy ? null : onTap,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: busy
                ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: color))
                : Icon(icon, size: 20, color: color),
          ),
        ),
      ),
    ),
  );
}
