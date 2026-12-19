import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets.dart';
import '../i18n.dart';

class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _next.addListener(() => setState(() {})); // live rule checklist
  }

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  static final _rules = <(String, bool Function(String))>[
    (tr('At least 8 characters'), (s) => s.length >= 8),
    (tr('An uppercase letter'), (s) => RegExp(r'[A-Z]').hasMatch(s)),
    (tr('A lowercase letter'), (s) => RegExp(r'[a-z]').hasMatch(s)),
    (tr('A number'), (s) => RegExp(r'[0-9]').hasMatch(s)),
  ];

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;
    setState(() => _loading = true);
    try {
      final n = await ApiClient.instance.changePassword(_current.text, _next.text);
      if (!mounted) return;
      Navigator.of(context).pop();
      showSnack(context, n > 0 ? tr('Password changed. Signed out {n} other device(s).', {'n': n}) : tr('Password changed.'));
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  InputDecoration _decoration(String label) => InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.lock_outline_rounded),
        suffixIcon: IconButton(
          icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
          onPressed: () => setState(() => _obscure = !_obscure),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Change password'))),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: FormScroll(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
            children: [
              Text(
                tr('For your security, all other devices will be signed out after you change your password.'),
                style: TextStyle(color: Brand.textMuted, height: 1.45, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 20),
              if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 16)],
              TextFormField(
                controller: _current,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.next,
                decoration: _decoration(tr('Current password')),
                validator: (v) => (v ?? '').isEmpty ? tr('Enter your current password') : null,
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _next,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.next,
                decoration: _decoration(tr('New password')),
                validator: (v) {
                  final s = v ?? '';
                  if (!_rules.every((r) => r.$2(s))) return tr('Password doesn’t meet the rules below');
                  if (s == _current.text) return tr('New password must be different');
                  return null;
                },
              ),
              const SizedBox(height: 12),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Column(
                  children: [
                    for (final r in _rules)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(children: [
                          Icon(
                            r.$2(_next.text) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            size: 18,
                            color: r.$2(_next.text) ? Brand.success : Brand.border,
                          ),
                          const SizedBox(width: 10),
                          Text(r.$1,
                              style: TextStyle(
                                color: r.$2(_next.text) ? Brand.navy : Brand.textMuted,
                                fontWeight: FontWeight.w500,
                                fontSize: 13.5,
                              )),
                        ]),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _confirm,
                obscureText: _obscure,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: _decoration(tr('Confirm new password')),
                validator: (v) => v != _next.text ? tr('Passwords don’t match') : null,
              ),
              const SizedBox(height: 24),
              PrimaryButton(label: tr('Update password'), loading: _loading, onPressed: _submit),
            ],
          ),
        ),
      ),
    );
  }
}
