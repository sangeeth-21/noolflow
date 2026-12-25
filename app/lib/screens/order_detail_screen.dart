import 'package:flutter/material.dart';

import '../api.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';
import 'challan_sheet.dart';
import 'order_form_screen.dart';
import 'yarn_payment_sheet.dart';
import '../accounts.dart';
import '../i18n.dart';

class OrderDetailScreen extends StatefulWidget {
  final Order order;
  const OrderDetailScreen({super.key, required this.order});

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  late Order _o = widget.order;
  bool _busy = false;

  /// Id of the yarn payment being removed.
  String? _yarnBusy;

  Future<void> _payYarn(OrderDrop d) async {
    final o = await recordYarnPayment(context, _o, d);
    if (o == null || !mounted) return;
    setState(() => _o = o);
    final nd = o.drops.firstWhere((x) => x.id == d.id, orElse: () => d);
    showSnack(context, nd.yarnPaid ? tr('Yarn payment paid in full') : tr('Payment saved · balance {amount}', {'amount': rupee(nd.yarnBalance)}));
  }

  Future<void> _deleteYarnPay(YarnPay p) async {
    final ok = await confirmDialog(context,
        title: tr('Delete this payment?'),
        message: tr('{amount} on {date}. It will be hidden and the balance recalculated. Nothing is erased from your records.',
            {'amount': rupee(p.amount), 'date': formatDate(parseIso(p.date))}),
        confirm: tr('Delete'),
        destructive: true);
    if (!ok || !mounted) return;
    setState(() => _yarnBusy = p.id);
    try {
      final o = await OrdersStore.instance.deleteYarnPayment(_o, p);
      if (mounted) setState(() => _o = o);
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    } finally {
      if (mounted) setState(() => _yarnBusy = null);
    }
  }

