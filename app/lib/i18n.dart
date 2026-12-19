import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'i18n_ta.dart';

/// App language (English / Tamil), saved on the device.
class Lang extends ChangeNotifier {
  Lang._();
  static final Lang instance = Lang._();

  static const _key = 'app.language';
  static const supported = [Locale('en'), Locale('ta')];

  String code = 'en';
  bool get isTamil => code == 'ta';
  Locale get locale => Locale(code);

  Future<void> load() async {
    await initializeDateFormatting('en');
    await initializeDateFormatting('ta');
    final saved = (await SharedPreferences.getInstance()).getString(_key);
    if (saved == 'ta' || saved == 'en') code = saved!;
  }

  Future<void> set(String newCode) async {
    if (newCode == code || (newCode != 'en' && newCode != 'ta')) return;
    code = newCode;
    await (await SharedPreferences.getInstance()).setString(_key, code);
    notifyListeners();
    // Every screen reads text through tr(), so redraw the whole tree in place
    // (keeps the user on the same screen instead of restarting the app).
    WidgetsBinding.instance.addPostFrameCallback((_) => _rebuildAll());
  }

  static void _rebuildAll() {
    void mark(Element e) {
      e.markNeedsBuild();
      e.visitChildren(mark);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(mark);
  }
}

/// Translate an English UI string. `{name}` placeholders are filled from [args].
/// Missing Tamil entries fall back to English (a test checks there are none).
String tr(String en, [Map<String, Object?> args = const {}]) {
  var s = Lang.instance.isTamil ? (taStrings[en] ?? en) : en;
  // English plurals: "{n} device(s)" -> "1 device" / "2 devices". Done before the
  // values go in, so a name that happens to contain "(s)" is never altered.
  if (s.contains('(s)')) s = s.replaceAll('(s)', args['n'] == 1 ? '' : 's');
  args.forEach((k, v) => s = s.replaceAll('{$k}', '$v'));
  return s;
}

/// Compact EN / தமிழ் switch, shown next to the notification bell.
class LanguageButton extends StatelessWidget {
  const LanguageButton({super.key});

  @override
  Widget build(BuildContext context) {
    final lang = Lang.instance;
    return PopupMenuButton<String>(
      tooltip: tr('Language'),
      offset: const Offset(0, 46),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: lang.set,
      itemBuilder: (_) => [
        for (final (c, label) in const [('en', 'English'), ('ta', 'தமிழ்')])
          PopupMenuItem(
            value: c,
            child: Row(children: [
              Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700))),
              if (lang.code == c) const Icon(Icons.check_rounded, color: Color(0xFFFE4302), size: 20),
            ]),
          ),
      ],
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFE8ECF4),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.translate_rounded, size: 16, color: Color(0xFF011A44)),
          const SizedBox(width: 6),
          Text(lang.isTamil ? 'தமிழ்' : 'EN',
              style: const TextStyle(color: Color(0xFF011A44), fontWeight: FontWeight.w800, fontSize: 13)),
        ]),
      ),
    );
  }
}
