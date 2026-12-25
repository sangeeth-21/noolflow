import 'package:flutter/material.dart';

import '../accounts.dart';
import '../api.dart';
import '../i18n.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';
import 'ledger_screen.dart' show EntryAvatar, showEntrySheet;
import 'fuel_screen.dart';
import 'order_detail_screen.dart';
import 'payment_form_screen.dart';

/// Credit / debit statement of one customer, supplier or driver.
class PartyLedgerScreen extends StatefulWidget {
  final LedgerEntry entry;
  const PartyLedgerScreen({super.key, required this.entry});

  @override
  State<PartyLedgerScreen> createState() => _PartyLedgerScreenState();
}

class _PartyLedgerScreenState extends State<PartyLedgerScreen> {
  final _accounts = AccountsStore.instance;
  DateFilter _filter = DateFilter.preset(DatePreset.all);
  Statement? _st;
  String? _error;
  int _seen = -1;
  int _req = 0;

  LedgerKind get kind => widget.entry.kind;

  /// What is still owed on this account (offered as "Full payment"), if anything.
  double? get _due => (_st?.balance ?? 0) > 0.005 ? _st!.balance : null;

  @override
  void initState() {
    super.initState();
    _accounts.addListener(_onChange);
    _load();
  }

  @override
  void dispose() {
    _accounts.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (_accounts.revision != _seen) _load();
  }

  Future<void> _load() async {
    final req = ++_req;
    _seen = _accounts.revision;
    try {
      final st = await _accounts.statement(kind, widget.entry.id, _filter);
      if (mounted && req == _req) setState(() => (_st = st, _error = null));
    } on ApiException catch (e) {
      if (mounted && req == _req) setState(() => _error = e.message);
    }
  }

