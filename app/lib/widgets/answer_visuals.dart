import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import '../theme.dart';

/// Static visuals the model writes as small JSON blocks (```matrix, ```compare, ```flow), drawn natively so
/// an answer can hold many of them without webviews. They share one card style (docs/CHAT_STYLE_PLAN.md §C):
/// a card one step lighter than the chat, 16 radius, hairline border, 16 padding, bold title, muted caption.

/// The tint names the model may use, mapped to (text colour, cell fill).
(Color, Color)? tint(VTokens v, Object? name) => switch ('$name'.toLowerCase()) {
      'green' || 'g' => (v.green, v.greenFill),
      'blue' || 'b' => (v.blue, v.blueFill),
      'red' || 'r' => (v.red, v.redFill),
      'amber' || 'orange' || 'yellow' || 'a' => (v.amber, v.amberFill),
      'grey' || 'gray' || 'muted' => (v.textMuted, v.greyFill),
      _ => null,
    };

/// Parses a visual block; null (shown as code) when the JSON is broken.
Map<String, dynamic>? parseVisual(String body) {
  try {
    final j = jsonDecode(body.trim());
    return j is Map<String, dynamic> ? j : (j is List ? {'rows': j} : null);
  } catch (_) {
    return null;
  }
}

class VisualCard extends StatelessWidget {
  final String? title, caption;
  final Widget child;
  final bool fill;

  /// A tint name (green, blue, red, amber, grey): colours the title and the border, e.g. a final-answer card.
  final String? accent;

  /// Text content (a ```card): laid out from the left edge instead of centred like a diagram.
  final bool text;
  const VisualCard(
      {super.key, this.title, this.caption, required this.child, this.fill = false, this.accent, this.text = false});

  @override
  Widget build(BuildContext context) {
    // EqualHeightRow measures each card with unbounded height first, then lays it out at the row's height.
    if (!fill) return _card(context, false);
    return LayoutBuilder(builder: (context, c) => _card(context, c.hasBoundedHeight));
  }

  Widget _card(BuildContext context, bool fill) {
    final v = context.v;
    final t = tint(v, accent);
    return Container(
      width: text ? double.infinity : null,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: v.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t == null ? v.cardBorder : t.$1.withValues(alpha: .55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (title != null && title!.isNotEmpty) ...[
            Text(title!, style: vText(15, 22, weight: FontWeight.w600, color: t?.$1 ?? v.textTitle)),
            SizedBox(height: text ? 6 : 14),
          ],
          if (text)
            child
          else if (fill)
            Expanded(child: Center(child: child))
          else
            Center(child: child),
          if (caption != null && caption!.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(caption!, style: vText(14, 20, color: v.textMuted)),
          ],
        ],
      ),
    );
  }
}

/// Text that may be TeX: "$...$" or anything with a backslash, ^ or _ is typeset, plain words stay text.
Widget texOrText(String s, TextStyle style) {
  var t = s.trim();
  final dollars = t.length > 1 && t.startsWith(r'$') && t.endsWith(r'$');
  if (dollars) t = t.replaceAll(RegExp(r'^\$+|\$+$'), '');
  final looksTex = dollars || RegExp(r'[\\^_{}]').hasMatch(t) || RegExp(r'^-?[\d.]+$').hasMatch(t);
  if (!looksTex) return Text(t, style: style, textAlign: TextAlign.center);
  return Math.tex(t,
      mathStyle: MathStyle.text,
      textStyle: style,
      onErrorFallback: (_) => Text(t, style: style, textAlign: TextAlign.center));
}

// ---- matrix ----------------------------------------------------------------------------------------------

/// {"rows": [[2,0,0],[3,1,0]], "colors": [["green","",""],...] | "highlight": "lower|upper|diagonal|all",
///  "color": "green", "label": "L =", "row_notes": ["", "R_2 - 3R_1"], "legend": [{"color":"green","label":"…"}],
///  "title": "…", "caption": "…", "zeros_muted": true}
class MatrixView extends StatelessWidget {
  final Map<String, dynamic> spec;
  final bool card;
  const MatrixView({super.key, required this.spec, this.card = true});

