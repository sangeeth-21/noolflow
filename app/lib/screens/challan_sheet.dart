import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';

/// Asked when an order is marked Delivered: the delivery challan no. for each
/// party (optional). Returns drop id → challan no., or null if cancelled.
Future<Map<String, String>?> askChallans(BuildContext context, Order o) {
  return showModalBottomSheet<Map<String, String>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => _ChallanSheet(order: o),
  );
}

class _ChallanSheet extends StatefulWidget {
  final Order order;
  const _ChallanSheet({required this.order});

  @override
  State<_ChallanSheet> createState() => _ChallanSheetState();
}

class _ChallanSheetState extends State<_ChallanSheet> {
  late final List<OrderDrop> _drops = widget.order.drops.where((d) => d.id != null).toList();
  late final _ctl = [for (final d in _drops) TextEditingController(text: d.challanNo)];

  @override
  void dispose() {
    for (final c in _ctl) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() => Navigator.of(context).pop({for (var i = 0; i < _drops.length; i++) _drops[i].id!: _ctl[i].text.trim()});

  @override
  Widget build(BuildContext context) {
    final multi = _drops.length > 1;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: Brand.border, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 16),
            Text(tr('Mark {no} delivered', {'no': widget.order.number}),
                style: const TextStyle(color: Brand.navy, fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(tr('Enter the delivery challan no. (optional).'), style: const TextStyle(color: Brand.textMuted)),
            const SizedBox(height: 16),
            for (var i = 0; i < _drops.length; i++) ...[
              TextField(
                controller: _ctl[i],
                autofocus: i == 0,
                textCapitalization: TextCapitalization.characters,
                textInputAction: i == _drops.length - 1 ? TextInputAction.done : TextInputAction.next,
                onSubmitted: i == _drops.length - 1 ? (_) => _done() : null,
                inputFormatters: [LengthLimitingTextInputFormatter(40)],
                style: const TextStyle(fontWeight: FontWeight.w700),
                decoration: InputDecoration(
                  labelText: multi
                      ? tr('Challan no. · {party}', {'party': _drops[i].customerName})
                      : tr('Challan no. (optional)'),
                  hintText: tr('e.g. DC-215'),
                  prefixIcon: Icon(LedgerKind.customer.icon, color: LedgerKind.customer.color),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const SizedBox(height: 4),
            PrimaryButton(label: tr('Mark delivered'), onPressed: _done),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              style: TextButton.styleFrom(foregroundColor: Brand.textMuted),
              child: Text(tr('Cancel')),
            ),
          ]),
        ),
      ),
    );
  }
}
