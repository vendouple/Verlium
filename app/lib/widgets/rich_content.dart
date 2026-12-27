import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter_math_fork/flutter_math.dart';

import '../api/models.dart';
import '../theme.dart';
import 'answer_visuals.dart';
import 'chart_view.dart';
import 'html_widget_view.dart';
import 'markdown.dart';

/// A piece of an assistant message: markdown text, display math, a chart, an interactive widget,
/// or a visual whose fence hasn't closed yet (still streaming).
sealed class Segment {}

class TextSeg extends Segment {
  final String text;
  TextSeg(this.text);
}

class MathSeg extends Segment {
  final String tex;
  MathSeg(this.tex);
}

class ChartSeg extends Segment {
  final String json;
  ChartSeg(this.json);
}

class WidgetSeg extends Segment {
  final String html;
  WidgetSeg(this.html);
}

/// A native static visual: ```matrix, ```compare or ```flow with a JSON body.
class VisualSeg extends Segment {
  final String lang, json;
  VisualSeg(this.lang, this.json);
}

/// A ```card: a titled card around ordinary answer content (markdown and maths), e.g. the given values of a
/// question, its final answer, or what to write for homework. The first line, when it is a heading (`### Given`)
/// or only bold (`**Final answer**`), is the title; the fence may name a tint: ```card green.
class CardSeg extends Segment {
  final String? title, tint;
  final String body;
  CardSeg(this.title, this.body, this.tint);

  factory CardSeg.parse(String info, String body) {
    final lines = body.trimLeft().split('\n');
    final first = lines.isEmpty ? '' : lines.first.trim();
    final m = RegExp(r'^(?:#{1,6}\s+(.+)|\*\*(.+)\*\*:?)$').firstMatch(first);
    final title = m == null ? null : (m.group(1) ?? m.group(2))!.trim();
    final rest = m == null ? body.trim() : lines.skip(1).join('\n').trim();
    final tint = info.trim().split(RegExp(r'\s+')).firstOrNull;
    return CardSeg(title, rest, tint == null || tint.isEmpty ? null : tint);
  }
}

/// A `---` rule between sections, given more room than markdown's own.
class DividerSeg extends Segment {}

class PendingSeg extends Segment {
  final String kind;
  final int chars;
  PendingSeg(this.kind, this.chars);
}

const _nativeLangs = {'matrix', 'compare', 'flow'};
const _visualLangs = {'chart', 'widget', 'html', 'svg', 'math', 'latex', 'tex', 'card', ..._nativeLangs};

// ```lang info ... ```   |   $$ ... $$   |   \[ ... \]
final _blockRe = RegExp(r'```([\w-]*)([^\n]*)\n([\s\S]*?)(?:```|$)|\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]');

List<Segment> splitSegments(String text) {
  final out = <Segment>[];
  var pos = 0;
  void addText(String t) {
    // A line that is only --- / *** / ___ is a section divider. Split there so it can't turn the line above it
    // into a setext heading, and so it gets ChatGPT's wider spacing.
    // Lines inside ordinary code fences (YAML front matter, diffs) are left alone.
    var start = 0;
    for (final m in RegExp(r'^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$', multiLine: true).allMatches(t)) {
      if ('```'.allMatches(t.substring(0, m.start)).length.isOdd) continue;
      final p = t.substring(start, m.start);
      if (p.trim().isNotEmpty) out.add(TextSeg(p));
      out.add(DividerSeg());
      start = m.end;
    }
    final rest = t.substring(start);
    if (rest.trim().isNotEmpty) out.add(TextSeg(rest));
  }

  for (final m in _blockRe.allMatches(text)) {
    final full = m.group(0)!;
    final lang = (m.group(1) ?? '').toLowerCase();
    if (full.startsWith('```') && !_visualLangs.contains(lang)) continue; // ordinary code: leave to markdown
    addText(text.substring(pos, m.start));
    pos = m.end;
    if (full.startsWith('```')) {
      final body = m.group(3)!;
      final closed = full.trimRight().endsWith('```') && full.length > 6 + lang.length;
      if (lang == 'card') {
        out.add(CardSeg.parse(m.group(2)!, body)); // a card is text: show it while it streams
      } else if (!closed) {
        out.add(PendingSeg(lang, body.length));
      } else if (_nativeLangs.contains(lang)) {
        out.add(VisualSeg(lang, body));
      } else if (lang == 'chart') {
        out.add(ChartSeg(body));
      } else if (lang == 'math' || lang == 'latex' || lang == 'tex') {
        out.add(MathSeg(body.trim()));
      } else {
        out.add(WidgetSeg(body));
      }
    } else {
      out.add(MathSeg((m.group(4) ?? m.group(5))!.trim()));
    }
  }
  addText(text.substring(pos));
  // Ordinary code fences that were skipped above are still inside the text segments, intact.
  return _mergeText(out);
}

