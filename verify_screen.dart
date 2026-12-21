import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/auth_delegate.dart';

class VerifyScreen extends StatefulWidget {
  const VerifyScreen(
      {super.key, required this.delegate, required this.email, this.problem});
  final AuthDelegate delegate;
  final String email;
  final String? problem;

  @override
  State<VerifyScreen> createState() => _VerifyScreenState();
}

enum _Phase { typing, checking, done }

class _VerifyScreenState extends State<VerifyScreen>
    with TickerProviderStateMixin {
  final _code = TextEditingController();
  late final _morph = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 700));
  late final _spin = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));
  late final _merge = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 600));
  _Phase _phase = _Phase.typing;
  late String? _error = widget.problem;

  @override
  void dispose() {
    _code.dispose();
    _morph.dispose();
    _spin.dispose();
    _merge.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_code.text.length != 6 || _phase != _Phase.typing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _phase = _Phase.checking;
      _error = null;
    });
    _morph.forward(from: 0);
    _spin.repeat();
    var ok = false;
    var message = "That code isn't right.";
    try {
      final results = await Future.wait([
        widget.delegate
            .verifyResetCode(email: widget.email, code: _code.text),
        Future.delayed(const Duration(milliseconds: 1800), () => true),
      ]);
      ok = results.first;
    } on AuthException catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Something went wrong. Try again.';
    }
    if (!mounted) return;
    if (ok) {
      await _merge.forward(from: 0);
      if (!mounted) return;
      _spin.stop();
      HapticFeedback.mediumImpact();
      setState(() => _phase = _Phase.done);
    } else {
      _spin.stop();
      _code.clear();
      HapticFeedback.heavyImpact();
      setState(() {
        _phase = _Phase.typing;
        _error = message;
      });
    }
  }

  Future<void> _resend() async {
    String? message;
    try {
      await widget.delegate.sendResetCode(email: widget.email);
    } on AuthException catch (e) {
      message = e.message;
    }
    if (mounted) setState(() => _error = message ?? 'New code sent.');
  }

  Widget _boxes() => Stack(children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: List.generate(6, (i) {
            final t = _code.text;
            return Container(
              width: 44,
              height: 54,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    width: 1.5,
                    color: _error != null
                        ? Colors.redAccent
                        : i == t.length
                            ? const Color(0xFF4B4BD6)
                            : Colors.black12),
              ),
              child: Text(i < t.length ? t[i] : '',
                  style: const TextStyle(fontSize: 22)),
            );
          }),
        ),
        Positioned.fill(
          child: Opacity(
            opacity: 0,
            child: TextField(
              controller: _code,
              autofocus: true,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _verify(),
            ),
          ),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final title = switch (_phase) {
      _Phase.checking => 'Checking your code',
      _Phase.done => "You're verified",
      _ => _error == null ? 'Check your email' : "Let's try again",
    };
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(backgroundColor: Colors.white),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          const Icon(Icons.mail_rounded, size: 72, color: Color(0xFF4B4BD6)),
          Text(title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 26)),
          const SizedBox(height: 8),
          Text(_error ?? widget.email, textAlign: TextAlign.center),
          const SizedBox(height: 32),
          if (_phase == _Phase.typing) ...[
            _boxes(),
            const SizedBox(height: 28),
            FilledButton(
                onPressed: _code.text.length == 6 ? _verify : null,
                child: const Text('Verify')),
            TextButton(onPressed: _resend, child: const Text('Resend code')),
          ] else
            SizedBox(
              height: 180,
              child: Stack(alignment: Alignment.center, children: [
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_morph, _spin, _merge]),
                    builder: (_, __) => CustomPaint(
                        painter: _Petals(
                            Curves.easeInOutCubic.transform(_morph.value),
                            _spin.value,
                            Curves.easeIn.transform(_merge.value))),
                  ),
                ),
                if (_phase == _Phase.done)
                  const Icon(Icons.check_rounded,
                      size: 44, color: Colors.white),
              ]),
            ),
          if (_phase == _Phase.done)
            FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Back to log in')),
        ]),
      ),
    );
  }
}

/// Six capsules in a row bend into a spinning ring, then merge into a badge.
class _Petals extends CustomPainter {
  _Petals(this.morph, this.spin, this.merge);
  final double morph, spin, merge;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    for (var i = 0; i < 8; i++) {
      final a = i * pi / 4 + spin * 2 * pi;
      final from = c + Offset((i - 3.5) * 38, 0);
      final to = c + Offset(cos(a), sin(a)) * (52 - 34 * merge);
      final p = Offset.lerp(from, to, morph)!;
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(pi / 2 * (1 - morph) + a * morph);
      canvas.drawOval(
        Rect.fromCenter(
            center: Offset.zero, width: 40, height: 24 + 16 * merge),
        Paint()
          ..color = Color.lerp(
              const Color(0xFFC44BE8), const Color(0xFF4B4BD6), i / 7)!,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Petals old) => true;
}