  @override
  Widget build(BuildContext context) {
    final grid = _MatrixGrid(spec: spec);
    final legend = (spec['legend'] as List?)?.whereType<Map>().toList() ?? const [];
    final body = Column(mainAxisSize: MainAxisSize.min, children: [
      grid,
      if (legend.isNotEmpty) ...[const SizedBox(height: 14), _Legend(items: legend)],
    ]);
    if (!card) return body;
    return VisualCard(title: spec['title'] as String?, caption: spec['caption'] as String?, child: body);
  }
}

class _MatrixGrid extends StatelessWidget {
  final Map<String, dynamic> spec;
  const _MatrixGrid({required this.spec});

  List<List<String>> get rows => [
        for (final r in (spec['rows'] as List? ?? const []))
          if (r is List) [for (final c in r) c is double && c == c.roundToDouble() ? '${c.toInt()}' : '$c'],
      ];

  String? _colorAt(int i, int j, int n) {
    final colors = spec['colors'];
    if (colors is List && i < colors.length && colors[i] is List && j < (colors[i] as List).length) {
      final c = '${(colors[i] as List)[j] ?? ''}';
      return c.isEmpty ? null : c;
    }
    final base = '${spec['color'] ?? 'blue'}';
    return switch ('${spec['highlight'] ?? ''}') {
      'lower' => j <= i ? base : null,
      'upper' => j >= i ? base : null,
      'strict_lower' => j < i ? base : null,
      'strict_upper' => j > i ? base : null,
      'diagonal' => i == j ? base : null,
      'all' => base,
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final r = rows;
    if (r.isEmpty) return const SizedBox.shrink();
    final cols = r.map((x) => x.length).reduce(math.max);
    final notes = (spec['row_notes'] as List?)?.map((e) => '${e ?? ''}').toList() ?? const [];
    final label = spec['label'] as String?;
    final mutedZeros = spec['zeros_muted'] != false;
    return LayoutBuilder(builder: (context, c) {
      final avail = c.maxWidth.isFinite ? c.maxWidth : 600.0;
      final reserved = (label != null ? 60 : 0) + (notes.any((n) => n.isNotEmpty) ? 110 : 0) + 28;
      final size = ((avail - reserved) / cols - 6).clamp(34.0, 64.0);
      final fs = (size * .4).clamp(14.0, 22.0);
      Widget cell(int i, int j) {
        final text = j < r[i].length ? r[i][j] : '';
        final name = _colorAt(i, j, cols);
        final isZero = RegExp(r'^\s*-?0(\.0+)?\s*$').hasMatch(text);
        final t = name == null ? null : tint(v, name);
        final fg = t?.$1 ?? (isZero && mutedZeros ? v.textMuted : v.textStrong);
        final bg = t?.$2 ?? v.greyFill.withValues(alpha: .55);
        return Container(
          width: size,
          height: size,
          margin: const EdgeInsets.all(3),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: texOrText(text, TextStyle(fontSize: fs, color: fg)),
            ),
          ),
        );
      }

      final matrix = CustomPaint(
        painter: _Brackets(v.textStrong),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < r.length; i++) Row(mainAxisSize: MainAxisSize.min, children: [for (var j = 0; j < cols; j++) cell(i, j)]),
          ]),
        ),
      );
      return Row(mainAxisSize: MainAxisSize.min, children: [
        if (label != null) ...[texOrText(label, TextStyle(fontSize: fs + 1, color: v.textTitle)), const SizedBox(width: 10)],
        matrix,
        if (notes.any((n) => n.isNotEmpty)) ...[
          const SizedBox(width: 10),
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (var i = 0; i < r.length; i++)
              SizedBox(
                height: size + 6,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: i < notes.length && notes[i].isNotEmpty
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.arrow_back_rounded, size: 14, color: v.amber),
                          const SizedBox(width: 4),
                          texOrText(notes[i], TextStyle(fontSize: 14, color: v.amber)),
                        ])
                      : const SizedBox.shrink(),
                ),
              ),
          ]),
        ],
      ]);
    });
  }
}

class _Brackets extends CustomPainter {
  final Color color;
  _Brackets(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;
    const arm = 7.0;
    final l = Path()
      ..moveTo(arm + 1, 1)
      ..lineTo(1, 1)
      ..lineTo(1, size.height - 1)
      ..lineTo(arm + 1, size.height - 1);
    final r = Path()
      ..moveTo(size.width - arm - 1, 1)
      ..lineTo(size.width - 1, 1)
      ..lineTo(size.width - 1, size.height - 1)
      ..lineTo(size.width - arm - 1, size.height - 1);
    canvas
      ..drawPath(l, p)
      ..drawPath(r, p);
  }

