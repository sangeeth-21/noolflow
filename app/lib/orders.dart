import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'accounts.dart';
import 'api.dart';
import 'i18n.dart';
import 'ledger.dart';
import 'theme.dart';

// ---------------------------------------------------------------------------
// Formatting
// ---------------------------------------------------------------------------

final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);
final _inr0 = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
final _num = NumberFormat.decimalPattern('en_IN');

/// ₹1,50,075 or ₹2,501.25 (decimals only when needed).
String rupee(num v) => (v == v.roundToDouble() ? _inr0 : _inr).format(v);

/// +₹3,000 / −₹500
String signedRupee(num v) => v < 0 ? '−${rupee(-v)}' : '+${rupee(v)}';

/// 1,000.5 kg
String kg(num v) => '${_num.format(v)} kg';

String isoDate(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
DateTime parseIso(String s) => DateTime.parse(s);
String prettyDate(String iso) => DateFormat('d MMM yyyy', Lang.instance.code).format(parseIso(iso));
String shortDate(String iso) => DateFormat('d MMM', Lang.instance.code).format(parseIso(iso));
String _fmt(String pattern, DateTime d) => DateFormat(pattern, Lang.instance.code).format(d);

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

enum OrderMode {
  oneWay('one_way', 'One way', 'Transport profit only', Icons.arrow_forward_rounded),
  twoWay('two_way', 'Two way', 'Transport + yarn profit', Icons.sync_alt_rounded);

  const OrderMode(this.api, this.labelEn, this.descriptionEn, this.icon);
  final String api, labelEn, descriptionEn;
  String get label => tr(labelEn);
  String get description => tr(descriptionEn);
  final IconData icon;
  static OrderMode from(String s) => values.firstWhere((m) => m.api == s, orElse: () => oneWay);
}

enum OrderStatus {
  pending('pending', 'Pending', Icons.schedule_rounded, Color(0xFFB7791F)),
  inTransit('in_transit', 'In transit', Icons.local_shipping_rounded, Color(0xFF2E5BFF)),
  delivered('delivered', 'Delivered', Icons.check_circle_rounded, Brand.success),
  cancelled('cancelled', 'Cancelled', Icons.cancel_rounded, Brand.textMuted);

  const OrderStatus(this.api, this.labelEn, this.icon, this.color);
  final String api, labelEn;
  String get label => tr(labelEn);
  final IconData icon;
  final Color color;
  static OrderStatus from(String s) => values.firstWhere((m) => m.api == s, orElse: () => pending);
}

double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

/// One drop of an order: the part of the yarn delivered to one party.
class OrderDrop {
  final Map<String, dynamic> raw;
  final OrderMode mode;
  OrderDrop(this.raw, this.mode);

  String? get id => raw['id'] as String?;
  int get seq => (raw['seq'] as num?)?.toInt() ?? 1;
  Map<String, dynamic> get _customer => (raw['customer'] as Map).cast<String, dynamic>();
  String? get customerId => _customer['id'] as String?;
  String get customerName => _customer['name'] as String;
  int? get bundles => (raw['bundles'] as num?)?.toInt();
  double? get kgPerBundle => (raw['kgPerBundle'] as num?)?.toDouble();
  double get weightKg => _d(raw['weightKg']);
  String? get dropArea => (raw['dropArea'] as String?)?.trim().isEmpty ?? true ? null : raw['dropArea'] as String;
  Map<String, dynamic>? get _warehouse => (raw['warehouse'] as Map?)?.cast<String, dynamic>();
  String? get warehouseId => _warehouse?['id'] as String?;
  String? get warehouseName => _warehouse?['name'] as String?;
  String? get billNo => (raw['billNo'] as String?)?.trim().isEmpty ?? true ? null : raw['billNo'] as String;
  /// Delivery challan no. (entered when the goods are delivered).
  String? get challanNo => (raw['challanNo'] as String?)?.trim().isEmpty ?? true ? null : raw['challanNo'] as String;
  double? get transportPerBundle => (raw['transportPerBundle'] as num?)?.toDouble();
  double get transportCharge => _d(raw['transportCharge']);
  double get yarnCost => _d(raw['yarnCost']);
  double get yarnProfit => _d(raw['yarnProfit']);
  double get bill => _d(raw['bill']);
  double get taxAmount => _d(raw['taxAmount']);
  double get billWithTax => _d(raw['billWithTax']);

  /// "Warehouse · drop area", whichever are set.
  String? get dropText {
    final parts = [warehouseName, dropArea].whereType<String>().where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// "10 × 50 kg" (or the weight for older orders).
  String get yarnShort => bundles != null && kgPerBundle != null ? '$bundles × ${kg(kgPerBundle!)}' : kg(weightKg);

  // One-way: yarn (+ GST on it) this party pays the mill directly.
  Map<String, dynamic>? get _yarnPayment => (raw['yarnPayment'] as Map?)?.cast<String, dynamic>();
  bool get hasYarnPayment => _yarnPayment != null;
  double get yarnDue => _d(_yarnPayment?['amount']);
  double get yarnValue => _d(_yarnPayment?['yarnValue']);
  double get yarnTax => _d(_yarnPayment?['tax']);
  bool get yarnPaid => _yarnPayment?['status'] == 'paid';
  DateTime? get yarnPaidAt {
    final t = (_yarnPayment?['paidAt'] as num?)?.toInt();
    return t == null ? null : DateTime.fromMillisecondsSinceEpoch(t * 1000);
  }
  /// Paid so far (in one go or in parts) and what is still due.
  double get yarnPaidSoFar => _d(_yarnPayment?['paid']);
  double get yarnBalance => _yarnPayment?['balance'] == null ? (yarnPaid ? 0 : yarnDue) : _d(_yarnPayment?['balance']);
  bool get yarnPartial => !yarnPaid && yarnPaidSoFar > 0;
  /// Every payment towards it, oldest first.
  List<YarnPay> get yarnPayments => [
        for (final p in (_yarnPayment?['payments'] as List?) ?? const []) YarnPay((p as Map).cast<String, dynamic>()),
      ];
}

/// One payment a party made to the mill towards a drop's yarn (full or a part).
class YarnPay {
  final Map<String, dynamic> raw;
  YarnPay(this.raw);
  String get id => raw['id'] as String;
  double get amount => _d(raw['amount']);
  String get date => raw['date'] as String;
  String get method => raw['method'] as String? ?? 'other';
  String? get note => (raw['note'] as String?)?.trim().isEmpty ?? true ? null : raw['note'] as String;
}

class Order {
  final Map<String, dynamic> raw;
  Order(this.raw);

  /// The parties this order delivers to (one or more). Orders saved before
  /// drops existed come back with one drop built from the order itself.
  List<OrderDrop> get drops {
    final list = raw['drops'] as List?;
    if (list != null && list.isNotEmpty) {
      return [for (final d in list) OrderDrop((d as Map).cast<String, dynamic>(), mode)];
    }
    return [
      OrderDrop({
        'seq': 1,
        'customer': raw['customer'],
        'bundles': raw['bundles'],
        'kgPerBundle': raw['kgPerBundle'],
        'weightKg': raw['yarnWeightKg'],
        'dropArea': raw['dropArea'],
        'warehouse': raw['warehouse'],
        'billNo': raw['billNo'],
        'transportPerBundle': raw['transportPerBundle'],
        'transportCharge': raw['transportCharge'],
        'yarnCost': raw['yarnCost'],
        'yarnProfit': raw['yarnProfit'],
        'bill': raw['customerBill'],
        'taxAmount': raw['taxAmount'],
        'billWithTax': raw['billWithTax'] ?? raw['customerBill'],
        'yarnPayment': raw['yarnPayment'],
      }, mode),
    ];
  }

  bool get multiDrop => drops.length > 1;

  /// "Lakshmi Tex + Murugan Knits"
  String get partyNames => drops.map((d) => d.customerName).join(' + ');

  /// Where every drop goes ("Kumaran Road · Avinashi Road"), or null when none is set.
  String? get dropsText {
    final t = drops.map((d) => d.dropText).whereType<String>().toSet().join(' · ');
    return t.isEmpty ? null : t;
  }

  String get id => raw['id'] as String;
  int get orderNo => (raw['orderNo'] as num).toInt();
  String get orderDate => raw['orderDate'] as String;
  OrderMode get mode => OrderMode.from(raw['mode'] as String);
  OrderStatus get status => OrderStatus.from(raw['status'] as String);

  Map<String, dynamic> _ref(String k) => (raw[k] as Map).cast<String, dynamic>();
  String? get supplierId => _ref('supplier')['id'] as String?;
  String get supplierName => _ref('supplier')['name'] as String;
  String? get customerId => _ref('customer')['id'] as String?;
  String get customerName => _ref('customer')['name'] as String;
  String? get vehicleId => _ref('vehicle')['id'] as String?;
  String get vehicleNumber => _ref('vehicle')['number'] as String;
  String? get driverId => _ref('driver')['id'] as String?;
  String get driverName => _ref('driver')['name'] as String;

  double get yarnWeightKg => _d(raw['yarnWeightKg']);
  int? get bundles => (raw['bundles'] as num?)?.toInt();
  double? get kgPerBundle => (raw['kgPerBundle'] as num?)?.toDouble();
  String? get dropArea => (raw['dropArea'] as String?)?.trim().isEmpty ?? true ? null : raw['dropArea'] as String;
  double get loadingCharge => _d(raw['loadingCharge']);

  // Warehouse the goods are dropped at (optional).
  Map<String, dynamic>? get _warehouse => (raw['warehouse'] as Map?)?.cast<String, dynamic>();
  String? get warehouseId => _warehouse?['id'] as String?;
  String? get warehouseName => _warehouse?['name'] as String?;

  /// "Warehouse · drop area", whichever are set (shown with a pin on lists).
  String? get dropText {
    final parts = [warehouseName, dropArea].whereType<String>().where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? null : parts.join(' · ');
  }

  // Tax (GST %) on the customer's bill, and optional commission per kg.
  double get taxPercent => _d(raw['taxPercent']);
  double get taxAmount => _d(raw['taxAmount']);
  double get billWithTax => raw['billWithTax'] == null ? customerBill : _d(raw['billWithTax']);
  double get commissionPerKg => _d(raw['commissionPerKg']);
  bool get commissionPaid => raw['commissionType'] == 'paid';
  double get commission => _d(raw['commission']);
  String? get billNo => (raw['billNo'] as String?)?.trim().isEmpty ?? true ? null : raw['billNo'] as String;
  double? get transportPerBundle => (raw['transportPerBundle'] as num?)?.toDouble();
  double? get loadingPerBundle => (raw['loadingPerBundle'] as num?)?.toDouble();
  double? get commissionPerBundle => (raw['commissionPerBundle'] as num?)?.toDouble();
  double get dieselCharge => _d(raw['dieselCharge']);

  // Yarn money (+ GST on it) the parties pay the mill directly (one-way orders only).
  // We just track Pending / Paid; it isn't in any of our accounts.
  Map<String, dynamic>? get _yarnPayment => (raw['yarnPayment'] as Map?)?.cast<String, dynamic>();
  bool get hasYarnPayment => _yarnPayment != null;
  double get yarnDue => _d(_yarnPayment?['amount']);
  double get yarnTax => _d(_yarnPayment?['tax']);
  bool get yarnPaid => _yarnPayment?['status'] == 'paid';
  DateTime? get yarnPaidAt {
    final t = (_yarnPayment?['paidAt'] as num?)?.toInt();
    return t == null ? null : DateTime.fromMillisecondsSinceEpoch(t * 1000);
  }
  double get yarnPaidSoFar => _d(_yarnPayment?['paid']);
  double get yarnBalance => _yarnPayment?['balance'] == null ? (yarnPaid ? 0 : yarnDue) : _d(_yarnPayment?['balance']);
  /// + when earned, − when paid.
  double get signedCommission => commissionPaid ? -commission : commission;

  /// "10 bundles × 50 kg = 500 kg", or just "500 kg" for older orders.
  String get yarnText => bundles != null && kgPerBundle != null
      ? tr('{n} bundle(s) × {kg} = {total}', {'n': bundles, 'kg': kg(kgPerBundle!), 'total': kg(yarnWeightKg)})
      : kg(yarnWeightKg);
  double get yarnPricePerKg => _d(raw['yarnPricePerKg']);
  double get yarnProfitPerKg => _d(raw['yarnProfitPerKg']);
  double get transportCharge => _d(raw['transportCharge']);
  double get driverSalary => _d(raw['driverSalary']);
  double get otherExpenses => _d(raw['otherExpenses']);
  double get yarnCost => _d(raw['yarnCost']);
  double get yarnProfit => _d(raw['yarnProfit']);
  double get transportProfit => _d(raw['transportProfit']);
  double get profit => _d(raw['profit']);
  double get customerBill => _d(raw['customerBill']);
  String? get notes => raw['notes'] as String?;

  bool get isLoss => profit < 0;
  String get number => '#$orderNo';
}

class OrderTotals {
  final int orders, cancelled, lossOrders;
  final double weightKg, income, expenses, transportCharge, driverSalary, loadingCharge, dieselCharge, otherExpenses;
  final double yarnProfit, transportProfit, profit, grossProfit, grossLoss, customerBilled;
  final double commissionEarned, commissionPaid, taxCollected;

  /// Costs that are per day, not per order: fuel filled at bunks and driver day salaries.
  final double fuel, fuelLitres, daySalary;
  final int fuelFills, salaryDays;

  const OrderTotals({
    this.orders = 0,
    this.cancelled = 0,
    this.lossOrders = 0,
    this.weightKg = 0,
    this.income = 0,
    this.expenses = 0,
    this.transportCharge = 0,
    this.driverSalary = 0,
    this.loadingCharge = 0,
    this.dieselCharge = 0,
    this.otherExpenses = 0,
    this.yarnProfit = 0,
    this.transportProfit = 0,
    this.profit = 0,
    this.grossProfit = 0,
    this.grossLoss = 0,
    this.customerBilled = 0,
    this.commissionEarned = 0,
    this.commissionPaid = 0,
    this.taxCollected = 0,
    this.fuel = 0,
    this.fuelLitres = 0,
    this.daySalary = 0,
    this.fuelFills = 0,
    this.salaryDays = 0,
  });

  factory OrderTotals.fromJson(Map<String, dynamic> j) => OrderTotals(
        orders: (j['orders'] as num?)?.toInt() ?? 0,
        cancelled: (j['cancelled'] as num?)?.toInt() ?? 0,
        lossOrders: (j['lossOrders'] as num?)?.toInt() ?? 0,
        weightKg: _d(j['weightKg']),
        income: _d(j['income']),
        expenses: _d(j['expenses']),
        transportCharge: _d(j['transportCharge']),
        driverSalary: _d(j['driverSalary']),
        loadingCharge: _d(j['loadingCharge']),
        dieselCharge: _d(j['dieselCharge']),
        otherExpenses: _d(j['otherExpenses']),
        yarnProfit: _d(j['yarnProfit']),
        transportProfit: _d(j['transportProfit']),
        profit: _d(j['profit']),
        grossProfit: _d(j['grossProfit']),
        grossLoss: _d(j['grossLoss']),
        customerBilled: _d(j['customerBilled']),
        commissionEarned: _d(j['commissionEarned']),
        commissionPaid: _d(j['commissionPaid']),
        taxCollected: _d(j['taxCollected']),
        fuel: _d(j['fuel']),
        fuelLitres: _d(j['fuelLitres']),
        daySalary: _d(j['daySalary']),
        fuelFills: (j['fuelFills'] as num?)?.toInt() ?? 0,
        salaryDays: (j['salaryDays'] as num?)?.toInt() ?? 0,
      );
}

/// Same maths as the server (paise, rounded), for the live preview in the form.
class ProfitPreview {
  final double yarnCost, yarnProfit, transportProfit, commission, profit, customerBill, tax;

  /// One-way: GST on the yarn the parties pay the mill (not on our bill).
  final double yarnTax;
  const ProfitPreview(
      this.yarnCost, this.yarnProfit, this.transportProfit, this.commission, this.profit, this.customerBill, this.tax,
      [this.yarnTax = 0]);

  /// What the customer pays in total.
  double get billWithTax => ((customerBill + tax) * 100).round() / 100;

  factory ProfitPreview.calc({
    required OrderMode mode,
    required double weightKg,
    required double pricePerKg,
    required double profitPerKg,
    required double transport,
    required double salary,
    double loading = 0,
    double diesel = 0,
    required double other,
    double taxPercent = 0,
    double commissionPerKg = 0,
    bool commissionPaid = false,
    /// Commission total when given per bundle (overrides kg × commissionPerKg).
    double? commissionTotal,
    /// Weight of each drop (party). The server rounds yarn amounts per drop, so the preview does too.
    List<double>? dropWeights,
  }) {
    int p(double r) => (r * 100).round();
    final twoWay = mode == OrderMode.twoWay;
    final weights = dropWeights ?? [weightKg];
    int sum(int Function(double w) f) => weights.fold(0, (s, w) => s + f(w));
    final yarnCost = sum((w) => (w * p(pricePerKg)).round());
    final yarnProfit = twoWay ? sum((w) => (w * p(profitPerKg)).round()) : 0;
    final transportProfit = p(transport) - p(salary) - p(loading) - p(diesel) - p(other);
    final commission = commissionTotal != null ? p(commissionTotal) : (weightKg * p(commissionPerKg)).round();
    final signedCommission = commissionPaid ? -commission : commission;
    final bill = p(transport) + (twoWay ? yarnCost + yarnProfit : 0);
    // Tax (GST) is on the yarn only, never on transport. Two-way: on our bill.
    // One-way: on the yarn the party pays the mill. Rounded per drop, like the server.
    final yarnTaxes = sum((w) {
      final value = (w * p(pricePerKg)).round() + (twoWay ? (w * p(profitPerKg)).round() : 0);
      return (value * taxPercent / 100).round();
    });
    final tax = twoWay ? yarnTaxes : 0;
    return ProfitPreview(
      yarnCost / 100,
      yarnProfit / 100,
      transportProfit / 100,
      signedCommission / 100, // + earned, − paid
      (transportProfit + yarnProfit + signedCommission) / 100,
      bill / 100,
      tax / 100,
      twoWay ? 0 : yarnTaxes / 100,
    );
  }
}

// ---------------------------------------------------------------------------
// Date filter
// ---------------------------------------------------------------------------

enum DatePreset { today, yesterday, thisWeek, thisMonth, lastMonth, all, custom }

class DateFilter {
  final DatePreset preset;
  final DateTime? from, to; // inclusive, date-only
  const DateFilter._(this.preset, this.from, this.to);

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  factory DateFilter.preset(DatePreset p, {DateTime? now}) {
    final t = _day(now ?? DateTime.now());
    switch (p) {
      case DatePreset.today:
        return DateFilter._(p, t, t);
      case DatePreset.yesterday:
        final y = t.subtract(const Duration(days: 1));
        return DateFilter._(p, y, y);
      case DatePreset.thisWeek:
        return DateFilter._(p, t.subtract(Duration(days: t.weekday - 1)), t); // Monday → today
      case DatePreset.thisMonth:
        return DateFilter._(p, DateTime(t.year, t.month, 1), t);
      case DatePreset.lastMonth:
        final first = DateTime(t.year, t.month - 1, 1);
        return DateFilter._(p, first, DateTime(t.year, t.month, 0));
      case DatePreset.all:
      case DatePreset.custom:
        return DateFilter._(DatePreset.all, null, null);
    }
  }

  factory DateFilter.custom(DateTimeRange r) => DateFilter._(DatePreset.custom, _day(r.start), _day(r.end));

  String? get fromIso => from == null ? null : isoDate(from!);
  String? get toIso => to == null ? null : isoDate(to!);

  static Map<DatePreset, String> get labels => {
    for (final e in _labelsEn.entries) e.key: tr(e.value),
  };

  static const _labelsEn = {
    DatePreset.today: 'Today',
    DatePreset.yesterday: 'Yesterday',
    DatePreset.thisWeek: 'This week',
    DatePreset.thisMonth: 'This month',
    DatePreset.lastMonth: 'Last month',
    DatePreset.all: 'All time',
    DatePreset.custom: 'Custom',
  };

  String get label {
    if (preset != DatePreset.custom) return labels[preset]!;
    return from == to ? _fmt('d MMM yyyy', from!) : '${_fmt('d MMM', from!)} – ${_fmt('d MMM yyyy', to!)}';
  }

  /// "1 Nov – 27 Nov 2026" style description of the range.
  String get rangeText {
    if (from == null) return tr('All orders');
    if (from == to) return _fmt('EEE, d MMM yyyy', from!);
    return '${_fmt('d MMM', from!)} – ${_fmt('d MMM yyyy', to!)}';
  }
}

// ---------------------------------------------------------------------------
// Store: keeps the order list and dashboard figures in sync after changes
// ---------------------------------------------------------------------------

class OrdersStore extends ChangeNotifier {
  OrdersStore._();
  static final OrdersStore instance = OrdersStore._();

  /// Bumped after every create/update/delete so open screens reload.
  int revision = 0;

  void _changed() {
    revision++;
    notifyListeners();
    LedgerStore.instance.loadSummary();
    AccountsStore.instance.changed();
  }

  Future<({List<Order> items, OrderTotals totals})> list(
      {DateFilter? filter, String? query, int? limit, OrderStatus? status, bool? yarnPaid}) async {
    final r = await ApiClient.instance.ordersList(
      from: filter?.fromIso,
      to: filter?.toIso,
      query: query,
      limit: limit,
      status: status?.api,
      yarn: yarnPaid == null ? null : (yarnPaid ? 'paid' : 'pending'),
    );
    return (items: r.items.map(Order.new).toList(), totals: OrderTotals.fromJson(r.totals));
  }

  Future<Order> get(String id) async => Order(await ApiClient.instance.orderGet(id));

  Future<Order> save(Map<String, dynamic> body, {String? id}) async {
    final api = ApiClient.instance;
    final o = Order(id == null ? await api.orderCreate(body) : await api.orderUpdate(id, body));
    _changed();
    return o;
  }

  /// [challans]: drop id → delivery challan no. (sent when marking Delivered).
  Future<Order> setStatus(Order o, OrderStatus s, {Map<String, String>? challans}) async {
    final updated = Order(await ApiClient.instance.orderSetStatus(o.id, s.api, challans: challans));
    _changed();
    return updated;
  }

  /// Records a party's payment to the mill for one drop's yarn: the whole balance ([full])
  /// or a part ([amount]). Logged with its date, method and note.
  Future<Order> addYarnPayment(Order o, OrderDrop d,
      {required bool full, double? amount, required String date, required String method, String? note}) async {
    final updated = Order(await ApiClient.instance.orderAddYarnPayment(o.id,
        dropId: d.id!, full: full, amount: amount, date: date, method: method, note: note));
    _yarnChanged();
    return updated;
  }

  /// Removes (hides) a yarn payment entered by mistake.
  Future<Order> deleteYarnPayment(Order o, YarnPay p) async {
    final updated = Order(await ApiClient.instance.orderDeleteYarnPayment(o.id, p.id));
    _yarnChanged();
    return updated;
  }

  void _yarnChanged() {
    revision++; // only the order list changes; balances and profit don't
    notifyListeners();
  }

  Future<void> delete(Order o) async {
    await ApiClient.instance.orderDelete(o.id);
    _changed();
  }

  void reset() {
    revision++;
    notifyListeners();
  }
}

/// bundles × per-bundle rate, rounded to paise the same way as the server.
double perBundleTotal(int bundles, double rate) => (bundles * (rate * 100).round()) / 100;