List<Segment> _mergeText(List<Segment> segs) {
  final out = <Segment>[];
  for (final s in segs) {
    if (s is TextSeg && out.isNotEmpty && out.last is TextSeg) {
      out[out.length - 1] = TextSeg((out.last as TextSeg).text + s.text);
    } else {
      out.add(s);
    }
  }
  return out;
}

/// Flutter concatenates selected fragments without separators, even across
/// Markdown paragraphs. Keep visual block boundaries in copied and quoted text.
class PassageSelection extends StatefulWidget {
  final Widget child;
  const PassageSelection({super.key, required this.child});

  @override
  State<PassageSelection> createState() => _PassageSelectionState();
}

class _PassageSelectionState extends State<PassageSelection> {
  final _delegate = _ParagraphDelegate();

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(delegate: _delegate, child: widget.child);
}

class _ParagraphDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final text = StringBuffer();
    double? bottom;
    for (final child in selectables) {
      final piece = child.getSelectedContent()?.plainText;
      if (piece == null || piece.isEmpty) continue;
      final rects = child.value.selectionRects;
      if (rects.isNotEmpty) {
        final transform = getTransformFrom(child);
        // Inline fragments (such as text around a citation) can share a line.
        if (bottom != null && MatrixUtils.transformRect(transform, rects.first).top >= bottom) {
          text.writeln();
        }
        bottom = MatrixUtils.transformRect(transform, rects.last).bottom;
      }
      text.write(piece);
    }
    return text.isEmpty ? null : SelectedContent(plainText: text.toString());
  }
}

/// Assistant message body: markdown + LaTeX + charts + interactive widgets.
class RichContent extends StatelessWidget {
  final String data;
  final List<Citation> citations;
  final void Function(Citation c)? onCitation;
  final double fontSize, lineHeight;
  const RichContent({
    super.key,
    required this.data,
    this.citations = const [],
    this.onCitation,
    this.fontSize = 16,
    this.lineHeight = 26,
  });

  @override
  Widget build(BuildContext context) {
    final segs = splitSegments(data);
    if (segs.length == 1 && segs.first is TextSeg) {
      return VMarkdown(data: data, citations: citations, onCitation: onCitation, fontSize: fontSize, lineHeight: lineHeight);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, s) in segs.indexed)
        switch (s) {
          TextSeg(:final text) => VMarkdown(
              data: text, citations: citations, onCitation: onCitation, fontSize: fontSize, lineHeight: lineHeight),
          MathSeg(:final tex) => DisplayMath(tex: tex, fontSize: fontSize),
          VisualSeg(:final lang, :final json) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: nativeVisual(lang, json) ??
                  VMarkdown(data: '```$lang\n$json\n```', fontSize: fontSize, lineHeight: lineHeight),
            ),
          DividerSeg() => Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Divider(height: 1, thickness: 1, color: context.v.hairline),
            ),
          ChartSeg(:final json) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: ChartView(key: ValueKey('chart$i${json.hashCode}'), spec: json),
            ),
          WidgetSeg(:final html) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: HtmlWidgetView(key: ValueKey('w$i${html.hashCode}'), html: html),
            ),
          CardSeg(:final title, :final body, :final tint) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: VisualCard(
                title: title,
                accent: tint,
                text: true,
                child: RichContent(
                    data: body, citations: citations, onCitation: onCitation, fontSize: fontSize, lineHeight: lineHeight),
              ),
            ),
          PendingSeg() => _Pending(seg: s),
        },
    ]);
  }
}

class DisplayMath extends StatelessWidget {
  final String tex;
  final double fontSize;
  const DisplayMath({super.key, required this.tex, this.fontSize = 16});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    // ChatGPT-style display maths: centred, ~1.21× body text, bright, with room above and below so
    // worked steps stand apart from the prose. Wide equations scroll sideways instead of overflowing.
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 22),
      child: LayoutBuilder(
        builder: (context, c) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: c.maxWidth),
            child: Center(
              child: Math.tex(
                tex,
                mathStyle: MathStyle.display,
                textStyle: TextStyle(fontSize: fontSize * 1.21, color: v.textTitle),
                onErrorFallback: (e) => Text('\$\$$tex\$\$',
                    style: TextStyle(fontFamily: 'Consolas', fontSize: fontSize - 4, color: v.textMuted)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Pending extends StatelessWidget {
  final PendingSeg seg;
  const _Pending({required this.seg});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final what = switch (seg.kind) { 'chart' => 'Drawing chart', 'matrix' || 'compare' || 'flow' => 'Drawing diagram', 'math' || 'latex' || 'tex' => 'Writing maths', _ => 'Building interactive visual' };
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      height: 120,
      decoration: BoxDecoration(
        color: v.tonal,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: v.outline),
      ),
      child: Center(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: v.primary)),
          const SizedBox(width: 12),
          Text('$what…', style: vText(14, 20, color: v.textStrong)),
          const SizedBox(width: 8),
          Text('${seg.chars} chars', style: vText(12, 16, color: v.textMuted)),
        ]),
      ),
    );
  }
}
