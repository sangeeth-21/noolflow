import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'ledger.dart';
import 'orders.dart';

/// Payment methods (stored values are English codes; labels are translated).
enum PayMethod {
  cash('cash', 'Cash', Icons.payments_rounded),
  upi('upi', 'UPI', Icons.qr_code_2_rounded),
  bank('bank', 'Bank transfer', Icons.account_balance_rounded),
  cheque('cheque', 'Cheque', Icons.receipt_rounded),
  other('other', 'Other', Icons.more_horiz_rounded);

  const PayMethod(this.api, this.labelEn, this.icon);
  final String api, labelEn;
  final IconData icon;
  String get label => tr(labelEn);
  static PayMethod from(String? s) => values.firstWhere((m) => m.api == s, orElse: () => other);
}

double _d(Object? v) => (v as num?)?.toDouble() ?? 0;

/// Customers are "to receive"; suppliers and drivers are "to pay".
bool isReceivable(LedgerKind k) => k == LedgerKind.customer;

/// "To receive ₹5,000" / "To pay ₹1,000" / "Advance ₹500" / "Settled".
String balanceLabel(LedgerKind k, double balance) {
  if (balance.abs() < 0.005) return tr('Settled');
  if (balance > 0) {
    return isReceivable(k) ? tr('To receive {amount}', {'amount': rupee(balance)}) : tr('To pay {amount}', {'amount': rupee(balance)});
  }
  // Negative: a supplier owes us (e.g. commission); a customer or driver has an advance.
  if (k == LedgerKind.supplier) return tr('To receive {amount}', {'amount': rupee(-balance)});
  return tr('Advance {amount}', {'amount': rupee(-balance)});
}

class StatementEntry {
  final Map<String, dynamic> raw;
  StatementEntry(this.raw);

  bool get isPayment => raw['type'] == 'payment';
  /// order, commission or payment.
  String get type => raw['type'] as String;
  String get date => raw['date'] as String;
  String get ref => raw['ref'] as String;
  String get descriptionEn => raw['description'] as String;
  double get debit => _d(raw['debit']);
  double get credit => _d(raw['credit']);
  double get balance => _d(raw['balance']);
  String? get orderId => raw['orderId'] as String?;
  Map<String, dynamic>? get payment => (raw['payment'] as Map?)?.cast<String, dynamic>();
  String? get paymentId => payment?['id'] as String?;
  bool get isAdjustment => payment?['entryType'] == 'adjustment';
  /// 'debit' or 'credit'
  String get side => (payment?['side'] as String?) ?? (debit > 0 ? 'debit' : 'credit');
  Map<String, dynamic>? get meta => (raw['meta'] as Map?)?.cast<String, dynamic>();
  PayMethod get method => PayMethod.from(payment?['method'] as String?);
  String? get note => payment?['note'] as String?;
}

class Statement {
  final LedgerKind kind;
  final Map<String, dynamic> party;
  final double opening, debit, credit, closing, balance;
  final List<StatementEntry> entries;

  Statement.fromJson(this.kind, Map<String, dynamic> j)
      : party = (j['party'] as Map).cast<String, dynamic>(),
        opening = _d(j['opening']),
        debit = _d(j['debit']),
        credit = _d(j['credit']),
        closing = _d(j['closing']),
        balance = _d(j['balance']),
        entries = (j['entries'] as List).map((e) => StatementEntry((e as Map).cast<String, dynamic>())).toList();

  String get name => party['name'] as String;
  String? get phone => party['phone'] as String?;
}

/// Party balances for the directory, kept fresh after orders/payments change.
class AccountsStore extends ChangeNotifier {
  AccountsStore._();
  static final AccountsStore instance = AccountsStore._();

  Map<LedgerKind, Map<String, double>> balances = {};
  double toReceive = 0, toPaySuppliers = 0, toPayDrivers = 0, toPayBunks = 0;

  /// What suppliers owe you (commission), kept apart from what you owe them.
  double toReceiveSuppliers = 0;
  int revision = 0;

  double? balanceOf(LedgerKind k, String id) => balances[k]?[id];

  Future<void> loadBalances() async {
    try {
      final j = await ApiClient.instance.ledgerBalances();
      Map<String, double> m(String k) => ((j[k] as Map?) ?? {}).map((id, v) => MapEntry(id as String, _d(v)));
      balances = {
        LedgerKind.customer: m('customer'),
        LedgerKind.supplier: m('supplier'),
        LedgerKind.driver: m('driver'),
        LedgerKind.bunk: m('bunk'),
      };
      final t = (j['totals'] as Map).cast<String, dynamic>();
      toReceive = _d(t['toReceive']);
      toReceiveSuppliers = _d(t['toReceiveSuppliers']);
      // Server sends the net; show only the suppliers you owe here.
      toPaySuppliers = _d(t['toPaySuppliers']) + toReceiveSuppliers;
      toPayDrivers = _d(t['toPayDrivers']);
      toPayBunks = _d(t['toPayBunks']);
      notifyListeners();
    } catch (_) {}
  }

  Future<Statement> statement(LedgerKind k, String id, DateFilter filter) async =>
      Statement.fromJson(k, await ApiClient.instance.ledgerStatement(k.name, id, from: filter.fromIso, to: filter.toIso));

  Future<void> savePayment({
    required LedgerKind kind,
    required String partyId,
    required String date,
    required double amount,
    required PayMethod method,
    required String side, // 'debit' | 'credit'
    bool adjustment = false,
    String? note,
    String? id,
  }) async {
    final body = {'paymentDate': date, 'amount': amount, 'method': method.api, 'note': note ?? '', 'side': side};
    if (id == null) {
      await ApiClient.instance.paymentCreate({
        ...body,
        'partyKind': kind.name,
        'partyId': partyId,
        'entryType': adjustment ? 'adjustment' : 'payment',
      });
    } else {
      await ApiClient.instance.paymentUpdate(id, body);
    }
    changed();
  }

  Future<void> deletePayment(String id) async {
    await ApiClient.instance.paymentDelete(id);
    changed();
  }

  /// Something that affects balances changed (payment or order).
  void changed() {
    revision++;
    notifyListeners();
    loadBalances();
  }

  void reset() {
    balances = {};
    toReceive = toPaySuppliers = toPayDrivers = toPayBunks = toReceiveSuppliers = 0;
    revision++;
    notifyListeners();
  }
}

/// The side a plain payment lands on: money received from a customer is a credit;
/// money paid to a supplier or driver is a debit.
String paymentSide(LedgerKind k) => k == LedgerKind.customer ? 'credit' : 'debit';

/// Short hint under the Debit / Credit buttons for each party type.
String sideHint(LedgerKind k, String side) => switch ((k, side)) {
      (LedgerKind.customer, 'debit') => tr('Charge / amount due'),
      (LedgerKind.customer, _) => tr('Payment / discount'),
      (_, 'debit') => tr('Payment / advance'),
      (LedgerKind.driver, _) => tr('Salary / amount due'),
      (LedgerKind.bunk, _) => tr('Fuel / amount due'),
      _ => tr('Amount due'),
    };
