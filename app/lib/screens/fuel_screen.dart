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
import 'entry_picker.dart';

/// One fuel fill: filled at a petrol bunk on credit, counted as an expense.
class FuelEntry {
  final Map<String, dynamic> raw;
  FuelEntry(this.raw);

  String get id => raw['id'] as String;
  String get fillDate => raw['fillDate'] as String;
  Map<String, dynamic> get _vehicle => (raw['vehicle'] as Map).cast<String, dynamic>();
  Map<String, dynamic> get _bunk => (raw['bunk'] as Map).cast<String, dynamic>();
  String? get vehicleId => _vehicle['id'] as String?;
  String get vehicleNumber => _vehicle['number'] as String;
  String? get bunkId => _bunk['id'] as String?;
  String get bunkName => _bunk['name'] as String;
  double? get litres => (raw['litres'] as num?)?.toDouble();
  double get amount => (raw['amount'] as num).toDouble();
  double? get rate => (raw['rate'] as num?)?.toDouble();
  String? get billNo => (raw['billNo'] as String?)?.isNotEmpty == true ? raw['billNo'] as String : null;
  String? get notes => (raw['notes'] as String?)?.isNotEmpty == true ? raw['notes'] as String : null;
}

/// "42.5 L" without trailing zeros.
String litresText(num v) => tr('{n} L', {'n': v == v.roundToDouble() ? v.toInt() : v});

/// Open the fuel form; refreshes balances and the dashboard when something was saved.
Future<void> openFuelForm(BuildContext context, {FuelEntry? existing, LedgerEntry? bunk}) async {
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => FuelFormScreen(existing: existing, bunk: bunk),
    ),
  );
  if (saved == true) {
    AccountsStore.instance.changed();
    LedgerStore.instance.loadSummary();
  }
}

/// Open a fuel entry by id (from a petrol bunk statement line).
Future<void> openFuelById(BuildContext context, String id) async {
  try {
    final f = FuelEntry(await ApiClient.instance.fuelGet(id));
    if (context.mounted) await openFuelForm(context, existing: f);
  } on ApiException catch (e) {
    if (context.mounted) showSnack(context, tr(e.message));
  }
}

// ======================= Fuel list =======================

class FuelScreen extends StatefulWidget {
  const FuelScreen({super.key});

  @override
  State<FuelScreen> createState() => _FuelScreenState();
}

