import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets.dart';
import 'home_shell.dart';
import '../i18n.dart';

/// Sign in with mobile number + password. Accounts are created by an administrator.
class LoginScreen extends StatefulWidget {
  final String? message;
  const LoginScreen({super.key, this.message});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _phone = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();

  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _error = widget.message;
  }

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  String get _digits => _phone.text.replaceAll(RegExp(r'\D'), '');

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_formKey.currentState!.validate()) return;

    setState(() => _loading = true);
    try {
      final user = await ApiClient.instance.login('+91$_digits', _password.text);
      if (!mounted) return;
      Navigator.of(context)
          .pushAndRemoveUntil(MaterialPageRoute(builder: (_) => HomeShell(initialUser: user)), (_) => false);
    } on ApiException catch (e) {
      setState(() => _error = tr(e.message));
    } catch (_) {
      setState(() => _error = tr('Something went wrong. Please try again.'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String? _validatePhone(String? _) {
    final d = _digits;
    if (d.isEmpty) return tr('Enter your mobile number');
    if (d.length != 10 || !RegExp(r'^[6-9]').hasMatch(d)) return tr('Enter a valid 10-digit mobile number');
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(children: [
          Center(
          child: SingleChildScrollView(
            // Top padding leaves room for the language button above the form.
            padding: const EdgeInsets.fromLTRB(24, 56, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _formKey,
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: BrandLogo(size: 88)),
                      const SizedBox(height: 20),
                      const Center(child: BrandLockup(logoSize: 0, fontSize: 28)),
                      const SizedBox(height: 32),
                      Text(tr('Welcome back'), style: t.headlineMedium),
                      const SizedBox(height: 6),
                      Text(tr('Sign in with your mobile number.'), style: t.bodyLarge?.copyWith(color: Brand.textMuted)),
                      const SizedBox(height: 28),
                      if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 16)],
                      TextFormField(
                        controller: _phone,
                        keyboardType: TextInputType.phone,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.telephoneNumberNational],
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
                        onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                        style: const TextStyle(fontWeight: FontWeight.w600, letterSpacing: 0.5),
                        decoration: InputDecoration(
                          labelText: tr('Mobile number'),
                          prefixIcon: Icon(Icons.phone_iphone_rounded),
                          prefixText: '+91  ',
                          prefixStyle: TextStyle(color: Brand.navy, fontWeight: FontWeight.w700, fontFamily: Brand.font),
                        ),
                        validator: _validatePhone,
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _password,
                        focusNode: _passwordFocus,
                        obscureText: _obscure,
                        textInputAction: TextInputAction.done,
                        autofillHints: const [AutofillHints.password],
                        onFieldSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: tr('Password'),
                          prefixIcon: const Icon(Icons.lock_outline_rounded),
                          suffixIcon: IconButton(
                            tooltip: _obscure ? tr('Show password') : tr('Hide password'),
                            icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          ),
                        ),
                        validator: (v) => (v ?? '').isEmpty ? tr('Enter your password') : null,
                      ),
                      const SizedBox(height: 24),
                      PrimaryButton(label: tr('Sign in'), loading: _loading, onPressed: _submit),
                      const SizedBox(height: 24),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: Brand.navySoft, borderRadius: BorderRadius.circular(12)),
                        child: Row(children: [
                          Icon(Icons.info_outline_rounded, color: Brand.navy, size: 20),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              tr('Don’t have an account or forgot your password? Contact your administrator.'),
                              style: TextStyle(color: Brand.navy, fontSize: 13, fontWeight: FontWeight.w500, height: 1.35),
                            ),
                          ),
                        ]),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
          // Last in the stack = on top, so it stays tappable with the keyboard open.
          const Positioned(top: 8, right: 12, child: LanguageButton()),
        ]),
      ),
    );
  }
}
