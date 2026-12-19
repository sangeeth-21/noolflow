import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../ledger.dart';
import '../theme.dart';
import '../widgets.dart';
import '../i18n.dart';

const vehicleTypes = ['Truck', 'Lorry', 'Mini truck', 'Tempo', 'Trailer', 'Container', 'Tanker', 'Pickup', 'Other'];

/// Add or edit a customer, supplier, driver or vehicle.
class EntryFormScreen extends StatefulWidget {
  final LedgerKind kind;
  final LedgerEntry? existing;
  const EntryFormScreen({super.key, required this.kind, this.existing});

  @override
  State<EntryFormScreen> createState() => _EntryFormScreenState();
}

class _EntryFormScreenState extends State<EntryFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _phone = TextEditingController(text: localDigits(widget.existing?.raw['phone'] as String?));
  late final _address = TextEditingController(text: widget.existing?.address);
  late final _license = TextEditingController(text: widget.existing?.licenseNo);
  late final _number = TextEditingController(text: widget.existing?.number);
  late final _capacity = TextEditingController(text: widget.existing?.capacity);
  late final _notes = TextEditingController(text: widget.existing?.notes);
  late final _salary = TextEditingController(text: _num(widget.existing?.dailySalary));
  late String? _type = widget.existing?.type;
  late String? _driverId = widget.existing?.driverId;

  bool _saving = false;
  String? _error;

  static String _num(double? v) =>
      v == null || v == 0 ? '' : (v == v.roundToDouble() ? v.toInt().toString() : v.toString());

  LedgerKind get kind => widget.kind;
  bool get isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    if (kind == LedgerKind.vehicle && LedgerStore.instance.list(LedgerKind.driver) == null) {
      LedgerStore.instance.load(LedgerKind.driver);
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _address, _license, _number, _capacity, _notes, _salary]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _body() {
    String? t(TextEditingController c) => c.text.trim();
    switch (kind) {
      case LedgerKind.vehicle:
        return {
          'number': t(_number),
          'type': _type ?? '',
          'capacity': t(_capacity),
          'driverId': _driverId,
          'notes': t(_notes),
        };
      case LedgerKind.driver:
        return {
          'name': t(_name),
          'phone': '+91${_phone.text}',
          'licenseNo': t(_license),
          'dailySalary': double.tryParse(_salary.text) ?? 0,
          'address': t(_address),
          'notes': t(_notes),
        };
      case LedgerKind.warehouse:
      case LedgerKind.bunk:
        // Phone is optional for a warehouse or petrol bunk.
        return {
          'name': t(_name),
          'phone': _phone.text.isEmpty ? '' : '+91${_phone.text}',
          'address': t(_address),
          'notes': t(_notes),
        };
      default:
        return {'name': t(_name), 'phone': '+91${_phone.text}', 'address': t(_address), 'notes': t(_notes)};
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final saved = await LedgerStore.instance.save(kind, _body(), id: widget.existing?.id);
      nav.pop(saved);
      messenger.showSnackBar(SnackBar(content: Text(isEdit ? tr('{kind} updated', {'kind': kind.singular}) : tr('{kind} added', {'kind': kind.singular}))));
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------- Field builders ----------

  Widget _gap() => const SizedBox(height: 14);

  Widget _nameField() => TextFormField(
        controller: _name,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: kind == LedgerKind.driver ? tr('Driver name') : tr('{kind} name', {'kind': kind.singular}),
          prefixIcon: Icon(switch (kind) {
            LedgerKind.driver => Icons.person_outline_rounded,
            LedgerKind.warehouse => Icons.warehouse_outlined,
            LedgerKind.bunk => Icons.local_gas_station_outlined,
            _ => Icons.business_rounded,
          }),
        ),
        validator: (v) => (v ?? '').trim().isEmpty ? tr('Enter a name') : null,
      );

  Widget _phoneField({bool optional = false}) => TextFormField(
        controller: _phone,
        keyboardType: TextInputType.phone,
        textInputAction: TextInputAction.next,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
        style: const TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.5),
        decoration: InputDecoration(
          labelText: optional ? tr('Contact number (optional)') : tr('Mobile number'),
          prefixIcon: Icon(Icons.phone_iphone_rounded),
          prefixText: '+91  ',
          prefixStyle: TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontFamily: Brand.font),
        ),
        validator: (v) {
          final d = v ?? '';
          if (d.isEmpty) return optional ? null : tr('Enter a mobile number');
          if (d.length != 10 || !RegExp(r'^[6-9]').hasMatch(d)) return tr('Enter a valid 10-digit mobile number');
          return null;
        },
      );

  Widget _addressField() => TextFormField(
        controller: _address,
        textCapitalization: TextCapitalization.sentences,
        minLines: 2,
        maxLines: 4,
        maxLength: 300,
        decoration: InputDecoration(
          labelText: tr('Address'),
          alignLabelWithHint: true,
          prefixIcon: Padding(padding: EdgeInsets.only(bottom: 22), child: Icon(Icons.location_on_outlined)),
          counterText: '',
        ),
      );

  Widget _notesField() => TextFormField(
        controller: _notes,
        textCapitalization: TextCapitalization.sentences,
        minLines: 1,
        maxLines: 4,
        maxLength: 500,
        decoration: InputDecoration(
          labelText: tr('Notes (optional)'),
          prefixIcon: Icon(Icons.sticky_note_2_outlined),
          counterText: '',
        ),
      );

  List<Widget> _vehicleFields() {
    final drivers = LedgerStore.instance.list(LedgerKind.driver) ?? const <LedgerEntry>[];
    // Keep the current selection valid even if the driver list hasn't loaded yet.
    final hasSelected = _driverId == null || drivers.any((d) => d.id == _driverId);
    return [
      TextFormField(
        controller: _number,
        textCapitalization: TextCapitalization.characters,
        textInputAction: TextInputAction.next,
        inputFormatters: [LengthLimitingTextInputFormatter(20)],
        style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1),
        decoration: InputDecoration(
          labelText: tr('Vehicle number'),
          hintText: tr('TN 01 AB 1234'),
          prefixIcon: Icon(Icons.pin_outlined),
        ),
        validator: (v) => (v ?? '').trim().length < 2 ? tr('Enter the vehicle number') : null,
      ),
      const SizedBox(height: 18),
      Text(tr('Vehicle type'), style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final t in vehicleTypes)
            ChoiceChip(
              label: Text(tr(t)),
              selected: _type == t,
              onSelected: (s) => setState(() => _type = s ? t : null),
              selectedColor: Brand.orange,
              backgroundColor: Colors.white,
              side: BorderSide(color: _type == t ? Brand.orange : Brand.border),
              labelStyle: TextStyle(
                fontFamily: Brand.font,
                fontWeight: FontWeight.w600,
                color: _type == t ? Colors.white : Brand.navy,
              ),
              showCheckmark: false,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
        ],
      ),
      const SizedBox(height: 18),
      TextFormField(
        controller: _capacity,
        textInputAction: TextInputAction.next,
        inputFormatters: [LengthLimitingTextInputFormatter(40)],
        decoration: InputDecoration(
          labelText: tr('Capacity (optional)'),
          hintText: tr('e.g. 10 tons'),
          prefixIcon: Icon(Icons.scale_outlined),
        ),
      ),
      _gap(),
      ListenableBuilder(
        listenable: LedgerStore.instance,
        builder: (context, _) => DropdownButtonFormField<String?>(
          initialValue: hasSelected ? _driverId : null,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('Assigned driver'),
            prefixIcon: const Icon(Icons.badge_outlined),
            helperText: drivers.isEmpty ? tr('Add drivers in Ledger → Drivers to assign one') : null,
          ),
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(tr('No driver'))),
            for (final d in drivers)
              DropdownMenuItem<String?>(
                value: d.id,
                child: Text('${d.name}  ·  ${formatPhone(d.phone)}', overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) => setState(() => _driverId = v),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final List<Widget> fields = switch (kind) {
      LedgerKind.vehicle => [..._vehicleFields(), _gap(), _notesField()],
      LedgerKind.driver => [
          _nameField(),
          _gap(),
          _phoneField(),
          _gap(),
          TextFormField(
            controller: _license,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            inputFormatters: [LengthLimitingTextInputFormatter(40)],
            decoration: InputDecoration(
              labelText: tr('Driving licence number (optional)'),
              prefixIcon: Icon(Icons.credit_card_outlined),
            ),
          ),
          _gap(),
          TextFormField(
            controller: _salary,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              TextInputFormatter.withFunction((o, n) => RegExp(r'^\d{0,7}(\.\d{0,2})?$').hasMatch(n.text) ? n : o),
            ],
            decoration: InputDecoration(
              labelText: tr('Salary per day (optional)'),
              helperText: tr('Paid once for each day with a trip, however many trips.'),
              helperMaxLines: 2,
              prefixText: '₹ ',
              prefixIcon: const Icon(Icons.today_outlined),
            ),
          ),
          _gap(),
          _addressField(),
          _gap(),
          _notesField(),
        ],
      LedgerKind.warehouse || LedgerKind.bunk => [
          _nameField(),
          _gap(),
          _addressField(),
          _gap(),
          _phoneField(optional: true),
          _gap(),
          _notesField(),
        ],
      _ => [_nameField(), _gap(), _phoneField(), _gap(), _addressField(), _gap(), _notesField()],
    };

    return Scaffold(
      appBar: AppBar(title: Text(isEdit ? tr('Edit {kind}', {'kind': kind.singular.toLowerCase()}) : tr('Add {kind}', {'kind': kind.singular.toLowerCase()}))),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: FormScroll(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            children: [
              Row(children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: kind.color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
                  child: Icon(kind.icon, color: kind.color, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    isEdit ? tr('Update the details below.') : tr('Fill in the details. You can edit them any time.'),
                    style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500, height: 1.4),
                  ),
                ),
              ]),
              const SizedBox(height: 22),
              if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 16)],
              ...fields,
              const SizedBox(height: 28),
              PrimaryButton(
                label: isEdit ? tr('Save changes') : tr('Add {kind}', {'kind': kind.singular.toLowerCase()}),
                loading: _saving,
                onPressed: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
