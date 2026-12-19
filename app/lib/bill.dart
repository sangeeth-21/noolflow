import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'accounts.dart';
import 'api.dart';
import 'i18n.dart';
import 'ledger.dart';
import 'orders.dart';

/// WhatsApp bill: the still-open part of a party's or mill's account as a
/// plain-text bill (WhatsApp *bold*), sent to their own number.

/// Entries since the account was last settled, oldest first. If it was never
/// settled, the whole account.
List<StatementEntry> openEntries(Statement st) {
  final oldestFirst = st.entries.reversed.toList();
  final sign = st.balance >= 0 ? 1 : -1;
  var start = 0;
  for (var i = 0; i < oldestFirst.length; i++) {
    if (oldestFirst[i].balance * sign <= 0.005) start = i + 1; // settled (or the other way) after this line
  }
  return oldestFirst.sublist(start);
}

/// Bill number shown for an order line: the typed bill no., or the order no.
String billNoOf(StatementEntry e) {
  final b = (e.meta?['billNo'] as String?)?.trim();
  return b == null || b.isEmpty ? e.ref : b;
}

String _weight(Map<String, dynamic> m) {
  final bundles = (m['bundles'] as num?)?.toInt();
  final per = (m['kgPerBundle'] as num?)?.toDouble();
  final total = kg((m['weightKg'] as num?) ?? 0);
  return bundles != null && per != null ? '$bundles × ${kg(per)} ($total)' : total;
}

String buildBill({required Statement st, required User from, DateTime? today}) {
  final kind = st.kind;
  final date = DateFormat('d MMM yyyy', Lang.instance.code).format(today ?? DateTime.now());
  final open = openEntries(st);
  final out = StringBuffer()
    ..writeln('*${from.name}*')
    ..writeln('📞 ${formatPhone(from.phone)}')
    ..writeln()
    ..writeln('*${kind == LedgerKind.customer ? tr('BILL') : tr('ACCOUNT STATEMENT')}*')
    ..writeln('${tr('To')}: *${st.name}*')
    ..writeln('${tr('Date')}: $date')
    ..writeln('━━━━━━━━━━━━━━');

  var n = 0;
  double billed = 0, paid = 0;
  for (final e in open) {
    final m = e.meta ?? const <String, dynamic>{};
    out.writeln();
    if (e.type == 'order' || e.type == 'commission') {
      n++;
      final amount = e.debit > 0 ? e.debit : e.credit;
      out.writeln('*$n. ${tr('Bill no.')} ${billNoOf(e)}*  (${e.ref} · ${prettyDate(e.date)})');
      if (kind == LedgerKind.customer) {
        out.writeln('${tr('From mill')}: ${m['other']}');
        out.writeln('${tr('Yarn')}: ${_weight(m)}');
        final drop = [m['warehouse'], m['dropArea']].whereType<String>().where((s) => s.trim().isNotEmpty).join(', ');
        if (drop.isNotEmpty) out.writeln('${tr('Drop')}: $drop');
        final challan = (m['challanNo'] as String?)?.trim();
        if (challan != null && challan.isNotEmpty) out.writeln('${tr('Challan no.')}: $challan');
        out.writeln('${tr('Transport')}: ${rupee((m['transport'] as num?) ?? 0)}');
        final yarnValue = (m['yarnValue'] as num?) ?? 0;
        if (yarnValue > 0) out.writeln('${tr('Yarn value')}: ${rupee(yarnValue)}');
        final tax = (m['tax'] as num?) ?? 0;
        if (tax > 0) {
          out.writeln('${tr('GST {p}% on yarn', {'p': _pct((m['taxRate'] as num?) ?? 0)})}: ${rupee(tax)}');
        }
      } else {
        out.writeln(e.type == 'commission'
            ? '${tr('Commission')} · ${_weight(m)} → ${m['other']}'
            : '${tr('Yarn')} · ${_weight(m)} → ${m['other']}');
      }
      out.writeln('*${tr('Amount')}: ${rupee(amount)}*');
      billed += amount;
    } else {
      final pay = e.payment ?? const <String, dynamic>{};
      final adjustment = e.isAdjustment;
      final amount = e.debit > 0 ? e.debit : e.credit;
      final label = adjustment
          ? tr(e.side == 'debit' ? 'Debit adjustment' : 'Credit adjustment')
          : (kind == LedgerKind.customer ? tr('Payment received') : tr('Payment made'));
      final note = (pay['note'] as String?)?.trim();
      out.writeln('$label · ${prettyDate(e.date)}${adjustment ? '' : ' · ${e.method.label}'}: ${rupee(amount)}');
      if (note != null && note.isNotEmpty) out.writeln('  $note');
      paid += amount;
    }
  }

  out
    ..writeln()
    ..writeln('━━━━━━━━━━━━━━');
  if (n > 0) out.writeln('${tr('Bills')}: ${rupee(billed)}');
  if (paid > 0) out.writeln('${tr('Paid / adjusted')}: ${rupee(paid)}');
  out
    ..writeln('*${balanceLabel(kind, st.balance)}*')
    ..writeln()
    ..write(tr('Thank you 🙏'));
  return out.toString();
}

String _pct(num p) => p == p.roundToDouble() ? '${p.toInt()}' : '$p';

/// 919876543210 for wa.me (adds India's 91 to a 10-digit number).
String? whatsAppNumber(String? phone) {
  if (phone == null) return null;
  final d = phone.replaceAll(RegExp(r'\D'), '');
  if (d.length == 10) return '91$d';
  return d.length >= 11 ? d : null;
}

/// Opens WhatsApp with the chat for [phone] and [text] typed in, ready to send.
Future<bool> openWhatsApp(String? phone, String text) async {
  final number = whatsAppNumber(phone);
  if (number == null) return false;
  // encodeComponent: spaces as %20 (a '+' would show up in the message).
  final uri = Uri.parse('https://wa.me/$number?text=${Uri.encodeComponent(text)}');
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}
