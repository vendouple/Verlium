import 'dart:math' as math;

import 'package:flutter/material.dart';

/// What the assistant is doing right now, as a tiny looping animation (about 18 px).
enum Doing { reading, searching, thinking, writing, checking }

/// Small looping animations for work in progress: a book turning its pages while sources are read,
/// a magnifier scanning, a pencil writing, a pulsing spark while thinking. Respects reduced motion.
class ActivityGlyph extends StatefulWidget {
  final Doing doing;
  final double size;
  final Color color;
  const ActivityGlyph(this.doing, {super.key, this.size = 18, required this.color});

  @override
  State<ActivityGlyph> createState() => _ActivityGlyphState();
}

class _ActivityGlyphState extends State<ActivityGlyph> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = .5;
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: widget.size,
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, _) => CustomPaint(painter: _GlyphPainter(widget.doing, _c.value, widget.color)),
          ),
        ),
      );
}

class _GlyphPainter extends CustomPainter {
  final Doing doing;
  final double t; // 0..1, loops
  final Color color;
  _GlyphPainter(this.doing, this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * .085
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    switch (doing) {
      case Doing.reading:
        _book(canvas, s, stroke, fill);
      case Doing.searching:
        _magnifier(canvas, s, stroke);
      case Doing.writing:
        _pencil(canvas, s, stroke, fill);
      case Doing.checking:
        _tick(canvas, s, stroke);
      case Doing.thinking:
        _spark(canvas, s, fill);
    }
  }

  // Open book; one page lifts from the right, sweeps over the spine and lands on the left.
  void _book(Canvas c, double s, Paint stroke, Paint fill) {
    final spineX = s / 2, top = s * .24, bottom = s * .8;
    final left = Path()
      ..moveTo(spineX, top + s * .04)
      ..quadraticBezierTo(s * .3, top - s * .04, s * .08, top + s * .02)
      ..lineTo(s * .08, bottom)
      ..quadraticBezierTo(s * .3, bottom - s * .06, spineX, bottom);
    final right = Path()
      ..moveTo(spineX, top + s * .04)
      ..quadraticBezierTo(s * .7, top - s * .04, s * .92, top + s * .02)
      ..lineTo(s * .92, bottom)
      ..quadraticBezierTo(s * .7, bottom - s * .06, spineX, bottom);
    c.drawPath(left, stroke);
    c.drawPath(right, stroke);
    // Turning page: its outer edge travels from the right cover to the left one (cos keeps it 3D-ish).
    final p = Curves.easeInOut.transform((t * 1.25).clamp(0.0, 1.0));
    final edgeX = spineX + math.cos(p * math.pi) * s * .42;
    final lift = math.sin(p * math.pi) * s * .14;
    final page = Path()
      ..moveTo(spineX, top + s * .04)
      ..quadraticBezierTo((spineX + edgeX) / 2, top - lift, edgeX, top + s * .02 - lift * .6)
      ..lineTo(edgeX, bottom - lift * .6)
      ..quadraticBezierTo((spineX + edgeX) / 2, bottom - s * .06 - lift, spineX, bottom);
    c.drawPath(page, Paint()..color = color.withValues(alpha: .28));
    c.drawPath(page, stroke..strokeWidth = s * .06);
  }

  // Magnifier moving along a small loop, as if scanning lines.
  void _magnifier(Canvas c, double s, Paint stroke) {
    final a = t * 2 * math.pi;
    final cx = s * .44 + math.cos(a) * s * .1, cy = s * .42 + math.sin(a * 2) * s * .06;
    final r = s * .2;
    c.drawCircle(Offset(cx, cy), r, stroke);
    final d = r * .72;
    c.drawLine(Offset(cx + d, cy + d), Offset(cx + d + s * .2, cy + d + s * .2), stroke);
  }

  // Pencil writing a squiggle that grows, then lifts and starts over.
  void _pencil(Canvas c, double s, Paint stroke, Paint fill) {
    final grow = (t * 1.2).clamp(0.0, 1.0);
    final line = Path()..moveTo(s * .1, s * .82);
    const n = 24;
    Offset tip = Offset(s * .1, s * .82);
    for (var i = 1; i <= (n * grow).round(); i++) {
      final x = s * .1 + s * .7 * i / n;
      final y = s * .82 + math.sin(i / n * math.pi * 4) * s * .05;
      line.lineTo(x, y);
      tip = Offset(x, y);
    }
    c.drawPath(line, Paint()
      ..color = color.withValues(alpha: .55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * .06
      ..strokeCap = StrokeCap.round);
    // Pencil body at 45°, tip on the line's end.
    c.save();
    c.translate(tip.dx, tip.dy - (grow >= 1 ? s * .06 : 0));
    c.rotate(-math.pi / 4);
    final body = RRect.fromLTRBR(s * .1, -s * .09, s * .62, s * .09, Radius.circular(s * .03));
    c.drawRRect(body, stroke..strokeWidth = s * .075);
    final nib = Path()
      ..moveTo(0, 0)
      ..lineTo(s * .1, -s * .09)
      ..lineTo(s * .1, s * .09)
      ..close();
    c.drawPath(nib, fill);
    c.restore();
  }

  // A tick being drawn, for checking maths.
  void _tick(Canvas c, double s, Paint stroke) {
    final p = Curves.easeOut.transform((t * 1.4).clamp(0.0, 1.0));
    final path = Path()
      ..moveTo(s * .18, s * .52)
      ..lineTo(s * .42, s * .74)
      ..lineTo(s * .84, s * .28);
    for (final m in path.computeMetrics()) {
      c.drawPath(m.extractPath(0, m.length * p), stroke);
    }
  }

  // Four-point spark that breathes and turns slowly.
  void _spark(Canvas c, double s, Paint fill) {
    final k = .75 + .25 * math.sin(t * 2 * math.pi);
    c.save();
    c.translate(s / 2, s / 2);
    c.rotate(t * math.pi / 2);
    final r = s * .46 * k, w = s * .12 * k;
    final star = Path()
      ..moveTo(0, -r)
      ..quadraticBezierTo(w, -w, r, 0)
      ..quadraticBezierTo(w, w, 0, r)
      ..quadraticBezierTo(-w, w, -r, 0)
      ..quadraticBezierTo(-w, -w, 0, -r);
    c.drawPath(star, fill..color = color.withValues(alpha: .55 + .45 * k));
    c.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.t != t || old.doing != doing || old.color != color;
}
