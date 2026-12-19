import 'package:flutter/material.dart';

import '../ledger.dart';
import '../theme.dart';
import 'entry_form_screen.dart';
import 'ledger_screen.dart' show EntryAvatar;
import '../i18n.dart';

/// Searchable bottom-sheet picker for a supplier / customer / driver / vehicle,
/// with an "Add new" shortcut. Returns the chosen (or newly created) entry.
Future<LedgerEntry?> pickEntry(BuildContext context, LedgerKind kind, {String? selectedId}) {
  final store = LedgerStore.instance;
  if (store.list(kind) == null) store.load(kind);
  return showModalBottomSheet<LedgerEntry>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => _PickerSheet(kind: kind, selectedId: selectedId),
  );
}

class _PickerSheet extends StatefulWidget {
  final LedgerKind kind;
  final String? selectedId;
  const _PickerSheet({required this.kind, this.selectedId});

  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  final _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _addNew() async {
    final nav = Navigator.of(context);
    final created = await nav.push<LedgerEntry>(MaterialPageRoute(builder: (_) => EntryFormScreen(kind: widget.kind)));
    if (created != null) nav.pop(created);
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.kind;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListenableBuilder(
        listenable: LedgerStore.instance,
        builder: (context, _) {
          final all = LedgerStore.instance.list(k);
          final items = all?.where((e) => e.matches(_q.text)).toList();
          return Column(children: [
            const SizedBox(height: 10),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Brand.border, borderRadius: BorderRadius.circular(99))),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(children: [
                Expanded(
                  child: Text(tr('Choose {kind}', {'kind': k.singular.toLowerCase()}),
                      style: const TextStyle(color: Brand.navy, fontSize: 19, fontWeight: FontWeight.w800)),
                ),
                TextButton.icon(onPressed: _addNew, icon: const Icon(Icons.add_rounded), label: Text(tr('Add new'))),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                controller: _q,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: tr('Search {kinds}', {'kinds': k.plural.toLowerCase()}),
                  prefixIcon: const Icon(Icons.search_rounded),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            Expanded(
              child: items == null
                  ? const Center(child: CircularProgressIndicator(color: Brand.orange))
                  : items.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Icon(k.icon, size: 40, color: k.color),
                              const SizedBox(height: 12),
                              Text(_q.text.isEmpty ? tr('No {kinds} yet', {'kinds': k.plural.toLowerCase()}) : tr('No matches'),
                                  style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontSize: 16)),
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                onPressed: _addNew,
                                style: FilledButton.styleFrom(minimumSize: const Size(200, 48)),
                                icon: const Icon(Icons.add_rounded),
                                label: Text(tr('Add {kind}', {'kind': k.singular.toLowerCase()})),
                              ),
                            ]),
                          ),
                        )
                      : ListView.builder(
                          controller: scroll,
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                          itemCount: items.length,
                          itemBuilder: (context, i) {
                            final e = items[i];
                            final selected = e.id == widget.selectedId;
                            return ListTile(
                              onTap: () => Navigator.of(context).pop(e),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              selected: selected,
                              selectedTileColor: Brand.orangeSoft,
                              leading: EntryAvatar(entry: e, size: 40),
                              title: Text(e.title, style: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w700)),
                              subtitle: Text(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: selected ? const Icon(Icons.check_circle_rounded, color: Brand.orange) : null,
                            );
                          },
                        ),
            ),
          ]);
        },
      ),
    );
  }
}
