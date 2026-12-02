import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'logo.dart';

/// The splash screen (2.1.0). It picks up from the system splash (the same mark on the page colour), gently opens
/// the book, then keeps a slight motion going while the app loads (server address, sign-in): the mark breathes,
/// the spark twinkles and a soft glow pulses behind it. Then it fades into the first screen.
///
/// [boot] is the start-up work; [builder] makes the first screen once it's done. The splash stays at least
/// [minimum] so it never just flickers, and the first screen is built underneath before it fades away.
class SplashGate extends StatefulWidget {
  final Future<void> boot;
  final WidgetBuilder builder;
  final Duration minimum;
  const SplashGate({super.key, required this.boot, required this.builder, this.minimum = const Duration(milliseconds: 1400)});

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> with TickerProviderStateMixin {
  late final _intro = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..forward();
  // The slight motion while loading: one slow breath, repeated.
  late final _idle = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat();
  late final _outro = AnimationController(vsync: this, duration: const Duration(milliseconds: 380));
  bool _ready = false, _gone = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    // A failed load leaves the app unconfigured: it opens on the connect screen instead of hanging here.
    final boot = widget.boot.then<void>((_) {}, onError: (Object _) {});
    await Future.wait([boot, Future<void>.delayed(widget.minimum)]);
    if (!mounted) return;
    setState(() => _ready = true);
    await WidgetsBinding.instance.endOfFrame; // the first screen is laid out under the splash
    if (!mounted) return;
    await _outro.forward();
    _idle.stop();
    if (mounted) setState(() => _gone = true);
  }

  @override
  void dispose() {
    _intro.dispose();
    _idle.dispose();
    _outro.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(fit: StackFit.expand, children: [
      if (_ready) Builder(builder: widget.builder),
      if (!_gone)
        AnimatedBuilder(
          animation: Listenable.merge([_intro, _idle, _outro]),
          builder: (context, _) {
            final out = Curves.easeInCubic.transform(_outro.value);
            return IgnorePointer(
              ignoring: _outro.value > 0,
              child: Opacity(
                opacity: 1 - out,
                child: _SplashView(intro: _intro.value, idle: _idle.value, out: out),
              ),
            );
          },
        ),
    ]);
  }
}

class _SplashView extends StatelessWidget {
  final double intro, idle, out; // 0..1 each
  const _SplashView({required this.intro, required this.idle, required this.out});

  double _range(double t, double a, double b, Curve c) => c.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    // It starts exactly as the system splash left it; then the book folds a little and eases open, the spark
    // pulses and the name fades in. The breathing joins in gradually, so there's no jump between the two.
    final pages = 1 - .12 * math.sin(math.pi * _range(intro, 0, .6, Curves.easeInOut));
    final pop = .2 * math.sin(math.pi * _range(intro, .2, .75, Curves.easeOut));
    final word = _range(intro, .45, 1, Curves.easeOutCubic);
    final calm = _range(intro, .5, 1, Curves.easeInOut); // how much of the idle motion is on
    final wave = math.sin(2 * math.pi * idle); // -1..1, one slow breath
    final breathe = 1 + .025 * wave * calm;
    final spark = 1 + pop + .1 * math.sin(2 * math.pi * idle + 1.2) * calm;
    final twist = .18 * math.sin(2 * math.pi * idle) * calm;
    final glow = (.22 + .12 * wave) * calm;
    return Material(
      color: v.bg,
      child: Center(
        child: Transform.scale(
          scale: 1 + .08 * out,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 54), // balances the name, so the mark stays where the system splash had it
            SizedBox.square(
              dimension: 96,
              child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
                // A soft glow in the logo's colours, pulsing with the breath.
                Positioned(
                  left: -48,
                  right: -48,
                  top: -48,
                  bottom: -48,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(colors: [
                          const Color(0xFF6F62FF).withValues(alpha: glow),
                          const Color(0xFF6F62FF).withValues(alpha: 0),
                        ]),
                      ),
                    ),
                  ),
                ),
                Transform.scale(
                  scale: breathe,
                  child: CustomPaint(
                    size: const Size.square(96),
                    painter: VerliumMarkPainter(pages: pages, spark: spark, sparkTurn: twist),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 20),
            Opacity(
              opacity: word,
              child: Transform.translate(
                offset: Offset(0, 8 * (1 - word)),
                child: Text('Verlium', style: vText(28, 34, weight: FontWeight.w600, color: v.textTitle)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
