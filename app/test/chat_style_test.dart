// Phase 2 chat style (docs/CHAT_STYLE_PLAN.md): native visuals, dividers, layout at desktop and phone widths.
//
// Screenshots for comparing with docs/ui/chat-style-refs: set VERLIUM_SHOTS=1 and run with --update-goldens.
// They need real fonts, so they're written only on a machine that has Segoe UI (Windows), and never checked in CI.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/answer_visuals.dart';
import 'package:verlium/widgets/rich_content.dart';

const sample = r'''## Exercise 1

Solve the system with LU factorisation.

### Step 1: Factor A = LU

```compare
{"items": [
 {"title": "Lower triangular matrix (L)", "matrix": {"rows": [[1,0,0],[3,1,0],[4,5,1]], "highlight": "lower"}, "color": "green", "caption": "All entries above the main diagonal are zero."},
 {"title": "Upper triangular matrix (U)", "matrix": {"rows": [[2,3,4],[0,1,5],[0,0,-6]], "highlight": "upper"}, "color": "blue", "caption": "All entries below the main diagonal are zero."}
]}
```

An upper triangular matrix should look familiar: it is what Gaussian elimination gives you.

### Step 2: Back substitution
Solve Ux = y, starting from the bottom row.

$$2x_3 = 4$$

So

$$\boxed{x_3 = 2}$$

Substitute into the second equation:

$$3x_2 + 2 = 7$$

$$\boxed{x_2 = \tfrac{5}{3}}$$

```matrix
{"title": "Eliminating column 1", "rows": [[2,3,4],[6,10,17],[8,17,35]], "colors": [["green","",""],["red","",""],["red","",""]], "row_notes": ["", "R_2 - 3R_1", "R_3 - 4R_1"], "legend": [{"color": "green", "label": "pivot"}, {"color": "red", "label": "to eliminate"}]}
```

```flow
{"steps": [{"title": "Original problem", "tex": "Ax = b"}, {"title": "Factor", "tex": "A = LU", "color": "blue"}, {"title": "Forward substitution", "tex": "Ly = b"}, {"title": "Back substitution", "tex": "Ux = y"}, {"title": "Answer", "tex": "x", "color": "green"}]}
```

---

## Summary

| Question | What you need to do |
| --- | --- |
| 1 | Factor, then two substitutions |
| 2 | Same method, 4 × 4 |

Want me to do Exercise 2 the same way?''';

Widget _wrap(Widget w, double width, {Brightness b = Brightness.dark}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(b),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Center(
            child: Builder(
              builder: (context) => Container(
                key: const ValueKey('answer'),
                width: width,
                color: context.v.panel, // the chat panel the answer sits on
                padding: const EdgeInsets.all(16),
                child: w,
              ),
            ),
          ),
        ),
      ),
    );

Future<void> _loadFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final f in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(f['family'] as String);
    for (final a in (f['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(a['asset'] as String));
    }
    await loader.load();
  }
  final ui = FontLoader('Google Sans Flex');
  for (final name in ['segoeui.ttf', 'seguisb.ttf']) {
    final file = File('C:/Windows/Fonts/$name');
    if (file.existsSync()) ui.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await ui.load();
}

void main() {
  final shots = Platform.environment['VERLIUM_SHOTS'] == '1' && File('C:/Windows/Fonts/segoeui.ttf').existsSync();
  if (shots) setUpAll(_loadFonts);

  test('dividers split sections but not code blocks or tables', () {
    final segs = splitSegments('A\n---\nB\n```yaml\na: 1\n---\nb: 2\n```\n| a | b |\n| --- | --- |\n| 1 | 2 |');
    expect(segs.whereType<DividerSeg>().length, 1);
    expect(segs.whereType<TextSeg>().map((s) => s.text).join(), contains('a: 1\n---\nb: 2'));
  });

  test('native visual blocks become visual segments; broken JSON falls back', () {
    final segs = splitSegments('x\n```matrix\n{"rows": [[1,2],[3,4]]}\n```\n```flow\n{"steps": ["a", "b"]}\n```');
    expect(segs.whereType<VisualSeg>().map((s) => s.lang), ['matrix', 'flow']);
    expect(nativeVisual('compare', '{not json'), isNull);
    expect(parseVisual('[[1,2],[3,4]]'), {'rows': [[1, 2], [3, 4]]});
  });

  for (final (name, width) in [('desktop', 792.0), ('phone', 380.0)]) {
    for (final b in [Brightness.dark, Brightness.light]) {
      testWidgets('sample answer lays out on $name (${b.name})', (t) async {
        t.view.physicalSize = Size(width, 3400);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(_wrap(const RichContent(data: sample), width, b: b));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull); // no overflow at either width
        expect(find.byType(MatrixView), findsNWidgets(3));
        expect(find.byType(FlowView), findsOneWidget);
        expect(find.byType(Divider), findsOneWidget);
        expect(find.byType(Math), findsWidgets);
        if (shots) {
          await expectLater(find.byKey(const ValueKey('answer')), matchesGoldenFile('shots/chat_${name}_${b.name}.png'));
        }
      });
    }
  }
}