  Future<void> _choose(DatePreset p) async {
    if (p == DatePreset.custom) {
      final r = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: DateTime(DateTime.now().year + 1, 12, 31),
        initialDateRange: _filter.from == null ? null : DateTimeRange(start: _filter.from!, end: _filter.to!),
      );
      if (r == null) return;
      setState(() => _filter = DateFilter.custom(r));
    } else {
      setState(() => _filter = DateFilter.preset(p));
    }
    _load();
  }

  void _recordPayment([StatementEntry? existing]) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PaymentFormScreen(
            kind: kind, partyId: widget.entry.id, partyName: widget.entry.title, existing: existing, due: _due),
      ));

  /// Debit / Credit buttons: add a payment or manual adjustment on that side.
  void _newEntry(String side) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PaymentFormScreen(
            kind: kind, partyId: widget.entry.id, partyName: widget.entry.title, side: side,
            due: side == paymentSide(kind) ? _due : null),
      ));

  Future<void> _openOrder(String id) async {
    try {
      final o = await OrdersStore.instance.get(id);
      if (!mounted) return;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => OrderDetailScreen(order: o)));
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    }
  }

  /// One-line title for a statement row, in the app language.
  String _title(StatementEntry e) {
    if (e.raw['type'] == 'commission') return tr('Commission from mill');
    if (e.type == 'salary') return tr('Day salary');
    if (e.type == 'fuel') return tr('Fuel filled');
    if (e.isPayment && e.isAdjustment) return e.side == 'debit' ? tr('Debit entry') : tr('Credit entry');
    if (e.isPayment) return isReceivable(kind) ? tr('Payment received') : tr('Payment made');
    final loading = ((e.meta?['loading'] as num?) ?? 0) > 0;
    return switch (kind) {
      LedgerKind.customer => tr('Order bill'),
      LedgerKind.supplier => tr('Yarn purchase'),
      _ => loading ? tr('Trip salary + loading') : tr('Trip salary'),
    };
  }

  String _detail(StatementEntry e) {
    if (e.isPayment) {
      return [if (!e.isAdjustment) e.method.label, if (e.note != null && e.note!.isNotEmpty) e.note!].join(' · ');
    }
    final m = e.meta;
    if (m == null) return '';
    if (e.type == 'salary') return tr('{n} trip(s) this day', {'n': (m['trips'] as num?) ?? 0});
    if (e.type == 'fuel') {
      final litres = m['litres'] as num?;
      return [
        if ((m['billNo'] as String?)?.isNotEmpty == true) '${tr('Bill')} ${m['billNo']}',
        m['vehicle'],
        if (litres != null) tr('{n} L', {'n': litres}),
        if ((m['note'] as String?)?.isNotEmpty == true) m['note'],
      ].join(' · ');
    }
    final bundles = m['bundles'] as num?;
    final weight = bundles != null
        ? tr('{n} bundle(s) · {kg}', {'n': bundles, 'kg': kg((m['weightKg'] as num?) ?? 0)})
        : kg((m['weightKg'] as num?) ?? 0);
    final where = [m['warehouse'], m['dropArea']].whereType<String>().where((x) => x.isNotEmpty).join(', ');
    final drop = where.isEmpty ? null : '📍 $where';
    final tax = ((m['tax'] as num?) ?? 0) > 0 ? tr('incl. tax {tax}', {'tax': rupee(m['tax'] as num)}) : null;
    final bill = (m['billNo'] as String?)?.isNotEmpty == true ? '${tr('Bill')} ${m['billNo']}' : null;
    final challan = (m['challanNo'] as String?)?.isNotEmpty == true ? '${tr('Challan')} ${m['challanNo']}' : null;
    return switch (kind) {
      LedgerKind.customer => [
          ?bill, ?challan, m['other'], weight, ?drop, m['mode'] == 'two_way' ? tr('Yarn + transport') : tr('Transport only'), ?tax
        ].join(' · '),
      LedgerKind.supplier => [?bill, '$weight → ${m['other']}', ?drop].join(' · '),
      _ => [
          ?bill,
          m['vehicle'],
          ?drop,
          if (((m['loading'] as num?) ?? 0) > 0)
            tr('Salary {s} + Loading {l}', {'s': rupee((m['salary'] as num?) ?? 0), 'l': rupee((m['loading'] as num?) ?? 0)}),
        ].join(' · '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final st = _st;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('{kind} ledger', {'kind': kind.singular})),
        actions: [
          if (widget.entry.phone != null)
            IconButton(
              tooltip: tr('Call'),
              onPressed: () => callNumber(widget.entry.phone),
              icon: const Icon(Icons.call_rounded, color: Brand.success),
            ),
          if (kind == LedgerKind.bunk)
            IconButton(
              tooltip: tr('Add fuel'),
              onPressed: () => openFuelForm(context, bunk: widget.entry),
              icon: Icon(Icons.local_gas_station_rounded, color: kind.color),
            ),
          IconButton(
            tooltip: tr('Details'),
            onPressed: () => showEntrySheet(context, widget.entry, showLedgerButton: false),
            icon: const Icon(Icons.info_outline_rounded),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Brand.border))),
          child: Row(children: [
            Expanded(child: _SideButton(side: 'debit', kind: kind, onTap: () => _newEntry('debit'))),
            const SizedBox(width: 10),
            Expanded(child: _SideButton(side: 'credit', kind: kind, onTap: () => _newEntry('credit'))),
          ]),
        ),
      ),
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: _load,
        child: CustomScrollView(slivers: [
          // ---------- Balance header ----------
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: _BalanceHeader(entry: widget.entry, st: st),
            ),
          ),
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
                        label: Text(p == DatePreset.custom && _filter.preset == p ? _filter.label : DateFilter.labels[p]!),
                        selected: _filter.preset == p,
                        onSelected: (_) => _choose(p),
                        selectedColor: Brand.navy,
                        backgroundColor: Colors.white,
                        side: BorderSide(color: _filter.preset == p ? Brand.navy : Brand.border),
                        labelStyle: TextStyle(
                            fontFamily: Brand.font, fontWeight: FontWeight.w700, color: _filter.preset == p ? Colors.white : Brand.navy),
                        showCheckmark: false,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // ---------- Period totals ----------
          if (st != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: AppCard(
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
                  child: Row(children: [
                    _Total(label: tr('Opening'), value: st.opening),
                    _Total(label: tr('Debit'), value: st.debit, color: Brand.error),
                    _Total(label: tr('Credit'), value: st.credit, color: Brand.success),
                    _Total(label: tr('Closing'), value: st.closing, bold: true),
                  ]),
                ),
              ),
            ),
          // ---------- Entries ----------
          if (_error != null && st == null)
            SliverPadding(
              padding: const EdgeInsets.all(20),
              sliver: SliverList.list(children: [
                ErrorBanner(_error!),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: _load, child: Text(tr('Try again'))),
              ]),
            )
          else if (st == null)
            const SliverFillRemaining(
                hasScrollBody: false, child: Center(child: CircularProgressIndicator(color: Brand.orange)))
          else if (st.entries.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 100),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.menu_book_rounded, size: 48, color: kind.color),
                  const SizedBox(height: 12),
                  Text(tr('No entries in this period'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 17)),
                  const SizedBox(height: 6),
                  Text(tr('Orders and payments for this party will appear here.'),
                      textAlign: TextAlign.center, style: const TextStyle(color: Brand.textMuted)),
                ]),
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 6),
                child: Row(children: [
                  Expanded(
                      child: Text(tr('Entry'),
                          style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w700))),
                  Text(tr('Amount / Balance'),
                      style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w700)),
                ]),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
              sliver: SliverList.separated(
                itemCount: st.entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, i) {
                  final e = st.entries[i];
                  return _EntryRow(
                    entry: e,
                    title: _title(e),
                    detail: _detail(e),
                    onTap: () => e.isPayment
                        ? _recordPayment(e)
                        : e.type == 'fuel' && e.meta?['fuelId'] != null
                            ? openFuelById(context, e.meta!['fuelId'] as String)
                            : (e.orderId != null ? _openOrder(e.orderId!) : null),
                  );
                },
              ),
            ),
          ],
        ]),
      ),
    );
  }
}

