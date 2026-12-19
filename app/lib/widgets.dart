import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'theme.dart';
import 'i18n.dart';

class BrandLogo extends StatelessWidget {
  final double size;
  const BrandLogo({super.key, this.size = 72});

  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/logo/logo.png', width: size, height: size, filterQuality: FilterQuality.high);
}

/// Logo + wordmark, used in headers.
class BrandLockup extends StatelessWidget {
  final double logoSize;
  final double fontSize;
  const BrandLockup({super.key, this.logoSize = 28, this.fontSize = 20});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (logoSize > 0) ...[BrandLogo(size: logoSize), const SizedBox(width: 10)],
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'Nool', style: TextStyle(color: Brand.navy)),
              const TextSpan(text: 'flow', style: TextStyle(color: Brand.orange)),
            ]),
            style: TextStyle(fontFamily: Brand.font, fontSize: fontSize, fontWeight: FontWeight.w800, letterSpacing: -0.4),
          ),
        ],
      );
}

class PrimaryButton extends StatelessWidget {
  final String label;
  final bool loading;
  final VoidCallback? onPressed;
  const PrimaryButton({super.key, required this.label, this.loading = false, this.onPressed});

  @override
  Widget build(BuildContext context) => FilledButton(
        onPressed: loading ? null : onPressed,
        child: loading
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
            : Text(label),
      );
}

class ErrorBanner extends StatelessWidget {
  final String message;
  const ErrorBanner(this.message, {super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Brand.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Brand.error.withValues(alpha: 0.25)),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline_rounded, color: Brand.error, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(tr(message), style: const TextStyle(color: Brand.error, fontWeight: FontWeight.w600, fontSize: 13.5)),
          ),
        ]),
      );
}

/// White rounded card with a hairline border.
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  const AppCard({super.key, required this.child, this.padding});

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Brand.border),
        ),
        child: child,
      );
}

/// Small uppercase heading above a group of settings.
class SectionLabel extends StatelessWidget {
  final String text;
  const SectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
        child: Text(text.toUpperCase(),
            style: const TextStyle(color: Brand.textMuted, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
      );
}

/// One row in a settings card: tinted icon, title, optional subtitle and trailing widget.
class SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color color;
  final bool showChevron;

  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.color = Brand.orange,
    this.showChevron = true,
  });

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: TextStyle(color: color == Brand.error ? Brand.error : Brand.navy, fontSize: 15, fontWeight: FontWeight.w600)),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: const TextStyle(color: Brand.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500)),
                ],
              ]),
            ),
            ?trailing,
            if (trailing == null && onTap != null && showChevron)
              const Icon(Icons.chevron_right_rounded, color: Brand.textMuted),
          ]),
        ),
      );
}

class TileDivider extends StatelessWidget {
  const TileDivider({super.key});
  @override
  Widget build(BuildContext context) => const Divider(height: 1, indent: 62, color: Brand.border);
}

/// "3 min ago", "2 h ago", "5 days ago", or a date.
String timeAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return tr('Just now');
  if (d.inMinutes < 60) return tr('{n} min ago', {'n': d.inMinutes});
  if (d.inHours < 24) return tr('{n} h ago', {'n': d.inHours});
  if (d.inDays < 7) return tr('{n} day(s) ago', {'n': d.inDays});
  return formatDate(t);
}

/// 27 Nov 2026 / 27 நவ. 2026, in the app language.
String formatDate(DateTime d) => DateFormat('d MMM yyyy', Lang.instance.code).format(d);

Future<bool> confirmDialog(BuildContext context,
    {required String title, required String message, required String confirm, bool destructive = false}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
      content: Text(message, style: const TextStyle(color: Brand.textMuted, height: 1.4)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: TextButton.styleFrom(foregroundColor: Brand.textMuted),
          child: Text(tr('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: TextButton.styleFrom(foregroundColor: destructive ? Brand.error : Brand.orange),
          child: Text(confirm),
        ),
      ],
    ),
  );
  return ok == true;
}

void showSnack(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));

/// Scrollable body for forms. Unlike a ListView it builds every child up front,
/// so `Form.validate()` checks all fields, including ones scrolled out of view.
class FormScroll extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  final List<Widget> children;
  const FormScroll({super.key, required this.padding, required this.children});

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: padding,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      );
}
