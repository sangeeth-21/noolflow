import 'package:flutter/material.dart';

import '../api.dart';
import '../ledger.dart';
import '../theme.dart';
import '../widgets.dart';
import '../accounts.dart';
import 'entry_form_screen.dart';
import 'party_ledger_screen.dart';
import 'orders_view.dart';
import '../i18n.dart';

/// Ledger tab: orders with date filter and profit & loss.
class LedgerScreen extends StatelessWidget {
  const LedgerScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Ledger')), automaticallyImplyLeading: false),
    body: const OrdersView(),
  );
}

/// Parties tab: manage customers, suppliers, drivers, vehicles and warehouses.
class PartiesScreen extends StatelessWidget {
  final ValueNotifier<LedgerKind> section;
  const PartiesScreen({super.key, required this.section});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Contacts')), automaticallyImplyLeading: false),
    body: DirectoryView(section: section),
  );
}

/// Customers, suppliers, drivers and vehicles of the signed-in user.
class DirectoryView extends StatefulWidget {
  /// Which section is showing; the dashboard can switch it.
  final ValueNotifier<LedgerKind> section;
  const DirectoryView({super.key, required this.section});

  @override
  State<DirectoryView> createState() => _DirectoryViewState();
}

class _DirectoryViewState extends State<DirectoryView> {
  final _store = LedgerStore.instance;
  final _search = TextEditingController();

  LedgerKind get _kind => widget.section.value;

  @override
  void initState() {
    super.initState();
    widget.section.addListener(_onSection);
    _ensureLoaded();
    _store.loadSummary();
    AccountsStore.instance.loadBalances();
  }

  @override
  void dispose() {
    widget.section.removeListener(_onSection);
    _search.dispose();
    super.dispose();
  }

  void _onSection() {
    _search.clear();
    _ensureLoaded();
    setState(() {});
  }

  void _ensureLoaded() {
    if (_store.list(_kind) == null) _store.load(_kind);
  }

  Future<void> _refresh() => Future.wait([_store.load(_kind), _store.loadSummary()]);

