import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/html_widget_view.dart';

void main() {
  testWidgets('widget page loads KaTeX with escaped TeX delimiters', (tester) async {
    late VTokens v;
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Builder(builder: (c) {
        v = c.v;
        return const SizedBox();
      }),
    ));
    final page = widgetPage('<h3>t</h3>', v, dark: true);
    expect(page, contains('katex.min.js'));
    expect(page, contains('auto-render.min.js'));
    // The JS source must say '\\(' so the string is \( : a bare ( would match any bracket.
    expect(page, contains(r"left:'\\(',right:'\\)'"));
    expect(page, contains(r"left:'\\[',right:'\\]'"));
    expect(page, contains('MutationObserver'));
  });
}
