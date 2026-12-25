import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../accounts.dart';
import '../api.dart';
import '../i18n.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';

/// Add / edit a debit or credit entry in a party's ledger: a payment
/// (cash, UPI, bank, cheque) or a manual adjustment.
class PaymentFormScreen extends StatefulWidget {
  final LedgerKind kind;
  final String partyId;
  final String partyName;

  /// 'debit' or 'credit'. Defaults to the side a normal payment goes on.
  final String? side;
  final StatementEntry? existing;

  /// Balance still due on the account: offers "Full payment" (that amount) or "Partial payment".
  final double? due;
  const PaymentFormScreen({
    super.key,
    required this.kind,
    required this.partyId,
    required this.partyName,
    this.side,
    this.existing,
    this.due,
  });

  @override
  State<PaymentFormScreen> createState() => _PaymentFormScreenState();
}

class _PaymentFormScreenState extends State<PaymentFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _amount = TextEditingController(text: _num(widget.existing?.payment?['amount'] as num?));
  late final _note = TextEditingController(text: widget.existing?.note);
  late DateTime _date = widget.existing == null ? DateTime.now() : parseIso(widget.existing!.date);
  late PayMethod _method = widget.existing?.method ?? PayMethod.cash;
  late final String _side = widget.existing?.side ?? widget.side ?? paymentSide(widget.kind);
  // A payment by default when the side matches normal money flow; otherwise an adjustment.
  late bool _adjustment = widget.existing?.isAdjustment ?? (_side != paymentSide(widget.kind));
  bool _saving = false;
  String? _error;
  // Full / partial (new payments when there is a balance due).
  bool _full = false;

  double? get _due => widget.due != null && widget.due! > 0.005 && !isEdit ? widget.due : null;
  bool get _showSplit => _due != null && !_adjustment;

  void _setFull(bool full) => setState(() {
        _full = full;
        _amount.text = full ? _num(_due) : '';
      });

  bool get isEdit => widget.existing != null;
  bool get isDebit => _side == 'debit';

  static String _num(num? v) => v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toString());

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String get _title {
    if (_adjustment) return isDebit ? tr('Debit entry') : tr('Credit entry');
    return isReceivable(widget.kind) ? tr('Payment received') : tr('Payment made');
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AccountsStore.instance.savePayment(
        kind: widget.kind,
        partyId: widget.partyId,
        date: isoDate(_date),
        amount: double.parse(_amount.text),
        method: _adjustment ? PayMethod.other : _method,
        side: _side,
        adjustment: _adjustment,
        note: _note.text.trim(),
        id: widget.existing?.paymentId,
      );
      nav.pop(true);
      messenger.showSnackBar(SnackBar(content: Text(isEdit ? tr('Entry updated') : tr('Entry saved'))));
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context,
        title: tr('Delete entry?'), message: tr('It will be hidden and the balance recalculated. Nothing is erased from your records.'), confirm: tr('Delete'), destructive: true);
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AccountsStore.instance.deletePayment(widget.existing!.paymentId!);
      nav.pop(true);
      messenger.showSnackBar(SnackBar(content: Text(tr('Entry deleted'))));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr(e.message))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = isDebit ? Brand.error : Brand.success;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          if (isEdit)
            IconButton(tooltip: tr('Delete'), onPressed: _delete, icon: const Icon(Icons.delete_outline_rounded, color: Brand.error)),
        ],
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: FormScroll(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            children: [
              // Side banner: Debit (red) / Credit (green)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(16)),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
                    child: Text(isDebit ? tr('Debit') : tr('Credit'),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(widget.partyName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 15.5)),
                      Text(sideHint(widget.kind, _side),
                          style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600, fontSize: 12.5)),
                    ]),
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              // Payment or adjustment
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(14)),
                child: Row(children: [
                  for (final (adj, label, icon) in [
                    (false, tr('Payment'), Icons.payments_rounded),
                    (true, tr('Adjustment'), Icons.tune_rounded),
                  ])
                    Expanded(
                      child: Material(
                        color: _adjustment == adj ? Colors.white : Colors.transparent,
                        borderRadius: BorderRadius.circular(11),
                        elevation: _adjustment == adj ? 1 : 0,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: isEdit ? null : () => setState(() {
                                _adjustment = adj;
                                if (adj && _full) _setFull(false);
                              }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(icon, size: 18, color: _adjustment == adj ? Brand.orange : Brand.textMuted),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(label,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: _adjustment == adj ? Brand.navy : Brand.textMuted, fontWeight: FontWeight.w800)),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 18),
              if (_showSplit) ...[
                Row(children: [
                  for (final (full, label) in [(true, tr('Full payment')), (false, tr('Partial payment'))]) ...[
                    if (!full) const SizedBox(width: 10),
                    Expanded(
                      child: ChoiceChip(
                        label: SizedBox(width: double.infinity, child: Text(label, textAlign: TextAlign.center)),
                        selected: _full == full,
                        onSelected: (_) => _setFull(full),
                        selectedColor: Brand.navy,
                        backgroundColor: Colors.white,
                        side: BorderSide(color: _full == full ? Brand.navy : Brand.border),
                        labelStyle: TextStyle(
                            fontFamily: Brand.font, fontWeight: FontWeight.w700, color: _full == full ? Colors.white : Brand.navy),
                        showCheckmark: false,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ]),
                const SizedBox(height: 14),
              ],
              if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 16)],
              TextFormField(
                controller: _amount,
                readOnly: _showSplit && _full,
                autofocus: !isEdit,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  TextInputFormatter.withFunction((o, n) => RegExp(r'^\d{0,9}(\.\d{0,2})?$').hasMatch(n.text) ? n : o),
                ],
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 22),
                decoration: InputDecoration(
                  labelText: tr('Amount'),
                  helperText: _showSplit ? tr('Balance {amount}', {'amount': rupee(_due!)}) : null,
                  prefixText: '₹ ',
                  prefixStyle: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 22, fontFamily: Brand.font),
                ),
                validator: (v) {
                  final d = double.tryParse(v ?? '');
                  if (d == null || d <= 0) return tr('Enter an amount more than 0');
                  return null;
                },
              ),
              const SizedBox(height: 18),
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Brand.border)),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    final d = await showDatePicker(
                        context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 365)));
                    if (d != null) setState(() => _date = d);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      const Icon(Icons.event_rounded, color: Brand.textMuted),
                      const SizedBox(width: 12),
                      Flexible(child: Text(tr('Date'), style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600))),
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
              if (!_adjustment) ...[
                const SizedBox(height: 18),
                Text(tr('Paid by'), style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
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
                      labelStyle: TextStyle(
                          fontFamily: Brand.font, fontWeight: FontWeight.w700, color: _method == m ? Colors.white : Brand.navy),
                      showCheckmark: false,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                ]),
              ],
              const SizedBox(height: 18),
              TextFormField(
                controller: _note,
                maxLength: 300,
                minLines: 1,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: _adjustment ? tr('Reason') : tr('Note (optional)'),
                  hintText: _adjustment ? tr('e.g. extra unloading, discount, short supply') : tr('e.g. cheque no., UPI ref'),
                  prefixIcon: const Icon(Icons.sticky_note_2_outlined),
                  counterText: '',
                ),
                validator: (v) => _adjustment && (v ?? '').trim().isEmpty ? tr('Enter a reason for this entry') : null,
              ),
              const SizedBox(height: 28),
              PrimaryButton(label: isEdit ? tr('Save changes') : tr('Save entry'), loading: _saving, onPressed: _save),
            ],
          ),
        ),
      ),
    );
  }
}