  Widget _yarnCard(Order o, OrderDrop d) {
    final pays = d.yarnPayments;
    final color = d.yarnPaid ? Brand.success : (d.yarnPartial ? Brand.navy : Brand.orange);
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(tr('{party} pays {mill}', {'party': d.customerName, 'mill': o.supplierName}),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(99)),
            child: Text(d.yarnPaid ? tr('Paid') : (d.yarnPartial ? tr('Part paid') : tr('Pending')),
                style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(d.yarnDue > 0 ? rupee(d.yarnDue) : tr('Price not entered'),
            style: const TextStyle(color: Brand.navy, fontSize: 22, fontWeight: FontWeight.w800)),
        if (d.yarnValue > 0)
          Text(
            [
              '${kg(d.weightKg)} × ${rupee(o.yarnPricePerKg)} = ${rupee(d.yarnValue)}',
              if (d.yarnTax > 0) tr('+ GST {p}% {tax}', {'p': _pct(o.taxPercent), 'tax': rupee(d.yarnTax)}),
            ].join('  '),
            style: const TextStyle(color: Brand.textMuted, fontSize: 12.5),
          ),
        if (d.yarnDue > 0) ...[
          const SizedBox(height: 12),
          YarnProgress(due: d.yarnDue, paid: d.yarnPaidSoFar, balance: d.yarnBalance),
        ],
        // Payment log
        if (pays.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(tr('Payments'), style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 13)),
          for (final p in pays)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Icon(PayMethod.from(p.method).icon, size: 18, color: Brand.textMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${formatDate(parseIso(p.date))} · ${PayMethod.from(p.method).label}',
                        style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 13)),
                    if (p.note != null)
                      Text(tr(p.note!), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Brand.textMuted, fontSize: 12)),
                  ]),
                ),
                Text(rupee(p.amount), style: const TextStyle(color: Brand.success, fontWeight: FontWeight.w800)),
                SizedBox(
                  width: 36,
                  child: _yarnBusy == p.id
                      ? const Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)))
                      : IconButton(
                          tooltip: tr('Delete'),
                          visualDensity: VisualDensity.compact,
                          onPressed: _yarnBusy != null ? null : () => _deleteYarnPay(p),
                          icon: const Icon(Icons.close_rounded, size: 18, color: Brand.textMuted),
                        ),
                ),
              ]),
            ),
        ],
        if (!d.yarnPaid && d.id != null) ...[
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _payYarn(d),
            style: FilledButton.styleFrom(
              backgroundColor: Brand.success,
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            icon: const Icon(Icons.add_card_rounded, size: 20),
            label: Text(d.yarnPartial ? tr('Add payment') : tr('Record payment'), style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          d.yarnPaid && d.yarnPaidAt != null
              ? tr('Paid in full on {date}', {'date': formatDate(d.yarnPaidAt!)})
              : tr('The party pays the mill directly. Not added to your accounts.'),
          style: const TextStyle(color: Brand.textMuted, fontSize: 12),
        ),
      ]),
    );
  }

  Future<void> _setStatus(OrderStatus s) async {
    if (s == _o.status) return;
    if (s == OrderStatus.cancelled &&
        !await confirmDialog(context,
            title: tr('Cancel order {no}?', {'no': _o.number}),
            message: tr('It stays in your ledger but is left out of profit and loss.'),
            confirm: tr('Cancel order'),
            destructive: true)) {
      return;
    }
    // Delivered: ask for the delivery challan no. of each party first.
    if (!mounted) return;
    final challans = s == OrderStatus.delivered ? await askChallans(context, _o) : null;
    if (s == OrderStatus.delivered && challans == null) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final o = await OrdersStore.instance.setStatus(_o, s, challans: challans);
      if (mounted) setState(() => _o = o);
    } on ApiException catch (e) {
      if (mounted) showSnack(context, tr(e.message));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit() async {
    final o = await Navigator.of(context).push<Order>(MaterialPageRoute(builder: (_) => OrderFormScreen(existing: _o)));
    if (o != null && mounted) setState(() => _o = o);
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context,
        title: tr('Delete order {no}?', {'no': _o.number}),
        message: tr('It will be hidden from your ledger and totals. Nothing is erased from your records.'),
        confirm: tr('Delete'),
        destructive: true);
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await OrdersStore.instance.delete(_o);
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(tr('Order {no} deleted', {'no': _o.number}))));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr(e.message))));
    }
  }

  Future<void> _callDriver() async {
    final d = LedgerStore.instance.list(LedgerKind.driver)?.where((x) => x.id == _o.driverId).firstOrNull;
    if (d != null) {
      await callNumber(d.phone);
    } else if (_o.driverId != null) {
      await LedgerStore.instance.load(LedgerKind.driver);
      final again = LedgerStore.instance.list(LedgerKind.driver)?.where((x) => x.id == _o.driverId).firstOrNull;
      await callNumber(again?.phone);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = _o;
    final drops = o.drops;
    final multi = drops.length > 1;
    final loss = o.isLoss;
    final cancelled = o.status == OrderStatus.cancelled;
    final resultColor = cancelled ? Brand.textMuted : (loss ? Brand.error : Brand.success);

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Order {no}', {'no': o.number})),
        actions: [
          IconButton(tooltip: tr('Edit'), onPressed: _busy ? null : _edit, icon: const Icon(Icons.edit_outlined)),
          PopupMenuButton<String>(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            onSelected: (v) => v == 'delete' ? _delete() : _setStatus(OrderStatus.cancelled),
            itemBuilder: (_) => [
              if (!cancelled) PopupMenuItem(value: 'cancel', child: Text(tr('Cancel order'))),
              PopupMenuItem(value: 'delete', child: Text(tr('Delete order'), style: TextStyle(color: Brand.error))),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
        children: [
          // ---------- Result ----------
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(20)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  flex: 3,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      _Badge(text: o.mode.label, color: Brand.orange, filled: true),
                      const SizedBox(width: 8),
                      _Badge(text: o.status.label, color: Colors.white),
                    ]),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: Text(prettyDate(o.orderDate),
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFFB8C2D9), fontWeight: FontWeight.w600, fontSize: 13)),
                ),
              ]),
              const SizedBox(height: 18),
              Text(cancelled ? tr('Cancelled (not counted)') : (loss ? tr('Loss') : tr('Profit')),
                  style: TextStyle(
                      color: cancelled ? const Color(0xFFB8C2D9) : (loss ? const Color(0xFFFF8A80) : const Color(0xFF6EE7A8)),
                      fontWeight: FontWeight.w700)),
              Text(rupee(o.profit.abs()),
                  style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
              const SizedBox(height: 14),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: _HeroLine(
                    label: multi ? tr('Total bill') : (o.taxAmount > 0 ? tr('Party pays') : tr('Party bill')),
                    value: rupee(o.billWithTax),
                  ),
                ),
                Expanded(child: _HeroLine(label: tr('Yarn'), value: kg(o.yarnWeightKg))),
              ]),
            ]),
          ),

          // ---------- Yarn payment: party → mill (one-way), one per drop ----------
          if (o.hasYarnPayment) ...[
            SectionLabel(tr('Yarn payment (Party → Mill)')),
            for (final (i, d) in drops.where((d) => d.hasYarnPayment).indexed) ...[
              if (i > 0) const SizedBox(height: 10),
              _yarnCard(o, d),
            ],
          ],

          // ---------- Tracking ----------
          if (!cancelled) ...[
            SectionLabel(tr('Tracking')),
            _StatusStepper(current: o.status, busy: _busy, onSelect: _setStatus),
          ],

          // ---------- Route ----------
          SectionLabel(tr('Route')),
          AppCard(
            child: Column(children: [
              _Row(icon: LedgerKind.supplier.icon, color: LedgerKind.supplier.color, label: tr('From mill'), value: o.supplierName),
              for (final d in drops) ...[
                const TileDivider(),
                _DropRow(drop: d, label: multi ? tr('Party {n}', {'n': d.seq}) : tr('To party')),
              ],
              const TileDivider(),
              _Row(icon: LedgerKind.vehicle.icon, color: LedgerKind.vehicle.color, label: tr('Vehicle'), value: o.vehicleNumber),
              const TileDivider(),
              _Row(
                icon: LedgerKind.driver.icon,
                color: LedgerKind.driver.color,
                label: tr('Driver'),
                value: o.driverName,
                trailing: o.driverId == null
                    ? null
                    : IconButton(
                        tooltip: tr('Call driver'),
                        onPressed: _callDriver,
                        icon: const Icon(Icons.call_rounded, color: Brand.success),
                      ),
              ),
            ]),
          ),

          // ---------- Money ----------
          SectionLabel(tr('Profit & loss')),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(children: [
              _Money(_rateLabel(tr('Transport charge'), o, o.transportPerBundle), o.transportCharge),
              if (o.driverSalary > 0) _Money(tr('Driver salary (this trip)'), -o.driverSalary),
              if (o.loadingCharge > 0) _Money(_rateLabel(tr('Loading charge (to driver)'), o, o.loadingPerBundle), -o.loadingCharge),
              if (o.dieselCharge > 0) _Money(tr('Diesel / petrol'), -o.dieselCharge),
              if (o.otherExpenses > 0) _Money(tr('Other expenses'), -o.otherExpenses),
              const Divider(color: Brand.border),
              _Money(tr('Transport profit'), o.transportProfit, bold: true, signed: true),
              if (o.mode == OrderMode.twoWay) ...[
                _Money(tr('Yarn profit ({kg} × {rate})', {'kg': kg(o.yarnWeightKg), 'rate': rupee(o.yarnProfitPerKg)}), o.yarnProfit, bold: true, signed: true),
              ],
              if (o.commission > 0)
                _Money(
                  o.commissionPerBundle != null
                      ? _rateLabel(tr('Commission from mill'), o, o.commissionPerBundle)
                      : o.commissionPaid
                          ? tr('Commission paid ({kg} × {rate})', {'kg': kg(o.yarnWeightKg), 'rate': rupee(o.commissionPerKg)})
                          : tr('Commission earned ({kg} × {rate})', {'kg': kg(o.yarnWeightKg), 'rate': rupee(o.commissionPerKg)}),
                  o.signedCommission,
                  bold: true,
                  signed: true,
                ),
              const Divider(color: Brand.border),
              _Money(loss ? tr('Net loss') : tr('Net profit'), o.profit, bold: true, big: true, signed: true, color: resultColor),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(tr('Driver day salary and fuel are counted per day on the dashboard, not per order.'),
                    style: const TextStyle(color: Brand.textMuted, fontSize: 12)),
              ),
            ]),
          ),

          SectionLabel(tr('Yarn')),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(children: [
              if (o.bundles != null) _Money(tr('Bundles'), null, text: '${o.bundles}'),
              if (o.bundles != null && o.kgPerBundle != null) _Money(tr('Kg per bundle'), null, text: kg(o.kgPerBundle!)),
              _Money(tr('Total weight'), null, text: kg(o.yarnWeightKg)),
              _Money(tr('Price per kg'), o.yarnPricePerKg),
              _Money(tr('Yarn value (mill)'), o.yarnCost),
              if (o.mode == OrderMode.twoWay) _Money(tr('Your profit per kg'), o.yarnProfitPerKg),
            ]),
          ),

          SectionLabel(tr('Party bill')),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (multi)
                for (final d in drops)
                  _Money(
                      [d.customerName, if (d.billNo != null) '${tr('Bill')} ${d.billNo}'].join(' · '), d.billWithTax),
              if (multi) const Divider(color: Brand.border),
              _Money(tr('Transport charge'), o.transportCharge),
              if (o.mode == OrderMode.twoWay) _Money(tr('Yarn (value + your profit)'), o.yarnCost + o.yarnProfit),
              if (o.taxAmount > 0) ...[
                _Money(tr('Bill before tax'), o.customerBill, bold: true),
                _Money(tr('Tax on yarn (GST {p}%)', {'p': _pct(o.taxPercent)}), o.taxAmount),
              ],
              const Divider(color: Brand.border),
              _Money(
                  multi ? tr('Total bill') : (o.taxAmount > 0 ? tr('Party pays') : tr('Party bill')), o.billWithTax,
                  bold: true, big: true),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  o.mode == OrderMode.twoWay
                      ? tr('This amount is added to the party’s ledger.')
                      : tr('Transport only: the party settles yarn with the mill.'),
                  style: const TextStyle(color: Brand.textMuted, fontSize: 12),
                ),
              ),
            ]),
          ),

          if (o.notes != null && o.notes!.isNotEmpty) ...[
            SectionLabel(tr('Notes')),
            AppCard(
              padding: const EdgeInsets.all(16),
              child: Text(o.notes!, style: const TextStyle(color: Brand.navy, height: 1.45)),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Transport charge (12 × ₹60)" when the amount was worked out per bundle.
String _rateLabel(String label, Order o, double? rate) =>
    rate == null || o.bundles == null ? label : '$label (${o.bundles} × ${rupee(rate)})';

/// 5 → "5", 12.5 → "12.5"
String _pct(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

class _Badge extends StatelessWidget {
  final String text;
  final Color color;
  final bool filled;
  const _Badge({required this.text, required this.color, this.filled = false});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: filled ? color : Colors.transparent,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: filled ? color : color.withValues(alpha: 0.5)),
        ),
        child: Text(text, style: TextStyle(color: filled ? Colors.white : color, fontSize: 12, fontWeight: FontWeight.w700)),
      );
}