  @override
  bool shouldRepaint(_Brackets old) => old.color != color;
}

class _Legend extends StatelessWidget {
  final List<Map> items;
  const _Legend({required this.items});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Wrap(spacing: 16, runSpacing: 8, alignment: WrapAlignment.center, children: [
      for (final it in items)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: tint(v, it['color'])?.$2 ?? v.greyFill,
              border: Border.all(color: tint(v, it['color'])?.$1 ?? v.textMuted),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 6),
          Text('${it['label'] ?? ''}', style: vText(13, 18, color: v.text)),
        ]),
    ]);
  }
}

// ---- compare ---------------------------------------------------------------------------------------------

/// {"items": [{"title": "Lower triangular (L)", "matrix": {...} | "tex": "..." | "text": "..." |
///   "sequence": ["y_1","y_2","y_3"], "color": "green", "caption": "..."}, ...], "title": "...", "caption": "..."}
/// Two or three cards side by side; stacked on narrow screens.
class CompareView extends StatelessWidget {
  final Map<String, dynamic> spec;
  const CompareView({super.key, required this.spec});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final items = (spec['items'] as List? ?? const []).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (spec['title'] is String) ...[
        Text(spec['title'], style: vText(15, 22, weight: FontWeight.w600, color: v.textTitle)),
        const SizedBox(height: 10),
      ],
      LayoutBuilder(builder: (context, c) {
        final side = c.maxWidth >= 260.0 * items.length + 12 * (items.length - 1) && items.length <= 3;
        if (!side) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, it) in items.indexed) ...[if (i > 0) const SizedBox(height: 12), _cardFor(context, it, false)],
          ]);
        }
        return EqualHeightRow(gap: 12, children: [for (final it in items) _cardFor(context, it, true)]);
      }),
      if (spec['caption'] is String) ...[
        const SizedBox(height: 10),
        Text(spec['caption'], style: vText(14, 20, color: v.textMuted)),
      ],
    ]);
  }

  Widget _cardFor(BuildContext context, Map<String, dynamic> it, bool fill) {
    final v = context.v;
    final color = tint(v, it['color']);
    Widget body;
    if (it['matrix'] is Map) {
      final m = (it['matrix'] as Map).cast<String, dynamic>();
      body = MatrixView(spec: {if (it['color'] != null) 'color': it['color'], ...m}, card: false);
    } else if (it['matrix'] is List) {
      body = MatrixView(spec: {'rows': it['matrix'], 'highlight': 'all', 'color': it['color'] ?? 'blue'}, card: false);
    } else if (it['sequence'] is List) {
      body = _Sequence(items: [for (final s in it['sequence'] as List) '$s'], color: color?.$1 ?? v.primary,
          vertical: it['vertical'] == true);
    } else if (it['tex'] is String) {
      body = Math.tex(it['tex'],
          mathStyle: MathStyle.display,
          textStyle: TextStyle(fontSize: 19, color: color?.$1 ?? v.textTitle),
          onErrorFallback: (_) => Text(it['tex'], style: vText(15, 22, color: v.text)));
      body = SingleChildScrollView(scrollDirection: Axis.horizontal, child: body);
    } else {
      body = Text('${it['text'] ?? ''}', style: vText(15, 23, color: color?.$1 ?? v.text));
    }
    return VisualCard(title: it['title'] as String?, caption: it['caption'] as String?, fill: fill, child: body);
  }
}

