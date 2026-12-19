import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../i18n.dart';
import '../ledger.dart';
import '../orders.dart';
import '../theme.dart';
import '../widgets.dart';
import 'entry_picker.dart';

typedef _Ref = ({String id, String label});

/// Create or edit an order: supplier → customer, drop point, yarn (bundles),
/// vehicle & driver, charges, tax and commission.
class OrderFormScreen extends StatefulWidget {
  final Order? existing;
  const OrderFormScreen({super.key, this.existing});

  @override
  State<OrderFormScreen> createState() => _OrderFormScreenState();
}

class _OrderFormScreenState extends State<OrderFormScreen> {
  final _formKey = GlobalKey<FormState>();
  Order? get _e => widget.existing;

  late OrderMode _mode = _e?.mode ?? OrderMode.oneWay;
  late OrderStatus _status = _e?.status ?? OrderStatus.pending;
  late DateTime _date = _e == null ? DateTime.now() : parseIso(_e!.orderDate);

  // Selected links: (id, label). Pre-filled from the order when editing.
  late _Ref? _supplier = _ref(_e?.supplierId, _e?.supplierName);
  late _Ref? _vehicle = _ref(_e?.vehicleId, _e?.vehicleNumber);
  late _Ref? _driver = _ref(_e?.driverId, _e?.driverName);

  /// One card per party the trip delivers to.
  late final List<_DropForm> _drops = _e == null ? [_DropForm()] : [for (final d in _e!.drops) _DropForm.from(d)];

  late final _price = TextEditingController(text: _num(_e?.yarnPricePerKg));
  late final _margin = TextEditingController(text: _num(_e?.yarnProfitPerKg));
  // Loading and commission are typed per bundle; totals = all bundles × rate.
  // Older orders (totals only) open with total ÷ bundles.
  late final _loading = TextEditingController(text: _num(_e?.loadingPerBundle ?? _perBundle(_e?.loadingCharge)));
  late final _other = TextEditingController(text: _num(_e?.otherExpenses));
  late final _tax = TextEditingController(text: _num(_e?.taxPercent));
  late final _commission = TextEditingController(text: _num(_e?.commissionPerBundle ?? _perBundle(_e?.commission)));
  late final _notes = TextEditingController(text: _e?.notes);

  // Used to scroll to the first missing choice after a failed save.
  final _pickerKeys = {for (final k in [LedgerKind.supplier, LedgerKind.vehicle, LedgerKind.driver]) k: GlobalKey()};

  bool _saving = false;
  bool _submitted = false; // show "choose a …" errors only after the first save attempt
  String? _error;

  bool get isEdit => _e != null;

  static _Ref? _ref(String? id, String? label) => id == null ? null : (id: id, label: label ?? '');

  static String _num(double? v) {
    if (v == null || v == 0) return '';
    return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  }

  static double _val(TextEditingController c) => double.tryParse(c.text.trim()) ?? 0;

  /// Older order total → per-bundle rate (rounded to paise).
  double? _perBundle(double? total) {
    if (total == null || total == 0) return null;
    return (total / (_e?.bundles ?? 1) * 100).round() / 100;
  }

  /// All bundles of the order (loading and commission are per bundle of the whole trip).
  int get _bundleCount => _drops.fold(0, (s, d) => s + d.bundleCount);
  double get _totalKg => (_drops.fold(0.0, (s, d) => s + d.totalKg) * 1000).round() / 1000;
  double get _transportTotal => _drops.fold(0.0, (s, d) => s + d.transportTotal);
  double get _loadingTotal => perBundleTotal(_bundleCount, _val(_loading));
  double get _commissionTotal => perBundleTotal(_bundleCount, _val(_commission));

  /// "12 bundles × ₹60 = ₹720", shown under each per-bundle field.
  String? _perBundleHelp(int bundles, TextEditingController rate, double total, [String? extra]) {
    if (bundles <= 0 || _val(rate) <= 0) return extra;
    final calc = tr('{n} bundle(s) × {rate} = {total}', {'n': bundles, 'rate': rupee(_val(rate)), 'total': rupee(total)});
    return extra == null ? calc : '$calc · $extra';
  }

  List<TextEditingController> get _live => [_price, _margin, _loading, _other, _tax, _commission];

  void _changed() => setState(() {}); // live totals and profit preview