class _HeroLine extends StatelessWidget {
  final String label, value;
  const _HeroLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: Color(0xFFB8C2D9), fontSize: 12.5, fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(value, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
      ]);
}

class _Row extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label, value;
  final Widget? trailing;
  const _Row({required this.icon, required this.color, required this.label, required this.value, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(16, 12, trailing == null ? 16 : 4, 12),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(value, style: const TextStyle(color: Brand.navy, fontSize: 15, fontWeight: FontWeight.w700)),
            ]),
          ),
          ?trailing,
        ]),
      );
}

/// One delivery of the order: party, yarn, where it was dropped and its bill no.
class _DropRow extends StatelessWidget {
  final OrderDrop drop;
  final String label;
  const _DropRow({required this.drop, required this.label});

  @override
  Widget build(BuildContext context) {
    final d = drop;
    final details = [
      d.yarnShort,
      if (d.billNo != null) '${tr('Bill')} ${d.billNo}',
      if (d.challanNo != null) '${tr('Challan')} ${d.challanNo}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: LedgerKind.customer.color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
          child: Icon(LedgerKind.customer.icon, size: 18, color: LedgerKind.customer.color),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500)),
            const SizedBox(height: 2),
            Text(d.customerName, style: const TextStyle(color: Brand.navy, fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(details, style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
            if (d.dropText != null) ...[
              const SizedBox(height: 2),
              Row(children: [
                const Icon(Icons.location_on_rounded, size: 14, color: Brand.orange),
                const SizedBox(width: 3),
                Expanded(
                  child: Text(d.dropText!,
                      style: const TextStyle(color: Brand.navy, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ),
              ]),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _Money extends StatelessWidget {
  final String label;
  final double? value;
  final String? text;
  final bool bold, big, signed;
  final Color? color;
  const _Money(this.label, this.value, {this.text, this.bold = false, this.big = false, this.signed = false, this.color});

  @override
  Widget build(BuildContext context) {
    final v = value;
    final shown = text ?? (v == null ? '' : (signed || v < 0 ? signedRupee(v) : rupee(v)));
    final c = color ?? (v != null && v < 0 ? Brand.error : Brand.navy);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(children: [
        Expanded(
          flex: 3,
          child: Text(label,
              style: TextStyle(
                color: bold ? Brand.navy : Brand.textMuted,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                fontSize: big ? 15.5 : 14,
              )),
        ),
        const SizedBox(width: 10),
        // Expanded + Align keeps the amount at the right edge (and shrinks it if very long).
        Expanded(
          flex: 2,
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(shown,
                  style: TextStyle(color: c, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, fontSize: big ? 19 : 14.5)),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Pending → In transit → Delivered, tap a step to move the order there.
class _StatusStepper extends StatelessWidget {
  final OrderStatus current;
  final bool busy;
  final ValueChanged<OrderStatus> onSelect;
  const _StatusStepper({required this.current, required this.busy, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    const steps = [OrderStatus.pending, OrderStatus.inTransit, OrderStatus.delivered];
    final at = steps.indexOf(current);
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.only(top: 21),
              child: Container(width: 18, height: 3, color: i <= at ? steps[i].color : Brand.border),
            ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: busy ? null : () => onSelect(steps[i]),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Column(children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: i <= at ? steps[i].color : Brand.navySoft,
                    child: Icon(steps[i].icon, size: 18, color: i <= at ? Colors.white : Brand.textMuted),
                  ),
                  const SizedBox(height: 6),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(steps[i].label,
                        style: TextStyle(
                          color: i == at ? Brand.navy : Brand.textMuted,
                          fontSize: 12,
                          fontWeight: i == at ? FontWeight.w800 : FontWeight.w600,
                        )),
                  ),
                ]),
              ),
            ),
          ),
        ],
      ]),
    );
  }
}