class _BalanceHeader extends StatelessWidget {
  final LedgerEntry entry;
  final Statement? st;
  const _BalanceHeader({required this.entry, required this.st});

  @override
  Widget build(BuildContext context) {
    final k = entry.kind;
    final bal = st?.balance;
    final settled = bal != null && bal.abs() < 0.005;
    final owing = bal != null && bal > 0;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          EntryAvatar(entry: entry, size: 46),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
              Text(formatPhone(entry.phone),
                  style: const TextStyle(color: Color(0xFFB8C2D9), fontWeight: FontWeight.w600, fontSize: 13)),
            ]),
          ),
        ]),
        const SizedBox(height: 16),
        Text(
          bal == null
              ? '…'
              : settled
                  ? tr('Settled')
                  : owing
                      ? (isReceivable(k) ? tr('To receive') : tr('To pay'))
                      : (k == LedgerKind.supplier ? tr('To receive') : tr('Advance')),
          style: TextStyle(
            color: settled ? const Color(0xFF6EE7A8) : (owing ? Brand.orange : const Color(0xFF6EE7A8)),
            fontWeight: FontWeight.w700,
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(bal == null ? '–' : rupee(bal.abs()),
              style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
        ),
        const SizedBox(height: 4),
        Text(
          isReceivable(k)
              ? tr('Debit = order bills · Credit = payments received')
              : k == LedgerKind.supplier
                  ? tr('Credit = yarn purchases · Debit = payments made, commission')
                  : k == LedgerKind.bunk
                      ? tr('Credit = fuel filled · Debit = payments made')
                      : tr('Credit = day salary · Debit = payments made'),
          style: const TextStyle(color: Color(0xFF8E9AB5), fontSize: 12, fontWeight: FontWeight.w500),
        ),
      ]),
    );
  }
}

class _Total extends StatelessWidget {
  final String label;
  final double value;
  final Color? color;
  final bool bold;
  const _Total({required this.label, required this.value, this.color, this.bold = false});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(label, style: const TextStyle(color: Brand.textMuted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(rupee(value),
                style: TextStyle(color: color ?? Brand.navy, fontSize: 14.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w700)),
          ),
        ]),
      );
}

class _EntryRow extends StatelessWidget {
  final StatementEntry entry;
  final String title, detail;
  final VoidCallback? onTap;
  const _EntryRow({required this.entry, required this.title, required this.detail, this.onTap});

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final isDebit = e.debit > 0;
    final amount = isDebit ? e.debit : e.credit;
    final color = isDebit ? Brand.error : Brand.success;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Brand.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            // Date block
            Container(
              width: 50,
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(10)),
              child: Column(children: [
                Text(e.date.substring(8), style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 16)),
                FittedBox(
                  child: Text(shortDate(e.date).replaceAll(RegExp(r'^\d+\s*'), ''),
                      style: const TextStyle(color: Brand.textMuted, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 14.5)),
                  ),
                  if (!e.isPayment) ...[
                    const SizedBox(width: 6),
                    Text(e.ref, style: const TextStyle(color: Brand.orange, fontWeight: FontWeight.w800, fontSize: 12.5)),
                  ],
                ]),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(detail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500)),
                ],
              ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('${isDebit ? tr('Dr') : tr('Cr')} ${rupee(amount)}',
                  style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 14.5)),
              const SizedBox(height: 2),
              Text(tr('Bal {amount}', {'amount': rupee(e.balance)}),
                  style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Big "Debit" / "Credit" button with a hint of what it means for this party.
class _SideButton extends StatelessWidget {
  final String side;
  final LedgerKind kind;
  final VoidCallback onTap;
  const _SideButton({required this.side, required this.kind, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final debit = side == 'debit';
    final color = debit ? Brand.error : Brand.success;
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            Icon(debit ? Icons.remove_circle_outline_rounded : Icons.add_circle_outline_rounded, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(debit ? tr('Debit') : tr('Credit'),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
                Text(sideHint(kind, side),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9), fontSize: 11, fontWeight: FontWeight.w600, height: 1.2)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
