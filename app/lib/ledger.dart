import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'i18n.dart';
import 'orders.dart';
import 'theme.dart';

/// The record types the user manages (the "Parties" tab).
enum LedgerKind {
  // Order = order of the Contacts sections: mills first, then parties.
  supplier('suppliers', 'Mill', 'Mills', Icons.inventory_2_rounded, Color(0xFF2E5BFF)),
  customer('customers', 'Party', 'Parties', Icons.storefront_rounded, Brand.orange),
  driver('drivers', 'Driver', 'Drivers', Icons.badge_rounded, Color(0xFF12A150)),
  vehicle('vehicles', 'Vehicle', 'Vehicles', Icons.local_shipping_rounded, Brand.navy),
  warehouse('warehouses', 'Warehouse', 'Warehouses', Icons.warehouse_rounded, Color(0xFF7A4DD8)),
  bunk('bunks', 'Petrol bunk', 'Petrol bunks', Icons.local_gas_station_rounded, Color(0xFFD97706));

  const LedgerKind(this.path, this.singularEn, this.pluralEn, this.icon, this.color);
  final String path;
  final String singularEn;
  final String pluralEn;
  String get singular => tr(singularEn);
  String get plural => tr(pluralEn);
  final IconData icon;
  final Color color;

  /// Customers, suppliers, drivers and petrol bunks have a credit/debit account; vehicles and warehouses don't.
  bool get hasAccount => this == customer || this == supplier || this == driver || this == bunk;

  /// Shown with initials (people/businesses) rather than an icon.
  bool get hasInitials => this == customer || this == supplier || this == driver;
}

/// +919876543210 -> +91 98765 43210
String formatPhone(String? phone) {
  if (phone == null) return '';
  final m = RegExp(r'^\+91(\d{5})(\d{5})$').firstMatch(phone);
  return m == null ? phone : '+91 ${m[1]} ${m[2]}';
}

/// 10-digit local number for the edit form (+919876543210 -> 9876543210).
String localDigits(String? phone) {
  if (phone == null) return '';
  final d = phone.replaceAll(RegExp(r'\D'), '');
  return d.length > 10 ? d.substring(d.length - 10) : d;
}

Future<void> callNumber(String? phone) async {
  if (phone == null || phone.isEmpty) return;
  await launchUrl(Uri(scheme: 'tel', path: phone));
}

/// One record. Fields are kept as the API returns them; getters give typed access.
class LedgerEntry {
  final LedgerKind kind;
  final Map<String, dynamic> raw;
  LedgerEntry(this.kind, this.raw);

  String get id => raw['id'] as String;
  String? _s(String k) {
    final v = raw[k];
    return v is String && v.trim().isNotEmpty ? v : null;
  }

  // Customers / suppliers / drivers
  String get name => _s('name') ?? '';
  String? get phone => kind == LedgerKind.vehicle ? driverPhone : _s('phone');
  String? get address => _s('address');
  String? get notes => _s('notes');
  String? get licenseNo => _s('licenseNo');
  int get vehicleCount => (raw['vehicleCount'] as num?)?.toInt() ?? 0;
  /// Drivers: paid once for each day with at least one order.
  double get dailySalary => (raw['dailySalary'] as num?)?.toDouble() ?? 0;

  // Vehicles
  String get number => _s('number') ?? '';
  String? get type => _s('type');
  String? get capacity => _s('capacity');
  Map<String, dynamic>? get _driver => (raw['driver'] as Map?)?.cast<String, dynamic>();
  String? get driverId => _driver?['id'] as String?;
  String? get driverName => _driver?['name'] as String?;
  String? get driverPhone => _driver?['phone'] as String?;

  String get title => kind == LedgerKind.vehicle ? number : name;

  String get initials {
    if (!kind.hasInitials) return '';
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
  }

  /// Short secondary line for lists.
  String get subtitle {
    switch (kind) {
      case LedgerKind.vehicle:
        return [type, capacity, driverName != null ? tr('Driver: {name}', {'name': driverName}) : tr('No driver assigned')]
            .whereType<String>()
            .join(' · ');
      case LedgerKind.driver:
        return [
          formatPhone(phone),
          if (dailySalary > 0) tr('{amount}/day', {'amount': rupee(dailySalary)}),
          if (vehicleCount > 0) tr('{n} vehicle(s)', {'n': vehicleCount}),
        ].where((x) => x.isNotEmpty).join(' · ');
      case LedgerKind.warehouse:
      case LedgerKind.bunk:
        return address ?? (phone != null ? formatPhone(phone) : tr('No address added'));
      default:
        return formatPhone(phone);
    }
  }

  bool matches(String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return true;
    return [title, phone, address, type, driverName, licenseNo]
        .whereType<String>()
        .any((v) => v.toLowerCase().contains(s) || v.replaceAll(' ', '').toLowerCase().contains(s.replaceAll(' ', '')));
  }
}

