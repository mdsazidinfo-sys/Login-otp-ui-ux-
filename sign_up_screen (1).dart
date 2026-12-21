import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../auth/auth_delegate.dart';
import '../auth/http_auth_delegate.dart';
import 'home_screen.dart';
import 'verify_screen.dart';
import '../theme/auth_theme.dart';
import '../widgets/auth_controls.dart';
import '../widgets/auth_transitions.dart';
import '../widgets/duet_logo.dart';
import '../widgets/wave_header.dart';

/// Creates the account, asks the backend to email a code, then pops with the
/// email so the login screen can open the OTP screen.
class SignUpScreen extends StatefulWidget {
  const SignUpScreen({super.key, required this.delegate});

  final AuthDelegate delegate;

  @override
  State<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends State<SignUpScreen>
    with SingleTickerProviderStateMixin {
  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _nameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..forward();

  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _email, _password, _confirm]) {
      c.dispose();
    }
    for (final f in [_nameFocus, _emailFocus, _passwordFocus, _confirmFocus]) {
      f.dispose();
    }
    _entrance.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_loading) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final email = _email.text.trim();
    final name = _name.text.trim();
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      await widget.delegate.register(
        email: email,
        password: _password.text,
        name: name.isEmpty ? null : name,
      );
    } on AuthException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Something went wrong. Please try again.';
          _loading = false;
        });
      }
      return;
    }

    // The account exists now. A failed email is recoverable with Resend.
    String? sendProblem;
    try {
      await widget.delegate.sendResetCode(email: email);
    } on AuthException catch (e) {
      sendProblem = e.message;
    } catch (_) {
      sendProblem = "Couldn't send the code.";
    }
    if (!mounted) return;
    setState(() => _loading = false);
    HapticFeedback.mediumImpact();
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => VerifyScreen(
          delegate: widget.delegate, email: email, problem: sendProblem),
    ));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _social(String provider) async {
    final d = widget.delegate;
    if (_loading) return;
    if (d is! HttpAuthDelegate) {
      setState(() => _error = 'Social sign-in needs HttpAuthDelegate.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final user = await d.social(provider);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute<void>(
              builder: (_) => HomeScreen(delegate: d, user: user)),
          (_) => false);
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on PlatformException {
      // The user closed the browser.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _in(int i, Widget child) => FadeSlideIn(
        animation: _entrance,
        start: 0.08 * i,
        end: 0.5 + 0.08 * i,
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.paddingOf(context);
    return Scaffold(
      backgroundColor: Colors.white,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          child: Stack(
            children: [
              SingleChildScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  children: [
                    WaveHeader(
                      height: 200,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Hero(
                            tag: kAuthBadgeHeroTag,
                            flightShuttleBuilder: authBadgeHeroShuttle,
                            child: const SizedBox.square(
                              dimension: 68,
                              child: DuetLogoBadge(),
                            ),
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'Duet',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(24, 4, 24, 24 + media.bottom),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: _buildForm(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                top: media.top + 4,
                left: 8,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () => Navigator.of(context).maybePop(),
                    child: const Padding(
                      padding: EdgeInsets.fromLTRB(6, 8, 16, 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.chevron_left_rounded, size: 28, color: Colors.white),
                          Text(
                            'Back',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildForm() {
    return Form(
      key: _formKey,
      child: AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _in(
              0,
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Create your account', style: AuthTheme.h1),
                  SizedBox(height: 6),
                  Text(
                    "We'll email you a code to confirm it's you.",
                    style: AuthTheme.body,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            _in(
              1,
              AuthTextField(
                controller: _name,
                focusNode: _nameFocus,
                hint: 'Name (optional)',
                icon: Icons.person_outline_rounded,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.name],
                onSubmitted: (_) => _emailFocus.requestFocus(),
              ),
            ),
            const SizedBox(height: 14),
            _in(
              2,
              AuthTextField(
                controller: _email,
                focusNode: _emailFocus,
                hint: 'Email',
                icon: Icons.mail_outline_rounded,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.email],
                onSubmitted: (_) => _passwordFocus.requestFocus(),
                validator: (v) {
                  final value = (v ?? '').trim();
                  if (value.isEmpty) return 'Enter your email.';
                  if (!_emailPattern.hasMatch(value)) return 'Enter a valid email address.';
                  return null;
                },
              ),
            ),
            const SizedBox(height: 14),
            _in(
              3,
              AuthTextField(
                controller: _password,
                focusNode: _passwordFocus,
                hint: 'Password (8+ characters)',
                icon: Icons.lock_outline_rounded,
                obscureText: _obscure,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.newPassword],
                onSubmitted: (_) => _confirmFocus.requestFocus(),
                validator: (v) {
                  final value = v ?? '';
                  if (value.length < 8) return 'Use at least 8 characters.';
                  if (value.length > 128) return 'Use 128 characters or fewer.';
                  return null;
                },
                suffix: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    color: AuthTheme.hint,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            _in(
              4,
              AuthTextField(
                controller: _confirm,
                focusNode: _confirmFocus,
                hint: 'Confirm password',
                icon: Icons.lock_outline_rounded,
                obscureText: _obscure,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.newPassword],
                onSubmitted: (_) => _submit(),
                validator: (v) =>
                    v == _password.text ? null : "Passwords don't match.",
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: _error == null
                  ? const SizedBox(width: double.infinity)
                  : Container(
                      margin: const EdgeInsets.only(top: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AuthTheme.dangerSoft,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AuthTheme.danger.o(0.35)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              color: AuthTheme.danger, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                color: AuthTheme.danger,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 22),
            _in(
              5,
              GradientButton(
                label: 'Create account',
                loading: _loading,
                onPressed: _submit,
              ),
            ),
            const SizedBox(height: 18),
            const Text('or continue with',
                textAlign: TextAlign.center, style: AuthTheme.body),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final (id, icon) in [
                  ('google', FontAwesomeIcons.google),
                  ('facebook', FontAwesomeIcons.facebookF),
                  ('github', FontAwesomeIcons.github),
                  ('twitter', FontAwesomeIcons.xTwitter),
                ])
                  IconButton.outlined(
                    tooltip: 'Continue with $id',
                    iconSize: 22,
                    padding: const EdgeInsets.all(14),
                    onPressed: () => _social(id),
                    icon: FaIcon(icon),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            _in(
              6,
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('Already have an account?',
                      style: AuthTheme.body.copyWith(fontSize: 14.5)),
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    style: TextButton.styleFrom(
                      foregroundColor: AuthTheme.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                    ),
                    child: const Text('Log in'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