  Future<void> _openForm([LedgerEntry? existing]) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => EntryFormScreen(kind: _kind, existing: existing),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Lifted so it clears the round New order button in the middle of the bottom bar.
      floatingActionButton: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: FloatingActionButton.extended(
          heroTag: 'ledger-add',
          onPressed: () => _openForm(),
          backgroundColor: Brand.orange,
          foregroundColor: Colors.white,
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          icon: const Icon(Icons.add_rounded),
          label: Text(
            tr('Add {kind}', {'kind': _kind.singular.toLowerCase()}),
            style: const TextStyle(fontFamily: Brand.font, fontWeight: FontWeight.w700),
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          final all = _store.list(_kind);
          final items = all?.where((e) => e.matches(_search.text)).toList();
          final error = _store.errors[_kind];

          return Column(
            children: [
              // ---------- Section pills ----------
              SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    for (final k in LedgerKind.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _SectionPill(
                          kind: k,
                          count: _store.summary?.count(k),
                          selected: k == _kind,
                          onTap: () => widget.section.value = k,
                        ),
                      ),
                  ],
                ),
              ),
              // ---------- Search ----------
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: _kind == LedgerKind.warehouse
                        ? tr('Search warehouses by name or address')
                        : _kind == LedgerKind.vehicle
                        ? tr('Search by number, type or driver')
                        : tr('Search {kinds} by name, number or address', {'kinds': _kind.plural.toLowerCase()}),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(_search.clear)),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              // ---------- List ----------
              Expanded(
                child: RefreshIndicator(
                  color: Brand.orange,
                  onRefresh: _refresh,
                  child: Builder(
                    builder: (context) {
                      if (items == null) {
                        if (error != null) {
                          return ListView(
                            padding: const EdgeInsets.all(20),
                            children: [
                              ErrorBanner(error),
                              const SizedBox(height: 12),
                              OutlinedButton(onPressed: _refresh, child: Text(tr('Try again'))),
                            ],
                          );
                        }
                        return const Center(child: CircularProgressIndicator(color: Brand.orange));
                      }
                      if (items.isEmpty) {
                        return _EmptyState(kind: _kind, searching: _search.text.isNotEmpty, onAdd: () => _openForm());
                      }
                      return ListView.separated(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, i) => _EntryCard(
                          entry: items[i],
                          onTap: () => !items[i].kind.hasAccount
                              ? showEntrySheet(context, items[i])
                              : Navigator.of(
                                  context,
                                ).push(MaterialPageRoute(builder: (_) => PartyLedgerScreen(entry: items[i]))),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SectionPill extends StatelessWidget {
  final LedgerKind kind;
  final int? count;
  final bool selected;
  final VoidCallback onTap;
  const _SectionPill({required this.kind, required this.count, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? Brand.navy : Colors.white,
    shape: StadiumBorder(side: BorderSide(color: selected ? Brand.navy : Brand.border)),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(kind.icon, size: 18, color: selected ? Colors.white : kind.color),
            const SizedBox(width: 8),
            Text(
              kind.plural,
              style: TextStyle(
                color: selected ? Colors.white : Brand.navy,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: selected ? Brand.orange : Brand.navySoft,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? Colors.white : Brand.navy,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class EntryAvatar extends StatelessWidget {
  final LedgerEntry entry;
  final double size;
  const EntryAvatar({super.key, required this.entry, this.size = 46});

  @override
  Widget build(BuildContext context) {
    final k = entry.kind;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: k.color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(size * 0.3)),
      child: !k.hasInitials
          ? Icon(k.icon, color: k.color, size: size * 0.5)
          : Text(
              entry.initials,
              style: TextStyle(color: k.color, fontWeight: FontWeight.w800, fontSize: size * 0.34),
            ),
    );
  }
}

class _EntryCard extends StatelessWidget {
  final LedgerEntry entry;
  final VoidCallback onTap;
  const _EntryCard({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final phone = entry.phone;
    // Warehouses and petrol bunks already show their address as the subtitle.
    final address = entry.kind.hasInitials ? entry.address : null;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Brand.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
          child: Row(
            children: [
              EntryAvatar(entry: entry),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Brand.navy,
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                        letterSpacing: entry.kind == LedgerKind.vehicle ? 0.6 : 0,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      entry.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Brand.textMuted, fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    if (address != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Brand.textMuted, fontSize: 12.5),
                      ),
                    ],
                    if (entry.kind.hasAccount)
                      ListenableBuilder(
                        listenable: AccountsStore.instance,
                        builder: (context, _) {
                          final bal = AccountsStore.instance.balanceOf(entry.kind, entry.id) ?? 0;
                          final settled = bal.abs() < 0.005;
                          final color = settled
                              ? Brand.textMuted
                              : (bal > 0 ? (isReceivable(entry.kind) ? Brand.success : Brand.orange) : Brand.navy);
                          return Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                balanceLabel(entry.kind, bal),
                                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w800),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
              if (phone != null)
                IconButton(
                  tooltip: tr('Call'),
                  onPressed: () => callNumber(phone),
                  icon: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Brand.success.withValues(alpha: 0.1), shape: BoxShape.circle),
                    child: const Icon(Icons.call_rounded, color: Brand.success, size: 18),
                  ),
                )
              else
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Icon(Icons.chevron_right_rounded, color: Brand.textMuted),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final LedgerKind kind;
  final bool searching;
  final VoidCallback onAdd;
  const _EmptyState({required this.kind, required this.searching, required this.onAdd});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 32),
    children: [
      const SizedBox(height: 70),
      Center(
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(color: kind.color.withValues(alpha: 0.08), shape: BoxShape.circle),
          child: Icon(searching ? Icons.search_off_rounded : kind.icon, size: 44, color: kind.color),
        ),
      ),
      const SizedBox(height: 18),
      Text(
        searching ? tr('No matches') : tr('No {kinds} yet', {'kinds': kind.plural.toLowerCase()}),
        textAlign: TextAlign.center,
        style: const TextStyle(color: Brand.navy, fontSize: 18, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 6),
      Text(
        searching
            ? tr('Try a different name or number.')
            : tr('Add your first {kind} to keep their details in one place.', {'kind': kind.singular.toLowerCase()}),
        textAlign: TextAlign.center,
        style: const TextStyle(color: Brand.textMuted, height: 1.4, fontWeight: FontWeight.w500),
      ),
      if (!searching) ...[
        const SizedBox(height: 20),
        Center(
          child: SizedBox(
            width: 220,
            child: FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              label: Text(tr('Add {kind}', {'kind': kind.singular.toLowerCase()})),
            ),
          ),
        ),
      ],
    ],
  );
}

/// Bottom sheet with every detail plus Call / Edit / Delete.
Future<void> showEntrySheet(BuildContext context, LedgerEntry entry, {bool showLedgerButton = true}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => _EntrySheet(entry: entry, showLedgerButton: showLedgerButton),
    );

class _EntrySheet extends StatelessWidget {
  final LedgerEntry entry;
  final bool showLedgerButton;
  const _EntrySheet({required this.entry, this.showLedgerButton = true});

  Future<void> _delete(BuildContext context) async {
    final k = entry.kind;
    final extra = k == LedgerKind.driver && entry.vehicleCount > 0
        ? ' ${tr('Their {n} vehicle(s) will be left without a driver.', {'n': entry.vehicleCount})}'
        : '';
    final ok = await confirmDialog(
      context,
      title: tr('Delete {kind}?', {'kind': k.singular.toLowerCase()}),
      message: tr('“{name}” will be hidden. Its orders and payments are kept, and adding it again brings it back.', {'name': entry.title}) + extra,
      confirm: tr('Delete'),
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    // Grab these before the sheet closes and its context goes away.
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await LedgerStore.instance.delete(entry);
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(tr('{kind} deleted', {'kind': k.singular}))));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr(e.message))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final k = entry.kind;
    final rows = <(IconData, String, String?)>[
      if (k == LedgerKind.vehicle) ...[
        (Icons.category_outlined, tr('Type'), entry.type),
        (Icons.scale_outlined, tr('Capacity'), entry.capacity),
        (Icons.badge_outlined, tr('Driver'), entry.driverName ?? tr('Not assigned')),
        if (entry.driverPhone != null)
          (Icons.phone_iphone_rounded, tr('Driver mobile'), formatPhone(entry.driverPhone)),
      ] else ...[
        (Icons.phone_iphone_rounded, tr('Mobile number'), formatPhone(entry.phone)),
        if (k == LedgerKind.driver) (Icons.credit_card_outlined, tr('Licence number'), entry.licenseNo),
        if (k == LedgerKind.driver)
          (
            Icons.local_shipping_outlined,
            tr('Vehicles'),
            entry.vehicleCount == 0 ? tr('None assigned') : '${entry.vehicleCount}',
          ),
        (Icons.location_on_outlined, tr('Address'), entry.address),
      ],
      (Icons.sticky_note_2_outlined, tr('Notes'), entry.notes),
    ].where((r) => r.$3 != null && r.$3!.isNotEmpty).toList();

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: Brand.border, borderRadius: BorderRadius.circular(99)),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                EntryAvatar(entry: entry, size: 54),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        style: const TextStyle(color: Brand.navy, fontSize: 20, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: k.color.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          k.singular,
                          style: TextStyle(color: k.color, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (rows.isEmpty)
              Text(
                tr('No other details added yet.'),
                style: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500),
              )
            else
              AppCard(
                child: Column(
                  children: [
                    for (var i = 0; i < rows.length; i++) ...[
                      if (i > 0) const TileDivider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(rows[i].$1, size: 20, color: Brand.textMuted),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    rows[i].$2,
                                    style: const TextStyle(
                                      color: Brand.textMuted,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    rows[i].$3!,
                                    style: const TextStyle(
                                      color: Brand.navy,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                if (entry.phone != null) ...[
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => callNumber(entry.phone),
                      style: FilledButton.styleFrom(
                        backgroundColor: Brand.success,
                        minimumSize: const Size.fromHeight(50),
                      ),
                      icon: const Icon(Icons.call_rounded),
                      label: Text(k == LedgerKind.vehicle ? tr('Call driver') : tr('Call')),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      final nav = Navigator.of(context);
                      nav.pop();
                      nav.push(
                        MaterialPageRoute(
                          builder: (_) => EntryFormScreen(kind: k, existing: entry),
                        ),
                      );
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Brand.navy,
                      minimumSize: const Size.fromHeight(50),
                      side: const BorderSide(color: Brand.border),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      textStyle: const TextStyle(fontFamily: Brand.font, fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(tr('Edit')),
                  ),
                ),
              ],
            ),
            if (k.hasAccount && showLedgerButton) ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  nav.push(MaterialPageRoute(builder: (_) => PartyLedgerScreen(entry: entry)));
                },
                style: FilledButton.styleFrom(backgroundColor: Brand.navy, minimumSize: const Size.fromHeight(50)),
                icon: const Icon(Icons.menu_book_rounded),
                label: Text(tr('View ledger')),
              ),
            ],
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: () => _delete(context),
              style: TextButton.styleFrom(foregroundColor: Brand.error),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(tr('Delete {kind}', {'kind': k.singular.toLowerCase()})),
            ),
          ],
        ),
      ),
    );
  }
}
