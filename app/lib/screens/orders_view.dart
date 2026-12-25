import 'package:flutter/material.dart';

import '../api.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';
import 'order_detail_screen.dart';
import '../i18n.dart';

/// Ledger → Orders: date filter, profit & loss totals, and the order list.
class OrdersView extends StatefulWidget {
  const OrdersView({super.key});

  @override
  State<OrdersView> createState() => _OrdersViewState();
}

class _OrdersViewState extends State<OrdersView> {
  final _store = OrdersStore.instance;
  final _search = TextEditingController();
  DateFilter _filter = DateFilter.preset(DatePreset.thisMonth);
  List<Order>? _items;
  OrderTotals _totals = const OrderTotals();
  String? _error;
  int _seenRevision = -1;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStoreChanged);
    _load();
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _search.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (_store.revision != _seenRevision) _load();
  }

  Future<void> _load() async {
    final req = ++_requestId; // ignore responses from older filters
    _seenRevision = _store.revision;
    setState(() => _error = null);
    try {
      final r = await _store.list(filter: _filter, query: _search.text);
      if (!mounted || req != _requestId) return;
      setState(() {
        _items = r.items;
        _totals = r.totals;
      });
    } on ApiException catch (e) {
      if (mounted && req == _requestId) setState(() => _error = tr(e.message));
    }
  }

  Future<void> _choose(DatePreset p) async {
    if (p == DatePreset.custom) {
      final now = DateTime.now();
      final r = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: DateTime(now.year + 1, 12, 31),
        initialDateRange: _filter.from == null ? null : DateTimeRange(start: _filter.from!, end: _filter.to!),
        helpText: tr('Choose dates'),
      );
      if (r == null) return;
      setState(() => _filter = DateFilter.custom(r));
    } else {
      setState(() => _filter = DateFilter.preset(p));
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: _load,
        child: CustomScrollView(slivers: [
          // ---------- Date filter ----------
          SliverToBoxAdapter(
            child: SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  for (final p in DatePreset.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        avatar: p == DatePreset.custom
                            ? Icon(Icons.date_range_rounded,
                                size: 18, color: _filter.preset == p ? Colors.white : Brand.navy)
                            : null,
                        label: Text(p == DatePreset.custom && _filter.preset == p ? _filter.label : DateFilter.labels[p]!),
                        selected: _filter.preset == p,
                        onSelected: (_) => _choose(p),
                        selectedColor: Brand.navy,
                        backgroundColor: Colors.white,
                        side: BorderSide(color: _filter.preset == p ? Brand.navy : Brand.border),
                        labelStyle: TextStyle(
                          fontFamily: Brand.font,
                          fontWeight: FontWeight.w700,
                          color: _filter.preset == p ? Colors.white : Brand.navy,
                        ),
                        showCheckmark: false,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // ---------- Totals ----------
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: PnlCard(totals: _totals, title: _filter.rangeText, loading: items == null && _error == null),
            ),
          ),
          // ---------- Search ----------
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: TextField(
                controller: _search,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _load(),
                onChanged: (v) {
                  if (v.isEmpty) _load();
                  setState(() {});
                },
                decoration: InputDecoration(
                  hintText: tr('Search party, vehicle, driver or #no.'),
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _search.clear();
                            _load();
                          },
                        ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ),
          // ---------- List ----------
          if (_error != null && items == null)
            SliverPadding(
              padding: const EdgeInsets.all(20),
              sliver: SliverList.list(children: [
                ErrorBanner(_error!),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: _load, child: Text(tr('Try again'))),
              ]),
            )
          else if (items == null)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator(color: Brand.orange)),
            )
          else if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 100),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(color: Brand.orange.withValues(alpha: 0.08), shape: BoxShape.circle),
                    child: const Icon(Icons.receipt_long_rounded, size: 44, color: Brand.orange),
                  ),
                  const SizedBox(height: 16),
                  Text(_search.text.isEmpty ? tr('No orders in this period') : tr('No matching orders'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Brand.navy, fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(tr('Create an order to start tracking deliveries and profit.'),
                      textAlign: TextAlign.center, style: TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500)),
                ]),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
              sliver: SliverList.separated(
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) => OrderCard(order: items[i]),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Navy card with net profit/loss and the main figures for a period.
class PnlCard extends StatelessWidget {
  final OrderTotals totals;
  final String title;
  final bool loading;
  const PnlCard({super.key, required this.totals, required this.title, this.loading = false});

  @override
  Widget build(BuildContext context) {
    final t = totals;
    final loss = t.profit < 0;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(title,
                style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          if (loading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Brand.orange)),
        ]),
        const SizedBox(height: 6),
        Text(loss ? tr('Net loss') : tr('Net profit'),
            style: TextStyle(color: loss ? const Color(0xFFFF8A80) : const Color(0xFF6EE7A8), fontWeight: FontWeight.w700)),
        Text(rupee(t.profit.abs()),
            style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
        const SizedBox(height: 14),
        Row(children: [
          _Fig(label: tr('Income'), value: rupee(t.income)),
          _Fig(label: tr('Expenses'), value: rupee(t.expenses)),
          _Fig(label: tr('Orders'), value: '${t.orders}'),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _Fig(label: tr('Profit'), value: rupee(t.grossProfit), color: const Color(0xFF6EE7A8)),
          _Fig(label: tr('Loss'), value: rupee(t.grossLoss), color: const Color(0xFFFF8A80)),
          _Fig(label: tr('Yarn'), value: kg(t.weightKg)),
        ]),
      ]),
    );
  }
}