class _FuelScreenState extends State<FuelScreen> {
  final _accounts = AccountsStore.instance;
  DateFilter _filter = DateFilter.preset(DatePreset.thisMonth);
  List<FuelEntry>? _items;
  Map<String, dynamic> _totals = const {};
  String? _error;
  int _seen = -1;
  int _req = 0;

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
      final j = await ApiClient.instance.fuelList(from: _filter.fromIso, to: _filter.toIso);
      if (!mounted || req != _req) return;
      setState(() {
        _items = (j['items'] as List).map((e) => FuelEntry((e as Map).cast<String, dynamic>())).toList();
        _totals = (j['totals'] as Map).cast<String, dynamic>();
        _error = null;
      });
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

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final amount = (_totals['amount'] as num?) ?? 0;
    final litres = (_totals['litres'] as num?) ?? 0;
    final fills = (_totals['fills'] as num?) ?? 0;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Fuel'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => openFuelForm(context),
        heroTag: 'fuel-add',
        backgroundColor: Brand.orange,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        icon: const Icon(Icons.local_gas_station_rounded),
        label: Text(tr('Add fuel'), style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: RefreshIndicator(
        color: Brand.orange,
        onRefresh: _load,
        child: CustomScrollView(
          slivers: [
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
                          label: Text(
                            p == DatePreset.custom && _filter.preset == p ? _filter.label : DateFilter.labels[p]!,
                          ),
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
            if (items != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                  child: AppCard(
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
                    child: Row(
                      children: [
                        _Total(label: tr('Fuel cost'), value: rupee(amount), color: Brand.error, bold: true),
                        _Total(label: tr('Litres'), value: litres > 0 ? litresText(litres) : '–'),
                        _Total(label: tr('Fills'), value: '$fills'),
                      ],
                    ),
                  ),
                ),
              ),
            if (_error != null && items == null)
              SliverPadding(
                padding: const EdgeInsets.all(20),
                sliver: SliverList.list(
                  children: [
                    ErrorBanner(tr(_error!)),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: _load, child: Text(tr('Try again'))),
                  ],
                ),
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
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.local_gas_station_rounded, size: 48, color: LedgerKind.bunk.color),
                      const SizedBox(height: 12),
                      Text(
                        tr('No fuel in this period'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 17),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        tr('Add each fill (daily or weekly). It goes on credit to the petrol bunk.'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Brand.textMuted),
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
                sliver: SliverList.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _FuelRow(
                    f: items[i],
                    onTap: () => openFuelForm(context, existing: items[i]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Total extends StatelessWidget {
  final String label, value;
  final Color color;
  final bool bold;
  const _Total({required this.label, required this.value, this.color = Brand.navy, this.bold = false});

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Brand.textMuted, fontSize: 11.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(color: color, fontSize: 15, fontWeight: bold ? FontWeight.w800 : FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}

class _FuelRow extends StatelessWidget {
  final FuelEntry f;
  final VoidCallback onTap;
  const _FuelRow({required this.f, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final detail = [
      f.bunkName,
      if (f.litres != null) litresText(f.litres!),
      if (f.rate != null) tr('{rate}/L', {'rate': rupee(f.rate!)}),
      if (f.billNo != null) '${tr('Bill')} ${f.billNo}',
    ].join(' · ');
    return Material(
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
          child: Row(
            children: [
              Container(
                width: 50,
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(10)),
                child: Column(
                  children: [
                    Text(
                      f.fillDate.substring(8),
                      style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 16),
                    ),
                    FittedBox(
                      child: Text(
                        shortDate(f.fillDate).replaceAll(RegExp(r'^\d+\s*'), ''),
                        style: const TextStyle(color: Brand.textMuted, fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      f.vehicleNumber,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                rupee(f.amount),
                style: const TextStyle(color: Brand.error, fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ======================= Add / edit fuel =======================

class FuelFormScreen extends StatefulWidget {
  final FuelEntry? existing;

  /// Pre-selected petrol bunk (when opened from a bunk's account).
  final LedgerEntry? bunk;
  const FuelFormScreen({super.key, this.existing, this.bunk});

  @override
  State<FuelFormScreen> createState() => _FuelFormScreenState();
}

typedef _Ref = ({String id, String label});

class _FuelFormScreenState extends State<FuelFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late DateTime _date = widget.existing == null ? DateTime.now() : parseIso(widget.existing!.fillDate);
  late _Ref? _vehicle = widget.existing?.vehicleId == null
      ? null
      : (id: widget.existing!.vehicleId!, label: widget.existing!.vehicleNumber);
  late _Ref? _bunk = widget.existing?.bunkId != null
      ? (id: widget.existing!.bunkId!, label: widget.existing!.bunkName)
      : widget.bunk == null
      ? null
      : (id: widget.bunk!.id, label: widget.bunk!.title);
  late final _litres = TextEditingController(text: _num(widget.existing?.litres));
  late final _amount = TextEditingController(text: _num(widget.existing?.amount));
  late final _billNo = TextEditingController(text: widget.existing?.billNo);
  late final _notes = TextEditingController(text: widget.existing?.notes);
  bool _submitted = false;
  bool _saving = false;
  String? _error;

  bool get isEdit => widget.existing != null;

  static String _num(double? v) => v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toString());

  @override
  void initState() {
    super.initState();
    // Live ₹/L under the amount.
    _litres.addListener(_refresh);
    _amount.addListener(_refresh);
  }

  void _refresh() => setState(() {});

  @override
  void dispose() {
    for (final c in [_litres, _amount, _billNo, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick(LedgerKind k) async {
    final e = await pickEntry(context, k, selectedId: (k == LedgerKind.vehicle ? _vehicle : _bunk)?.id);
    if (e == null) return;
    setState(
      () => k == LedgerKind.vehicle ? _vehicle = (id: e.id, label: e.title) : _bunk = (id: e.id, label: e.title),
    );
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => (_error = null, _submitted = true));
    final ok = _formKey.currentState!.validate();
    if (!ok || _vehicle == null || _bunk == null) {
      if (ok) setState(() => _error = tr(_vehicle == null ? 'Choose a vehicle' : 'Choose a petrol bunk'));
      return;
    }
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final body = {
      'fillDate': isoDate(_date),
      'vehicleId': _vehicle!.id,
      'bunkId': _bunk!.id,
      'litres': double.tryParse(_litres.text),
      'amount': double.parse(_amount.text),
      'billNo': _billNo.text.trim(),
      'notes': _notes.text.trim(),
    };
    try {
      if (isEdit) {
        await ApiClient.instance.fuelUpdate(widget.existing!.id, body);
      } else {
        await ApiClient.instance.fuelCreate(body);
      }
      nav.pop(true);
      messenger.showSnackBar(SnackBar(content: Text(isEdit ? tr('Fuel updated') : tr('Fuel added'))));
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(
      context,
      title: tr('Delete this fuel entry?'),
      message: tr('It will be hidden from the petrol bunk account and fuel totals. Nothing is erased from your records.'),
      confirm: tr('Delete'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ApiClient.instance.fuelDelete(widget.existing!.id);
      nav.pop(true);
      messenger.showSnackBar(SnackBar(content: Text(tr('Fuel entry deleted'))));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr(e.message))));
    }
  }

  Widget _picker(LedgerKind kind, _Ref? value) {
    final missing = _submitted && value == null;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: missing ? Brand.error : Brand.border, width: missing ? 1.4 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _pick(kind),
        child: Padding(
          padding: const EdgeInsets.all(12),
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
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      kind.singular,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      value?.label ?? tr('Choose {kind}', {'kind': kind.singular.toLowerCase()}),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: value == null ? (missing ? Brand.error : Brand.textMuted) : Brand.navy,
                        fontSize: 15.5,
                        fontWeight: value == null ? FontWeight.w500 : FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.unfold_more_rounded, color: Brand.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final litres = double.tryParse(_litres.text);
    final amount = double.tryParse(_amount.text);
    final rate = litres != null && litres > 0 && amount != null && amount > 0 ? amount / litres : null;
    final money = [
      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
      TextInputFormatter.withFunction((o, n) => RegExp(r'^\d{0,9}(\.\d{0,2})?$').hasMatch(n.text) ? n : o),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(isEdit ? tr('Edit fuel') : tr('Add fuel')),
        actions: [
          if (isEdit)
            IconButton(
              tooltip: tr('Delete'),
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline_rounded, color: Brand.error),
            ),
        ],
      ),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: FormScroll(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            children: [
              if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 16)],
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Brand.border),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _date,
                      firstDate: DateTime(2020),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                    );
                    if (d != null) setState(() => _date = d);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        const Icon(Icons.event_rounded, color: Brand.textMuted),
                        const SizedBox(width: 12),
                        Flexible(
                          child: Text(
                            tr('Date'),
                            style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: Text(
                            DateFormat('EEE, d MMM yyyy', Lang.instance.code).format(_date),
                            textAlign: TextAlign.end,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.edit_calendar_rounded, size: 18, color: Brand.orange),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              _picker(LedgerKind.vehicle, _vehicle),
              const SizedBox(height: 14),
              _picker(LedgerKind.bunk, _bunk),
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _litres,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: money,
                      decoration: InputDecoration(labelText: tr('Litres (optional)'), suffixText: 'L'),
                      validator: (v) {
                        if ((v ?? '').isEmpty) return null;
                        final d = double.tryParse(v!);
                        return d == null || d <= 0 ? tr('Enter litres more than 0') : null;
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _amount,
                      autofocus: !isEdit && widget.bunk != null,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: money,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                      decoration: InputDecoration(labelText: tr('Amount'), prefixText: '₹ '),
                      validator: (v) {
                        final d = double.tryParse(v ?? '');
                        return d == null || d <= 0 ? tr('Enter an amount more than 0') : null;
                      },
                    ),
                  ),
                ],
              ),
              if (rate != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                  child: Text(
                    tr('{rate} per litre', {'rate': rupee((rate * 100).round() / 100)}),
                    style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _billNo,
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [LengthLimitingTextInputFormatter(40)],
                decoration: InputDecoration(
                  labelText: tr('Bill no. (optional)'),
                  prefixIcon: const Icon(Icons.receipt_long_outlined),
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _notes,
                maxLength: 300,
                minLines: 1,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: tr('Note (optional)'),
                  prefixIcon: const Icon(Icons.sticky_note_2_outlined),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: LedgerKind.bunk.color.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline_rounded, color: LedgerKind.bunk.color, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        tr('Goes on credit to the petrol bunk and counts as a fuel expense.'),
                        style: const TextStyle(
                          color: Brand.navy,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              PrimaryButton(label: isEdit ? tr('Save changes') : tr('Save fuel'), loading: _saving, onPressed: _save),
            ],
          ),
        ),
      ),
    );
  }
}
