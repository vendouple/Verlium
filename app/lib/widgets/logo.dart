import 'package:flutter/material.dart';

import '../theme.dart';

/// Verlium mark (2.1.0): an open book with a spark on the blue-to-violet gradient. The same drawing as the app
/// icon and the splash screen (app/assets/icon/verlium.png).
class VerliumLogo extends StatelessWidget {
  final double size;
  final bool showText;
  const VerliumLogo({super.key, this.size = 32, this.showText = false});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final mark = SizedBox.square(dimension: size, child: const CustomPaint(painter: VerliumMarkPainter()));
    if (!showText) return mark;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      mark,
      SizedBox(width: size * .3),
      Text('Verlium', style: vText(23, 29, weight: FontWeight.w500, color: v.textTitle)),
    ]);
  }
}

const verliumGradient = LinearGradient(
  colors: [Color(0xFF4259FF), Color(0xFF9B6BFF)],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// Paints the mark in a square: the gradient tile, then the glyph. [glyph] alone (no tile) is used by the splash
/// when it animates the two apart. Coordinates are in a 100×100 box.
class VerliumMarkPainter extends CustomPainter {
  final bool tile;
  final double pages; // 0..1: how far the book has opened (splash animation); 1 = as in the icon
  final double spark; // 0..1: the spark's scale
  final double sparkTurn; // radians: the spark's twist (splash twinkle)
  const VerliumMarkPainter({this.tile = true, this.pages = 1, this.spark = 1, this.sparkTurn = 0});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 100;
    canvas.save();
    canvas.scale(s);
    if (tile) {
      final r = RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, 100, 100), const Radius.circular(28));
      canvas.drawRRect(r, Paint()..shader = verliumGradient.createShader(const Rect.fromLTWH(0, 0, 100, 100)));
    }
    final white = Paint()..color = Colors.white;
    // The pages fold in from the spine as the book opens.
    // Left page, then the mirrored right one.
    for (final (side, alpha) in [(1.0, 1.0), (-1.0, .78)]) {
      canvas.save();
      canvas.translate(50, 0);
      canvas.scale(side * (0.15 + .85 * pages), 1);
      canvas.drawPath(_page, white..color = Colors.white.withValues(alpha: alpha));
      canvas.restore();
    }
    if (spark > 0) {
      canvas.save();
      canvas.translate(50, 30);
      canvas.rotate(sparkTurn);
      canvas.scale(spark);
      canvas.drawPath(_spark, white..color = Colors.white);
      canvas.restore();
    }
    canvas.restore();
  }

  // One page, drawn to the left of the spine (x = 0 is the spine, 3 units of gap).
  static final _page = Path()
    ..moveTo(-28, 40)
    ..lineTo(-4, 47)
    ..quadraticBezierTo(-3, 47.3, -3, 48.4)
    ..lineTo(-3, 78)
    ..quadraticBezierTo(-3, 79, -4, 78.7)
    ..lineTo(-28, 71.7)
    ..quadraticBezierTo(-29, 71.4, -29, 70.3)
    ..lineTo(-29, 41)
    ..quadraticBezierTo(-29, 39.7, -28, 40)
    ..close();

  // A four-point spark centred on the origin.
  static final _spark = Path()
    ..moveTo(0, -12)
    ..quadraticBezierTo(1.6, -1.6, 10, 0)
    ..quadraticBezierTo(1.6, 1.6, 0, 12)
    ..quadraticBezierTo(-1.6, 1.6, -10, 0)
    ..quadraticBezierTo(-1.6, -1.6, 0, -12)
    ..close();

  @override
  bool shouldRepaint(VerliumMarkPainter old) => old.tile != tile || old.pages != pages || old.spark != spark || old.sparkTurn != sparkTurn;
}
