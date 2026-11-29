// Renders a saved answer (Markdown from the server, e.g. server/evals/out/<run>/<case>.md) with the real chat
// renderer and saves a PNG, to look at answers from the evals the way the app shows them:
//
//   VERLIUM_RENDER=../server/evals/out/modes-v2/lu_page-0.md flutter test test/render_answer_test.dart --update-goldens
//
// Writes test/shots/render_<name>_<width>.png (not checked in). Skipped unless VERLIUM_RENDER is set. Widgets
// (webviews) show as a card naming them; everything else is drawn as in the app.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/rich_content.dart';

/// The app's bundled fonts (KaTeX for maths), plus a system sans for the UI font, which tests otherwise draw as boxes.
Future<void> _loadFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  for (final f in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(f['family'] as String);
    for (final a in (f['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(a['asset'] as String));
    }
    await loader.load();
  }
  const candidates = [
    'C:/Windows/Fonts/segoeui.ttf', 'C:/Windows/Fonts/seguisb.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf', '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
    '/System/Library/Fonts/Supplemental/Arial.ttf',
  ];
  for (final family in ['Google Sans Flex', 'Roboto', 'Consolas']) {
    final ui = FontLoader(family);
    for (final path in candidates) {
      final file = File(path);
      if (file.existsSync()) ui.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    }
    await ui.load();
  }
}

void main() {
  final path = Platform.environment['VERLIUM_RENDER'] ?? '';
  final width = double.tryParse(Platform.environment['VERLIUM_RENDER_WIDTH'] ?? '') ?? 792;
  testWidgets('render an answer to a PNG', (t) async {
    await t.runAsync(_loadFonts);
    // Webviews can't run in a test: an interactive widget is shown as a card naming it.
    final data = File(path).readAsStringSync().replaceAllMapped(
        RegExp(r'```widget\n([\s\S]*?)```'),
        (m) => '```card blue\n### Interactive: '
            '${RegExp(r'<h3>(.*?)</h3>').firstMatch(m[1]!)?.group(1) ?? 'widget'}\n'
            '(an interactive widget in the app)\n```');
    t.view.physicalSize = Size(width, 24000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.dark),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: const ValueKey('answer'),
              child: Container(
                width: width,
                color: const Color(0xFF212121),
                padding: const EdgeInsets.all(24),
                child: RichContent(data: data),
              ),
            ),
          ),
        ),
      ),
    ));
    await t.pump(const Duration(milliseconds: 300));
    final name = path.split(RegExp(r'[\\/]')).last.replaceAll('.md', '');
    await expectLater(find.byKey(const ValueKey('answer')), matchesGoldenFile('shots/render_${name}_${width.round()}.png'));
  }, skip: path.isEmpty);
}