  @override
  void initState() {
    super.initState();
    for (final c in [..._live, for (final d in _drops) ...d.live]) {
      c.addListener(_changed);
    }
    // Drivers list: to auto-fill the driver when a vehicle is picked, and to show his salary per day.
    if (LedgerStore.instance.list(LedgerKind.driver) == null) LedgerStore.instance.load(LedgerKind.driver);
  }

  @override
  void dispose() {
    for (final c in [..._live, _notes]) {
      c.dispose();
    }
    for (final d in _drops) {
      d.dispose();
    }
    super.dispose();
  }

  void _addDrop() {
    final last = _drops.last;
    // Same yarn and rate as the previous party, usually.
    final d = _DropForm(kgPerBundle: last.kgPerBundle.text, transport: last.transport.text);
    for (final c in d.live) {
      c.addListener(_changed);
    }
    setState(() => _drops.add(d));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = d.pickerKey.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.1, duration: const Duration(milliseconds: 300));
    });
  }

  void _removeDrop(_DropForm d) {
    setState(() => _drops.remove(d));
    WidgetsBinding.instance.addPostFrameCallback((_) => d.dispose());
  }

  ProfitPreview get _preview => ProfitPreview.calc(
    mode: _mode,
    weightKg: _totalKg,
    dropWeights: [for (final d in _drops) d.totalKg],
    pricePerKg: _val(_price),
    profitPerKg: _val(_margin),
    transport: _transportTotal,
    // Older orders keep their per-order salary / diesel; new orders use the
    // driver's salary per day and fuel entered at the bunk.
    salary: _e?.driverSalary ?? 0,
    loading: _loadingTotal,
    diesel: _e?.dieselCharge ?? 0,
    other: _val(_other),
    taxPercent: _val(_tax),
    commissionTotal: _commissionTotal,
  );

  Future<void> _pick(LedgerKind kind) async {
    final current = switch (kind) {
      LedgerKind.supplier => _supplier,
      LedgerKind.vehicle => _vehicle,
      _ => _driver,
    };
    final e = await pickEntry(context, kind, selectedId: current?.id);
    if (e == null || !mounted) return;
    setState(() {
      final r = (id: e.id, label: e.title);
      switch (kind) {
        case LedgerKind.supplier:
          _supplier = r;
        case LedgerKind.vehicle:
          _vehicle = r;
          // Use the vehicle's assigned driver, if it has one.
          if (e.driverId != null) _driver = (id: e.driverId!, label: e.driverName ?? '');
        default:
          _driver = r;
      }
    });
  }

  Future<void> _pickForDrop(_DropForm d, LedgerKind kind) async {
    final current = kind == LedgerKind.customer ? d.customer : d.warehouse;
    final e = await pickEntry(context, kind, selectedId: current?.id);
    if (e == null || !mounted) return;
    setState(() {
      final r = (id: e.id, label: e.title);
      if (kind == LedgerKind.customer) {
        d.customer = r;
      } else {
        d.warehouse = r;
        // Start the drop area from the warehouse address if nothing is typed yet.
        if (d.drop.text.trim().isEmpty && e.address != null) d.drop.text = e.address!;
      }
    });
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d != null) setState(() => _date = d);
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _submitted = true;
    });
    final linksOk =
        _supplier != null && _vehicle != null && _driver != null && _drops.every((d) => d.customer != null);
    if (!_formKey.currentState!.validate() || !linksOk) {
      setState(
        () => _error = linksOk
            ? tr('Please fix the fields marked in red.')
            : tr('Choose a mill, party, vehicle and driver.'),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToFirstProblem());
      return;
    }
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final saved = await OrdersStore.instance.save({
        'orderDate': isoDate(_date),
        'mode': _mode.api,
        'status': _status.api,
        'supplierId': _supplier!.id,
        'vehicleId': _vehicle!.id,
        'driverId': _driver!.id,
        'drops': [for (final d in _drops) d.toJson()],
        'yarnPricePerKg': _val(_price),
        'yarnProfitPerKg': _mode == OrderMode.twoWay ? _val(_margin) : 0,
        // Kept only for older orders that had them (see _preview).
        'driverSalary': _e?.driverSalary ?? 0,
        'dieselCharge': _e?.dieselCharge ?? 0,
        'loadingPerBundle': _val(_loading),
        'otherExpenses': _val(_other),
        // GST on the yarn only. Two-way: on the party bill; one-way: on the yarn the party pays the mill.
        'taxPercent': _val(_tax),
        'commissionPerBundle': _val(_commission),
        'notes': _notes.text.trim(),
      }, id: _e?.id);
      nav.pop(saved);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            isEdit ? tr('Order {no} updated', {'no': saved.number}) : tr('Order {no} created', {'no': saved.number}),
          ),
        ),
      );
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Bring the top-most problem into view: a field with an error, or a required
  /// choice (mill, party, vehicle, driver) that hasn't been made.
  void _scrollToFirstProblem() {
    if (!mounted) return;
    final problems = <BuildContext>[];
    void visit(Element e) {
      if (e is StatefulElement && e.state is FormFieldState && (e.state as FormFieldState).hasError) problems.add(e);
      e.visitChildren(visit);
    }

    _formKey.currentContext?.visitChildElements(visit);
    final missing = <GlobalKey, Object?>{
      _pickerKeys[LedgerKind.supplier]!: _supplier,
      for (final d in _drops) d.pickerKey: d.customer,
      _pickerKeys[LedgerKind.vehicle]!: _vehicle,
      _pickerKeys[LedgerKind.driver]!: _driver,
    };
    for (final m in missing.entries) {
      final ctx = m.key.currentContext;
      if (m.value == null && ctx != null) problems.add(ctx);
    }
    if (problems.isEmpty) return;
    double top(BuildContext c) => (c.findRenderObject() as RenderBox).localToGlobal(Offset.zero).dy;
    problems.sort((a, b) => top(a).compareTo(top(b)));
    Scrollable.ensureVisible(
      problems.first,
      alignment: 0.15,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  // ---------------------------------------------------------------- UI pieces

  /// A titled white card that groups related fields.
  Widget _card(String title, IconData icon, List<Widget> children, {String? hint, Widget? trailing}) => Container(
    margin: const EdgeInsets.only(top: 14),
    padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: Brand.border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(color: Brand.orangeSoft, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 18, color: Brand.orange),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(color: Brand.navy, fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            if (hint != null)
              Text(
                hint,
                style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ?trailing,
          ],
        ),
        const SizedBox(height: 14),
        ...children,
      ],
    ),
  );

  static const _gap = SizedBox(height: 16);

  InputDecoration _dec(String label, {String? prefix, String? suffix, String? helper, String? hint, IconData? icon}) =>
      InputDecoration(
        labelText: label,
        hintText: hint,
        prefixText: prefix,
        prefixStyle: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontFamily: Brand.font),
        suffixText: suffix,
        helperText: helper,
        helperMaxLines: 2,
        errorMaxLines: 2,
        prefixIcon: icon == null ? null : Icon(icon),
        fillColor: Brand.background,
      );

  Widget _picker(
    LedgerKind kind,
    _Ref? value, {
    bool required = true,
    String? label,
    VoidCallback? onClear,
    Key? key,
    VoidCallback? onTap,
  }) {
    final missing = required && _submitted && value == null;
    return Material(
      key: key ?? _pickerKeys[kind],
      color: Brand.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: missing ? Brand.error : Brand.border, width: missing ? 1.4 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap ?? () => _pick(kind),
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 10, onClear != null && value != null ? 2 : 12, 10),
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
                      label ?? kind.singular,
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
              if (onClear != null && value != null)
                IconButton(
                  tooltip: tr('Remove'),
                  onPressed: onClear,
                  icon: const Icon(Icons.close_rounded, color: Brand.textMuted, size: 20),
                )
              else
                const Icon(Icons.unfold_more_rounded, color: Brand.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  /// Number field for money / weights. [decimals] limits digits after the point.
  Widget _amount(
    TextEditingController c,
    String label, {
    String? prefix = '₹ ',
    String? suffix,
    bool required = false,
    bool positive = false,
    int decimals = 2,
    double? max,
    String? helper,
  }) => TextFormField(
    controller: c,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    textInputAction: TextInputAction.next,
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
      TextInputFormatter.withFunction(
        (oldV, newV) => RegExp('^\\d{0,9}(\\.\\d{0,$decimals})?\$').hasMatch(newV.text) ? newV : oldV,
      ),
    ],
    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
    decoration: _dec(label, prefix: prefix, suffix: suffix, helper: helper),
    validator: (v) {
      final text = (v ?? '').trim();
      final d = double.tryParse(text);
      if (text.isEmpty) return required ? tr('Required') : null;
      if (d == null) return tr('Enter a number');
      if (positive && d <= 0) return tr('Must be more than 0');
      if (max != null && d > max) return tr('Must be {max} or less', {'max': _num(max)});
      return null;
    },
  );

  Widget _modeCard(OrderMode m) {
    final selected = _mode == m;
    return Expanded(
      child: Material(
        color: selected ? Brand.navy : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: selected ? Brand.navy : Brand.border, width: 1.4),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => setState(() => _mode = m),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(m.icon, color: selected ? Brand.orange : Brand.navy),
                    const Spacer(),
                    Icon(
                      selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                      color: selected ? Brand.orange : Brand.border,
                      size: 20,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  tr('{mode} profit', {'mode': m.label}),
                  style: TextStyle(
                    color: selected ? Colors.white : Brand.navy,
                    fontWeight: FontWeight.w800,
                    fontSize: 15.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  m.description,
                  style: TextStyle(
                    color: selected ? const Color(0xFFB8C2D9) : Brand.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Small selectable pill used for tax presets and commission direction.
  Widget _pill(String label, bool selected, VoidCallback onTap, {Color color = Brand.navy}) => Material(
    color: selected ? color : Colors.white,
    shape: StadiumBorder(side: BorderSide(color: selected ? color : Brand.border)),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text(
          label,
          style: TextStyle(color: selected ? Colors.white : Brand.navy, fontWeight: FontWeight.w700, fontSize: 13.5),
        ),
      ),
    ),
  );

  Widget _summaryRow(IconData icon, String label, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(12)),
    child: Row(
      children: [
        Icon(icon, color: Brand.navy, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 8),
        // Stays at the right edge; shrinks only if the number is very long.
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 170),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
        ),
      ],
    ),
  );

  /// One party of the trip: who, how much, transport rate, where, bill no.
  Widget _dropCard(int i, _DropForm d) {
    final many = _drops.length > 1;
    return _card(
      many ? tr('Party {n}', {'n': i + 1}) : tr('Party & drop'),
      LedgerKind.customer.icon,
      trailing: many
          ? IconButton(
              tooltip: tr('Remove this party'),
              visualDensity: VisualDensity.compact,
              onPressed: () => _removeDrop(d),
              icon: const Icon(Icons.delete_outline_rounded, color: Brand.error),
            )
          : null,
      [
        _picker(
          LedgerKind.customer,
          d.customer,
          key: d.pickerKey,
          label: tr('To party'),
          onTap: () => _pickForDrop(d, LedgerKind.customer),
        ),
        _gap,
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                controller: d.bundles,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                decoration: _dec(tr('Bundles')),
                validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0 ? tr('Required') : null,
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 16, 8, 0),
              child: Text('×', style: TextStyle(color: Brand.textMuted, fontSize: 20, fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: _amount(
                d.kgPerBundle,
                tr('Kg per bundle'),
                prefix: null,
                suffix: 'kg',
                required: true,
                positive: true,
                decimals: 3,
              ),
            ),
          ],
        ),
        if (d.totalKg > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(
              tr('= {kg} for this party', {'kg': kg(d.totalKg)}),
              style: const TextStyle(color: Brand.navy, fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        _gap,
        _amount(
          d.transport,
          tr('Transport charge per bundle'),
          suffix: tr('/ bundle'),
          required: true,
          helper: _perBundleHelp(d.bundleCount, d.transport, d.transportTotal, tr('paid by the party')),
        ),
        _gap,
        _picker(
          LedgerKind.warehouse,
          d.warehouse,
          key: d.warehouseKey,
          required: false,
          label: tr('Warehouse (optional)'),
          onTap: () => _pickForDrop(d, LedgerKind.warehouse),
          onClear: () => setState(() => d.warehouse = null),
        ),
        _gap,
        TextFormField(
          controller: d.drop,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          maxLength: 120,
          decoration: _dec(tr('Drop area (supplied to)'), hint: tr('e.g. Tiruppur, Kumaran Road')).copyWith(counterText: ''),
          // A chosen warehouse is enough; otherwise say where the goods go.
          validator: (v) =>
              (v ?? '').trim().isEmpty && d.warehouse == null ? tr('Enter the drop area or choose a warehouse') : null,
        ),
        _gap,
        TextFormField(
          controller: d.billNo,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.next,
          inputFormatters: [LengthLimitingTextInputFormatter(40)],
          style: const TextStyle(fontWeight: FontWeight.w700),
          decoration: _dec(tr('Bill no. (optional)'), hint: tr('e.g. INV-1042'), icon: Icons.tag_rounded),
        ),
        _gap,
        TextFormField(
          controller: d.challanNo,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.next,
          inputFormatters: [LengthLimitingTextInputFormatter(40)],
          style: const TextStyle(fontWeight: FontWeight.w700),
          decoration: _dec(tr('Challan no. (optional)'), hint: tr('e.g. DC-215'), icon: Icons.receipt_outlined),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _preview;
    final twoWay = _mode == OrderMode.twoWay;
    final weight = _totalKg;
    final taxPercent = _val(_tax);

    return Scaffold(
      appBar: AppBar(title: Text(isEdit ? tr('Edit order {no}', {'no': _e!.number}) : tr('New order'))),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              Expanded(
                child: FormScroll(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    // ---------- Mode ----------
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [_modeCard(OrderMode.oneWay), const SizedBox(width: 12), _modeCard(OrderMode.twoWay)],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // ---------- Date ----------
                    Material(
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: Brand.border),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _pickDate,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                          child: Row(
                            children: [
                              const Icon(Icons.event_rounded, color: Brand.textMuted),
                              const SizedBox(width: 12),
                              Flexible(
                                child: Text(
                                  tr('Order date'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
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
                    if (_error != null) ...[const SizedBox(height: 12), ErrorBanner(_error!)],

                    // ---------- Mill ----------
                    _card(tr('Mill'), LedgerKind.supplier.icon, [
                      _picker(LedgerKind.supplier, _supplier, label: tr('From mill')),
                    ]),

                    // ---------- Parties (one card per drop) ----------
                    for (var i = 0; i < _drops.length; i++) _dropCard(i, _drops[i]),
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: OutlinedButton.icon(
                        onPressed: _drops.length >= 10 ? null : _addDrop,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Brand.orange,
                          side: const BorderSide(color: Brand.orange, width: 1.2),
                          minimumSize: const Size.fromHeight(48),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        icon: const Icon(Icons.add_location_alt_rounded),
                        label: Text(
                          tr('Add another party (same trip)'),
                          style: const TextStyle(fontWeight: FontWeight.w700, fontFamily: Brand.font),
                        ),
                      ),
                    ),

                    // ---------- Yarn ----------
                    _card(tr('Yarn'), Icons.inventory_2_rounded, [
                      _summaryRow(
                        Icons.scale_rounded,
                        _drops.length > 1
                            ? tr('Total yarn ({n} parties)', {'n': _drops.length})
                            : tr('Total yarn weight'),
                        kg(weight),
                      ),
                      _gap,
                      _amount(
                        _price,
                        tr('Yarn price per kg'),
                        suffix: tr('/ kg'),
                        helper: weight > 0 && _val(_price) > 0
                            ? tr('Yarn value: {amount}', {'amount': rupee(p.yarnCost)})
                            : null,
                      ),
                      if (twoWay) ...[
                        _gap,
                        _amount(
                          _margin,
                          tr('Your profit per kg'),
                          suffix: tr('/ kg'),
                          required: true,
                          positive: true,
                          helper: weight > 0 && _val(_margin) > 0
                              ? tr('Yarn profit: {amount}', {'amount': rupee(p.yarnProfit)})
                              : tr('Fixed profit you add on every kg'),
                        ),
                      ],
                    ]),

                    // ---------- Vehicle & driver ----------
                    _card(tr('Vehicle & driver'), Icons.local_shipping_rounded, [
                      _picker(LedgerKind.vehicle, _vehicle),
                      _gap,
                      _picker(LedgerKind.driver, _driver),
                      const SizedBox(height: 8),
                      _DriverSalaryNote(driverId: _driver?.id),
                      _gap,
                      _amount(
                        _loading,
                        tr('Loading charge per bundle (optional)'),
                        suffix: tr('/ bundle'),
                        helper: _perBundleHelp(_bundleCount, _loading, _loadingTotal, tr('paid to the driver')),
                      ),
                      _gap,
                      _amount(_other, tr('Other expenses (optional)'), helper: tr('Toll, unloading…')),
                      if ((_e?.dieselCharge ?? 0) > 0 || (_e?.driverSalary ?? 0) > 0) ...[
                        const SizedBox(height: 10),
                        Text(
                          tr('This older order keeps its trip salary {s} and diesel {d}.', {
                            's': rupee(_e!.driverSalary),
                            'd': rupee(_e!.dieselCharge),
                          }),
                          style: const TextStyle(color: Brand.textMuted, fontSize: 12.5),
                        ),
                      ],
                    ]),

                    // ---------- Tax on yarn (never transport) ----------
                    _card(tr('Tax on yarn'), Icons.receipt_long_rounded, hint: tr('Optional'), [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final rate in const [0, 5, 12, 18])
                            _pill(
                              rate == 0 ? tr('No tax') : '$rate%',
                              taxPercent == rate,
                              () => setState(() => _tax.text = rate == 0 ? '' : '$rate'),
                            ),
                        ],
                      ),
                      _gap,
                      _amount(
                        _tax,
                        tr('Tax (GST) %'),
                        prefix: null,
                        suffix: '%',
                        max: 100,
                        helper: taxPercent <= 0
                            ? tr('Only on the yarn, not on transport. Not counted as profit.')
                            : twoWay
                            ? tr('Tax {tax} on the yarn value of {value}', {
                                'tax': rupee(p.tax),
                                'value': rupee(p.yarnCost + p.yarnProfit),
                              })
                            : tr('GST {tax} on the yarn ({value}) the party pays the mill. Not on transport.', {
                                'tax': rupee(p.yarnTax),
                                'value': rupee(p.yarnCost),
                              }),
                      ),
                    ]),

                    // ---------- Commission ----------
                    _card(tr('Commission from mill'), Icons.percent_rounded, hint: tr('Optional'), [
                      _amount(
                        _commission,
                        tr('Commission per bundle'),
                        suffix: tr('/ bundle'),
                        helper:
                            _perBundleHelp(_bundleCount, _commission, _commissionTotal, tr('added to the mill’s account')) ??
                            tr('Leave empty if this order has no commission'),
                      ),
                    ]),

                    // ---------- Tracking ----------
                    _card(tr('Tracking'), Icons.timeline_rounded, [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final s in OrderStatus.values.where((s) => s != OrderStatus.cancelled || isEdit))
                            ChoiceChip(
                              avatar: Icon(s.icon, size: 18, color: _status == s ? Colors.white : s.color),
                              label: Text(s.label),
                              selected: _status == s,
                              onSelected: (_) => setState(() => _status = s),
                              selectedColor: s.color,
                              backgroundColor: Colors.white,
                              side: BorderSide(color: _status == s ? s.color : Brand.border),
                              labelStyle: TextStyle(
                                fontFamily: Brand.font,
                                fontWeight: FontWeight.w700,
                                color: _status == s ? Colors.white : Brand.navy,
                              ),
                              showCheckmark: false,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                        ],
                      ),
                      _gap,
                      TextFormField(
                        controller: _notes,
                        maxLines: 3,
                        minLines: 1,
                        maxLength: 500,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: _dec(
                          tr('Notes (optional)'),
                          icon: Icons.sticky_note_2_outlined,
                        ).copyWith(counterText: ''),
                      ),
                    ]),
                  ],
                ),
              ),
              // ---------- Live profit + save ----------
              _ProfitBar(
                preview: p,
                twoWay: twoWay,
                saving: _saving,
                label: isEdit ? tr('Save changes') : tr('Create order'),
                onSave: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfitBar extends StatelessWidget {
  final ProfitPreview preview;
  final bool twoWay, saving;
  final String label;
  final VoidCallback onSave;
  const _ProfitBar({
    required this.preview,
    required this.twoWay,
    required this.saving,
    required this.label,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final loss = p.profit < 0;
    final color = loss ? Brand.error : Brand.success;
    const muted = TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w600);

    // Keyboard open: one slim line, so the fields being typed in stay visible.
    if (MediaQuery.viewInsetsOf(context).bottom > 0) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: Brand.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                p.tax > 0
                    ? tr('Party pays {total} (incl. tax {tax})', {'total': rupee(p.billWithTax), 'tax': rupee(p.tax)})
                    : tr('Party bill {amount}', {'amount': rupee(p.customerBill)}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 170),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '${loss ? tr('Loss') : tr('Profit')} ${rupee(p.profit.abs())}',
                  style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      );
    }
    final parts = [
      tr('Transport {t}', {'t': signedRupee(p.transportProfit)}),
      if (twoWay) tr('Yarn {y}', {'y': signedRupee(p.yarnProfit)}),
      if (p.commission != 0) tr('Commission {c}', {'c': signedRupee(p.commission)}),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Brand.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(parts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
                    const SizedBox(height: 2),
                    Text(
                      p.tax > 0
                          ? tr('Party pays {total} (incl. tax {tax})', {
                              'total': rupee(p.billWithTax),
                              'tax': rupee(p.tax),
                            })
                          : tr('Party bill {amount}', {'amount': rupee(p.customerBill)}),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      loss ? tr('Loss') : tr('Profit'),
                      style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12.5),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        rupee(p.profit.abs()),
                        style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 22),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          PrimaryButton(label: label, loading: saving, onPressed: onSave),
        ],
      ),
    );
  }
}

/// The fields of one party (drop) in the order form.
class _DropForm {
  String? id; // existing drop: keeps its yarn payment status
  _Ref? customer;
  _Ref? warehouse;
  final TextEditingController bundles, kgPerBundle, drop, billNo, challanNo, transport;
  final pickerKey = GlobalKey();
  final warehouseKey = GlobalKey();

  _DropForm({
    this.id,
    this.customer,
    this.warehouse,
    String? bundles,
    String? kgPerBundle,
    String? drop,
    String? billNo,
    String? challanNo,
    String? transport,
  }) : bundles = TextEditingController(text: bundles),
       kgPerBundle = TextEditingController(text: kgPerBundle),
       drop = TextEditingController(text: drop),
       billNo = TextEditingController(text: billNo),
       challanNo = TextEditingController(text: challanNo),
       transport = TextEditingController(text: transport);

  /// From a saved drop. Older orders (weight only) open as 1 bundle of the full
  /// weight; older totals open as total ÷ bundles.
  factory _DropForm.from(OrderDrop d) {
    String n(double? v) => v == null || v == 0 ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toString());
    final rate = d.transportPerBundle ?? (d.transportCharge == 0 ? null : (d.transportCharge / (d.bundles ?? 1) * 100).round() / 100);
    return _DropForm(
      id: d.id,
      customer: d.customerId == null ? null : (id: d.customerId!, label: d.customerName),
      warehouse: d.warehouseId == null ? null : (id: d.warehouseId!, label: d.warehouseName ?? ''),
      bundles: '${d.bundles ?? 1}',
      kgPerBundle: n(d.kgPerBundle ?? d.weightKg),
      drop: d.dropArea,
      billNo: d.billNo,
      challanNo: d.challanNo,
      transport: n(rate),
    );
  }

  List<TextEditingController> get live => [bundles, kgPerBundle, transport];

  int get bundleCount => int.tryParse(bundles.text.trim()) ?? 0;
  double get _kg => double.tryParse(kgPerBundle.text.trim()) ?? 0;
  double get _rate => double.tryParse(transport.text.trim()) ?? 0;

  /// bundles × kg per bundle (rounded to grams, same as the server).
  double get totalKg => (bundleCount * _kg * 1000).round() / 1000;
  double get transportTotal => perBundleTotal(bundleCount, _rate);

  Map<String, dynamic> toJson() => {
    'id': ?id,
    'customerId': customer!.id,
    'warehouseId': warehouse?.id,
    'dropArea': drop.text.trim(),
    'bundles': bundleCount,
    'kgPerBundle': _kg,
    'transportPerBundle': _rate,
    'billNo': billNo.text.trim(),
    'challanNo': challanNo.text.trim(),
  };

  void dispose() {
    for (final c in [bundles, kgPerBundle, drop, billNo, challanNo, transport]) {
      c.dispose();
    }
  }
}

/// "Salary ₹800 / day — once a day, however many trips." under the driver picker.
class _DriverSalaryNote extends StatelessWidget {
  final String? driverId;
  const _DriverSalaryNote({required this.driverId});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: LedgerStore.instance,
    builder: (context, _) {
      final d = LedgerStore.instance.list(LedgerKind.driver)?.where((x) => x.id == driverId).firstOrNull;
      final rate = d?.dailySalary ?? 0;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline_rounded, size: 18, color: Brand.navy),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                driverId == null
                    ? tr('Driver salary is per day, not per trip. Fuel is added separately.')
                    : rate > 0
                    ? tr('Salary {amount} / day: counted once a day, however many trips. Fuel is added separately.', {
                        'amount': rupee(rate),
                      })
                    : tr('Set this driver’s salary per day in Contacts → Drivers. Fuel is added separately.'),
                style: const TextStyle(color: Brand.navy, fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.35),
              ),
            ),
          ],
        ),
      );
    },
  );
}
