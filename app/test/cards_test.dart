import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/answer_visuals.dart';
import 'package:verlium/widgets/rich_content.dart';

Widget _wrap(Widget w) => MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(body: SingleChildScrollView(child: SizedBox(width: 700, child: w))),
    );

/// 1.4.0: ```card blocks, titled boxes around ordinary answer content (the given values, a final answer).
void main() {
  test('a card fence becomes a titled card segment with its tint', () {
    final s = splitSegments('Text.\n\n```card green\n### Question 3: Final answer\n\$\$\\boxed{x = 3}\$\$\n```\nAfter.');
    expect(s.map((e) => e.runtimeType.toString()).toList(), ['TextSeg', 'CardSeg', 'TextSeg']);
    final c = s[1] as CardSeg;
    expect(c.title, 'Question 3: Final answer');
    expect(c.tint, 'green');
    expect(c.body, r'$$\boxed{x = 3}$$');
  });

  test('a bold first line is a title too; no title line means no title', () {
    expect((splitSegments('```card\n**Given:**\nA = 2\n```').single as CardSeg).title, 'Given:');
    final plain = splitSegments('```card\nJust a note.\n```').single as CardSeg;
    expect(plain.title, isNull);
    expect(plain.body, 'Just a note.');
    expect(plain.tint, isNull);
  });

  test('a card still streaming is shown as a card, not a placeholder', () {
    final s = splitSegments('Look:\n```card\n### Given\nA = ');
    expect(s.last, isA<CardSeg>());
    expect((s.last as CardSeg).body, 'A =');
  });

  testWidgets('renders a card with its title, text and maths', (t) async {
    await t.pumpWidget(_wrap(const RichContent(
        data: 'Before.\n\n```card\n### Given\n\$\$\\begin{aligned} x + 2y &= 7 \\\\ 3x - y &= 7 \\end{aligned}\$\$\n\n'
            'Find \$x\$ and \$y\$.\n```\n\n```card green\n### Final answer\n\$\$\\boxed{x = 3}\$\$\n```\nAfter.')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(VisualCard), findsNWidgets(2));
    expect(find.text('Given'), findsOneWidget);
    expect(find.text('Final answer'), findsOneWidget);
    expect(find.textContaining('Find'), findsOneWidget);
    expect(find.byType(Math), findsNWidgets(4)); // the system, x, y, the boxed answer
  });
}