/// Children side by side with equal widths, all as tall as the tallest (cards in a compare row).
class EqualHeightRow extends MultiChildRenderObjectWidget {
  final double gap;
  const EqualHeightRow({super.key, this.gap = 12, required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => RenderEqualRow(gap);

  @override
  void updateRenderObject(BuildContext context, RenderEqualRow renderObject) => renderObject.gap = gap;
}

class _EqualRowData extends ContainerBoxParentData<RenderBox> {}

class RenderEqualRow extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _EqualRowData>, RenderBoxContainerDefaultsMixin<RenderBox, _EqualRowData> {
  double _gap;
  RenderEqualRow(this._gap);

  set gap(double g) {
    if (g != _gap) {
      _gap = g;
      markNeedsLayout();
    }
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualRowData) child.parentData = _EqualRowData();
  }

  @override
  void performLayout() {
    final n = childCount;
    if (n == 0) {
      size = constraints.smallest;
      return;
    }
    final w = (constraints.maxWidth - _gap * (n - 1)) / n;
    var h = 0.0;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      c.layout(BoxConstraints(minWidth: w, maxWidth: w), parentUsesSize: true);
      h = math.max(h, c.size.height);
    }
    var x = 0.0;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      c.layout(BoxConstraints.tightFor(width: w, height: h), parentUsesSize: true);
      (c.parentData! as _EqualRowData).offset = Offset(x, 0);
      x += w + _gap;
    }
    size = constraints.constrain(Size(constraints.maxWidth, h));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// y₁ → y₂ → y₃ as tinted chips joined by arrows (the solve order of a substitution).
class _Sequence extends StatelessWidget {
  final List<String> items;
  final Color color;
  final bool vertical;
  const _Sequence({required this.items, required this.color, this.vertical = false});

  @override
  Widget build(BuildContext context) {
    final chips = <Widget>[];
    for (final (i, s) in items.indexed) {
      if (i > 0) {
        chips.add(Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(vertical ? Icons.arrow_downward_rounded : Icons.arrow_forward_rounded, size: 20, color: color),
        ));
      }
      chips.add(Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: .5)),
        ),
        child: texOrText(s, TextStyle(fontSize: 17, color: color)),
      ));
    }
    return vertical
        ? Column(mainAxisSize: MainAxisSize.min, children: chips)
        : Wrap(crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.center, children: chips);
  }
}

// ---- flow ------------------------------------------------------------------------------------------------

/// {"title": "...", "steps": [{"title": "Original problem", "tex": "Ax = b", "color": "blue"},
///   {"text": "Factor A = LU"}, ...], "caption": "..."}: boxes joined by ↓, top to bottom.
class FlowView extends StatelessWidget {
  final Map<String, dynamic> spec;
  const FlowView({super.key, required this.spec});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final steps = (spec['steps'] as List? ?? const [])
        .map((e) => e is Map ? e.cast<String, dynamic>() : <String, dynamic>{'text': '$e'})
        .toList();
    final children = <Widget>[];
    for (final (i, s) in steps.indexed) {
      if (i > 0) {
        children.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Icon(Icons.arrow_downward_rounded, size: 20, color: v.textMuted),
        ));
      }
      final t = tint(v, s['color']);
      children.add(Container(
        constraints: const BoxConstraints(minWidth: 220, maxWidth: 460),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: t?.$2 ?? v.greyFill.withValues(alpha: .6),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: t?.$1.withValues(alpha: .45) ?? v.cardBorder),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (s['title'] is String)
            Text(s['title'], textAlign: TextAlign.center, style: vText(14, 20, weight: FontWeight.w600, color: t?.$1 ?? v.textStrong)),
          if (s['tex'] is String)
            Padding(
              padding: EdgeInsets.only(top: s['title'] is String ? 4 : 0),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Math.tex(s['tex'],
                    textStyle: TextStyle(fontSize: 18, color: v.textTitle),
                    onErrorFallback: (_) => Text(s['tex'], style: vText(14, 20, color: v.text))),
              ),
            ),
          if (s['text'] is String)
            Padding(
              padding: EdgeInsets.only(top: s['title'] is String ? 2 : 0),
              child: Text(s['text'], textAlign: TextAlign.center, style: vText(14, 20, color: v.text)),
            ),
        ]),
      ));
    }
    return VisualCard(
      title: spec['title'] as String?,
      caption: spec['caption'] as String?,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// The block for a fenced visual language, or null when it isn't one of ours or the JSON is broken.
Widget? nativeVisual(String lang, String body) {
  final spec = parseVisual(body);
  if (spec == null) return null;
  return switch (lang) {
    'matrix' => MatrixView(spec: spec),
    'compare' => CompareView(spec: spec),
    'flow' => FlowView(spec: spec),
    _ => null,
  };
}