class _Fig extends StatelessWidget {
  final String label, value;
  final Color? color;
  const _Fig({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(color: Color(0xFF8E9AB5), fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: TextStyle(color: color ?? Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
          ),
        ]),
      );
}

/// One order in a list.
class OrderCard extends StatelessWidget {
  final Order order;
  const OrderCard({super.key, required this.order});

  @override
  Widget build(BuildContext context) {
    final o = order;
    final cancelled = o.status == OrderStatus.cancelled;
    final amountColor = cancelled ? Brand.textMuted : (o.isLoss ? Brand.error : Brand.success);
    final drops = o.drops;
    final billNos = drops.map((d) => d.billNo).whereType<String>().join(', ');
    final challans = drops.map((d) => d.challanNo).whereType<String>().join(', ');
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: Brand.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderDetailScreen(order: o))),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(o.number, style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(prettyDate(o.orderDate),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _Chip(text: o.status.label, color: o.status.color, icon: o.status.icon),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: o.supplierName),
                    const WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(Icons.arrow_forward_rounded, size: 16, color: Brand.orange),
                      ),
                    ),
                    TextSpan(text: o.partyNames),
                  ]),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
            ]),
            // Yarn the party pays the mill (one-way): right after Mill → Party.
            if (o.hasYarnPayment) ...[
              const SizedBox(height: 8),
              YarnPaymentLine(order: o),
            ],
            const SizedBox(height: 6),
            if (o.dropsText != null) ...[
              Row(children: [
                const Icon(Icons.location_on_rounded, size: 15, color: Brand.orange),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(o.dropsText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.navy, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ]),
              const SizedBox(height: 4),
            ],
            if (billNos.isNotEmpty || challans.isNotEmpty) ...[
              Row(children: [
                const Icon(Icons.tag_rounded, size: 15, color: Brand.textMuted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                      [
                        if (billNos.isNotEmpty) '${tr('Bill no.')} $billNos',
                        if (challans.isNotEmpty) '${tr('Challan no.')} $challans',
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ]),
              const SizedBox(height: 4),
            ],
            Row(children: [
              const Icon(Icons.local_shipping_outlined, size: 15, color: Brand.textMuted),
              const SizedBox(width: 4),
              Expanded(
                child: Text('${o.vehicleNumber} · ${o.driverName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Brand.textMuted, fontSize: 13, fontWeight: FontWeight.w500)),
              ),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              _Chip(text: o.mode.label, color: o.mode == OrderMode.twoWay ? Brand.orange : Brand.navy, icon: o.mode.icon),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  // "10 × 50 kg": short, and reads the same in both languages.
                  o.bundles != null && o.kgPerBundle != null ? '${o.bundles} × ${kg(o.kgPerBundle!)}' : kg(o.yarnWeightKg),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Brand.navy, fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(
                      text: cancelled ? tr('Not counted') : (o.isLoss ? tr('Loss ') : tr('Profit ')),
                      style: TextStyle(color: amountColor, fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                    if (!cancelled)
                      TextSpan(
                        text: rupee(o.profit.abs()),
                        style: TextStyle(color: amountColor, fontSize: 17, fontWeight: FontWeight.w800),
                      ),
                  ])),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String text;
  final Color color;
  final IconData icon;
  const _Chip({required this.text, required this.color, required this.icon});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(99)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800)),
        ]),
      );
}

/// "Yarn to mill ₹1,20,000  [Pending]" — what the party owes the mill directly.
class YarnPaymentLine extends StatelessWidget {
  final Order order;
  const YarnPaymentLine({super.key, required this.order});

  @override
  Widget build(BuildContext context) {
    final o = order;
    final color = o.yarnPaid ? Brand.success : Brand.orange;
    final yarnDrops = o.drops.where((d) => d.hasYarnPayment).toList();
    final paidDrops = yarnDrops.where((d) => d.yarnPaid).length;
    // Several parties, some paid: "1/2 paid"; one party paid in part: "Part paid".
    final partial = !o.yarnPaid && paidDrops > 0;
    final partPaid = !o.yarnPaid && !partial && o.yarnPaidSoFar > 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(Icons.inventory_2_outlined, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            o.yarnDue <= 0
                ? tr('Yarn to mill (price not entered)')
                : !o.yarnPaid && o.yarnPaidSoFar > 0
                    ? tr('Yarn to mill: {balance} of {amount} due', {'balance': rupee(o.yarnBalance), 'amount': rupee(o.yarnDue)})
                    : tr('Yarn to mill {amount}', {'amount': rupee(o.yarnDue)}),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Brand.navy, fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(width: 8),
        _Chip(
          text: o.yarnPaid
              ? tr('Paid')
              : partial
                  ? tr('{n}/{total} paid', {'n': paidDrops, 'total': yarnDrops.length})
                  : partPaid
                      ? tr('Part paid')
                      : tr('Pending'),
          color: color,
          icon: o.yarnPaid ? Icons.check_circle_rounded : Icons.schedule_rounded,
        ),
      ]),
    );
  }
}