class LedgerSummary {
  final int customers, suppliers, drivers, vehicles, warehouses, bunks, unassignedVehicles;
  const LedgerSummary({
    this.customers = 0,
    this.suppliers = 0,
    this.drivers = 0,
    this.vehicles = 0,
    this.warehouses = 0,
    this.bunks = 0,
    this.unassignedVehicles = 0,
  });

  factory LedgerSummary.fromJson(Map<String, dynamic> j) => LedgerSummary(
        customers: (j['customers'] as num?)?.toInt() ?? 0,
        suppliers: (j['suppliers'] as num?)?.toInt() ?? 0,
        drivers: (j['drivers'] as num?)?.toInt() ?? 0,
        vehicles: (j['vehicles'] as num?)?.toInt() ?? 0,
        warehouses: (j['warehouses'] as num?)?.toInt() ?? 0,
        bunks: (j['bunks'] as num?)?.toInt() ?? 0,
        unassignedVehicles: (j['unassignedVehicles'] as num?)?.toInt() ?? 0,
      );

  int count(LedgerKind k) => switch (k) {
        LedgerKind.customer => customers,
        LedgerKind.supplier => suppliers,
        LedgerKind.driver => drivers,
        LedgerKind.vehicle => vehicles,
        LedgerKind.warehouse => warehouses,
        LedgerKind.bunk => bunks,
      };
}

/// In-memory copy of the signed-in user's ledger, shared by Dashboard and Ledger tabs.
class LedgerStore extends ChangeNotifier {
  LedgerStore._();
  static final LedgerStore instance = LedgerStore._();

  final Map<LedgerKind, List<LedgerEntry>> _lists = {};
  final Map<LedgerKind, String?> errors = {};
  final Set<LedgerKind> _loading = {};
  LedgerSummary? summary;

  /// Profit & loss for the dashboard balance section: 'today', 'month', 'all'.
  Map<String, OrderTotals> pnl = {};

  List<LedgerEntry>? list(LedgerKind k) => _lists[k];
  bool isLoading(LedgerKind k) => _loading.contains(k);

  /// Forget everything (used on sign-out so the next user never sees old data).
  void reset() {
    _lists.clear();
    errors.clear();
    summary = null;
    pnl = {};
    notifyListeners();
  }

  Future<void> loadSummary() async {
    try {
      final data = await ApiClient.instance.ledgerSummary(today: isoDate(DateTime.now()));
      summary = LedgerSummary.fromJson((data['summary'] as Map).cast<String, dynamic>());
      final p = (data['pnl'] as Map?)?.cast<String, dynamic>() ?? {};
      pnl = {for (final e in p.entries) e.key: OrderTotals.fromJson((e.value as Map).cast<String, dynamic>())};
      notifyListeners();
    } catch (_) {}
  }

  Future<void> load(LedgerKind k) async {
    if (_loading.contains(k)) return;
    _loading.add(k);
    // Screens call this from initState; tell listeners after the current build
    // finishes (notifying mid-build is not allowed).
    scheduleMicrotask(notifyListeners);
    try {
      final items = await ApiClient.instance.ledgerList(k.path);
      _lists[k] = items.map((j) => LedgerEntry(k, j)).toList();
      errors[k] = null;
    } on ApiException catch (e) {
      errors[k] = e.message;
    } finally {
      _loading.remove(k);
      notifyListeners();
    }
  }

  Future<LedgerEntry> save(LedgerKind k, Map<String, dynamic> body, {String? id}) async {
    final api = ApiClient.instance;
    final json = id == null ? await api.ledgerCreate(k.path, body) : await api.ledgerUpdate(k.path, id, body);
    final entry = LedgerEntry(k, json);
    final list = _lists[k];
    if (list != null) {
      final i = list.indexWhere((e) => e.id == entry.id);
      if (i >= 0) {
        list[i] = entry;
      } else {
        list.add(entry);
      }
      list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    }
    notifyListeners();
    _afterChange(k);
    return entry;
  }

  Future<void> delete(LedgerEntry e) async {
    await ApiClient.instance.ledgerDelete(e.kind.path, e.id);
    _lists[e.kind]?.removeWhere((x) => x.id == e.id);
    notifyListeners();
    _afterChange(e.kind);
  }

  /// Drivers and vehicles reference each other (assigned driver, vehicle count),
  /// so refresh the other list too, plus the dashboard counts.
  void _afterChange(LedgerKind k) {
    loadSummary();
    if (k == LedgerKind.driver && _lists.containsKey(LedgerKind.vehicle)) load(LedgerKind.vehicle);
    if (k == LedgerKind.vehicle && _lists.containsKey(LedgerKind.driver)) load(LedgerKind.driver);
  }
}
