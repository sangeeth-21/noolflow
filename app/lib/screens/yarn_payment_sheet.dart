import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../accounts.dart';
import '../api.dart';
import '../i18n.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';

/// Records a party's yarn payment to the mill for one drop (one-way orders):
/// the full balance or a part, with the date, method and a note.
/// Returns the updated order, or null if cancelled.
Future<Order?> recordYarnPayment(BuildContext context, Order o, OrderDrop d) {
  return showModalBottomSheet<Order>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => _YarnPaymentSheet(order: o, drop: d),
  );
}

class _YarnPaymentSheet extends StatefulWidget {
  final Order order;
  final OrderDrop drop;
  const _YarnPaymentSheet({required this.order, required this.drop});

  @override
  State<_YarnPaymentSheet> createState() => _YarnPaymentSheetState();
}

class _YarnPaymentSheetState extends State<_YarnPaymentSheet> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();
  DateTime _date = DateTime.now();
  PayMethod _method = PayMethod.cash;
  // No price on the order: nothing to split, only "paid in full" can be marked.
  late final bool _noPrice = widget.drop.yarnDue <= 0;
  late bool _full = true;
  bool _saving = false;
  String? _error;

  double get _balance => widget.drop.yarnBalance;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final o = await OrdersStore.instance.addYarnPayment(
        widget.order,
        widget.drop,
        full: _full,
        amount: _full ? null : double.parse(_amount.text),
        date: isoDate(_date),
        method: _method.api,
        note: _note.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(o);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.drop;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Form(
            key: _formKey,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(color: Brand.border, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 16),
              Text(tr('Yarn payment to mill'), style: const TextStyle(color: Brand.navy, fontSize: 19, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(
                '${tr('{party} pays {mill}', {'party': d.customerName, 'mill': widget.order.supplierName})} · ${widget.order.number}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600),
              ),
              if (!_noPrice) ...[
                const SizedBox(height: 14),
                YarnProgress(due: d.yarnDue, paid: d.yarnPaidSoFar, balance: _balance),
              ],
              const SizedBox(height: 16),
              if (!_noPrice) ...[
                // Full balance or a part
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(14)),
                  child: Row(children: [
                    for (final (full, label, icon) in [
                      (true, tr('Full payment'), Icons.done_all_rounded),
                      (false, tr('Partial payment'), Icons.pie_chart_outline_rounded),
                    ])
                      Expanded(
                        child: Material(
                          color: _full == full ? Colors.white : Colors.transparent,
                          borderRadius: BorderRadius.circular(11),
                          elevation: _full == full ? 1 : 0,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(11),
                            onTap: () => setState(() => _full = full),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                Icon(icon, size: 18, color: _full == full ? Brand.orange : Brand.textMuted),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(label,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: _full == full ? Brand.navy : Brand.textMuted, fontWeight: FontWeight.w800)),
                                ),
                              ]),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(height: 16),
              ],
              if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 12)],
              if (_noPrice)
                Text(tr('No yarn price on this order, so it can only be marked paid in full.'),
                    style: const TextStyle(color: Brand.textMuted, fontSize: 13))
              else if (_full)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: Brand.success.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
                  child: Row(children: [
                    Expanded(
                      child: Text(tr('Pays the full balance'),
                          style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
                    ),
                    Text(rupee(_balance), style: const TextStyle(color: Brand.success, fontSize: 20, fontWeight: FontWeight.w800)),
                  ]),
                )
              else
                TextFormField(
                  controller: _amount,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    TextInputFormatter.withFunction((o, n) => RegExp(r'^\d{0,9}(\.\d{0,2})?$').hasMatch(n.text) ? n : o),
                  ],
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 22),
                  decoration: InputDecoration(
                    labelText: tr('Amount paid now'),
                    helperText: tr('Balance {amount}', {'amount': rupee(_balance)}),
                    prefixText: '₹ ',
                    prefixStyle: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 22, fontFamily: Brand.font),
                  ),
                  validator: (v) {
                    final a = double.tryParse(v ?? '');
                    if (a == null || a <= 0) return tr('Enter an amount more than 0');
                    if (a > _balance + 0.001) return tr('More than the balance {amount}', {'amount': rupee(_balance)});
                    return null;
                  },
                ),
              const SizedBox(height: 14),
              // Date the party paid
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Brand.border)),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    final picked = await showDatePicker(
                        context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 365)));
                    if (picked != null) setState(() => _date = picked);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      const Icon(Icons.event_rounded, color: Brand.textMuted),
                      const SizedBox(width: 12),
                      Flexible(child: Text(tr('Paid on'), style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600))),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Text(DateFormat('EEE, d MMM yyyy', Lang.instance.code).format(_date),
                            textAlign: TextAlign.end,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.edit_calendar_rounded, size: 18, color: Brand.orange),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(tr('Paid by'), style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final m in PayMethod.values)
                  ChoiceChip(
                    avatar: Icon(m.icon, size: 18, color: _method == m ? Colors.white : Brand.navy),
                    label: Text(m.label),
                    selected: _method == m,
                    onSelected: (_) => setState(() => _method = m),
                    selectedColor: Brand.navy,
                    backgroundColor: Colors.white,
                    side: BorderSide(color: _method == m ? Brand.navy : Brand.border),
                    labelStyle:
                        TextStyle(fontFamily: Brand.font, fontWeight: FontWeight.w700, color: _method == m ? Colors.white : Brand.navy),
                    showCheckmark: false,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
              ]),
              const SizedBox(height: 14),
              TextField(
                controller: _note,
                maxLength: 300,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: tr('Note (optional)'),
                  hintText: tr('e.g. cheque no., UPI ref'),
                  prefixIcon: const Icon(Icons.sticky_note_2_outlined),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 18),
              PrimaryButton(
                label: _noPrice || _full ? tr('Save as paid in full') : tr('Save payment'),
                loading: _saving,
                onPressed: _save,
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(foregroundColor: Brand.textMuted),
                child: Text(tr('Cancel')),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// "Paid ₹11,000 of ₹21,000" with a bar and the balance.
class YarnProgress extends StatelessWidget {
  final double due, paid, balance;
  const YarnProgress({super.key, required this.due, required this.paid, required this.balance});

  @override
  Widget build(BuildContext context) {
    final done = balance <= 0.005;
    final frac = due <= 0 ? (done ? 1.0 : 0.0) : (paid / due).clamp(0.0, 1.0);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(tr('Paid {paid} of {due}', {'paid': rupee(paid), 'due': rupee(due)}),
              style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 13)),
        ),
        Text(done ? tr('Paid') : tr('Balance {amount}', {'amount': rupee(balance)}),
            style: TextStyle(color: done ? Brand.success : Brand.orange, fontWeight: FontWeight.w800, fontSize: 13)),
      ]),
      const SizedBox(height: 6),
      ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: LinearProgressIndicator(
          value: frac,
          minHeight: 8,
          backgroundColor: Brand.border,
          color: done ? Brand.success : Brand.orange,
        ),
      ),
    ]);
  }
}
