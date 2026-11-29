// 1.3.0 chat: prompt rail, jump-to-latest, two-row composer, turn titles, "ask about this" helpers.
//
// Screenshots: set VERLIUM_SHOTS=1 and run with --update-goldens (Windows only, like chat_style_test.dart).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/chat_panel.dart';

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

NotebookStore _store() {
  final s = NotebookStore('nb1')
    ..loading = false
    ..notebook = Notebook.fromJson({'id': 'nb1', 'title': 'Linear algebra', 'summary': 'Notes on LU.'})
    ..sources = [
      Source.fromJson({'id': 's1', 'notebook_id': 'nb1', 'kind': 'pdf', 'title': 'Book', 'status': 'ready'}),
    ];
  final t0 = DateTime(2026, 11, 29, 10);
  for (var i = 0; i < 5; i++) {
    s.messages.add(ChatMessage(
      id: 'u$i',
      role: 'user',
      content: 'Explain and do question ${i + 1} for the new concepts from high school and revise. This is also '
          'for my exam next week so please be thorough',
      createdAt: t0.add(Duration(minutes: i)),
    )..summary = i == 4 ? null : 'Solve LU question ${i + 1}');
    s.messages.add(ChatMessage(
      id: 'a$i',
      role: 'assistant',
      content: '## Question ${i + 1}\n\n${List.filled(14, 'A paragraph of working that takes up some room.').join('\n\n')}'
          '\n\n\$\$\\boxed{x = ${i + 2}}\$\$',
      createdAt: t0.add(Duration(minutes: i)),
    )..summary = 'Factored A into L and U, then solved by forward and back substitution.');
  }
  return s;
}

void main() {
  final shots = Platform.environment['VERLIUM_SHOTS'] == '1' && File('C:/Windows/Fonts/segoeui.ttf').existsSync();
  if (shots) setUpAll(_loadFonts);

  test('reasoning headings get their own paragraph', () {
    expect(tidyThinking('Done.**Planning matrix use**\n\nNext'), 'Done.\n\n**Planning matrix use**\n\nNext');
    expect(tidyThinking('**First**\n\nText'), '**First**\n\nText');
  });

  test('turn titles prefer the model summary', () {
    final m = ChatMessage(id: 'x', role: 'user', content: 'a ' * 60);
    expect(turnTitle(m).endsWith('…'), isTrue);
    m.summary = 'Solve LU questions 1-10';
    expect(turnTitle(m), 'Solve LU questions 1-10');
  });

  test('sources embedded with another model are flagged', () {
    Source src(String id, String? em) => Source.fromJson(
        {'id': id, 'notebook_id': 'nb1', 'kind': 'pdf', 'title': id, 'status': 'ready', 'embed_model': em});
    final s = NotebookStore('nb1')..sources = [src('a', 'old-embed'), src('b', 'new-embed'), src('c', null)];
    expect(s.staleEmbeddings, isEmpty); // no embeddings model set: nothing to redo
    s.embeddingsModel = 'new-embed';
    expect(s.staleEmbeddings.map((x) => x.id), ['a', 'c']);
  });

  test('aside questions quote the selected part', () {
    expect(asideQuestion('why?', 'L is lower\ntriangular', false),
        'About this part of your answer:\n> L is lower\n> triangular\n\nwhy?');
    expect(asideQuestion('', '', true), startsWith('About the part of your answer in the attached picture'));
  });

  for (final (name, size) in [('desktop', const Size(1100, 820)), ('phone', const Size(390, 820))]) {
    testWidgets('chat shows the rail, jump button and two-row composer on $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final store = _store();
      await t.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark),
        home: Scaffold(body: RepaintBoundary(key: const ValueKey('shot'), child: ChatPanel(store: store))),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(PromptRail), findsOneWidget);
      expect(find.textContaining('source'), findsNothing); // no "N sources" in the composer
      expect(find.byTooltip(name == 'phone' ? 'Add photos or files' : 'Attach images or video (or paste / drop them)'),
          findsOneWidget);

      // Scroll to the top: the ↓ button appears.
      final list = find.byType(Scrollable).first;
      t.widget<Scrollable>(list).controller!.jumpTo(0);
      await t.pumpAndSettle();
      final jump = find.byTooltip('Jump to latest');
      expect(jump, findsOneWidget);

      if (name == 'desktop') {
        // Hover the first rail line: the card shows the model's title and summary.
        final rail = t.getRect(find.byType(PromptRail));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset(rail.right - 4, rail.top + 5));
        await mouse.moveTo(Offset(rail.right - 4, rail.top + 5));
        await t.pumpAndSettle();
        expect(find.text('Solve LU question 1'), findsOneWidget);
        expect(find.textContaining('forward and back substitution'), findsWidgets);
        if (shots) {
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/v13_${name}_rail.png'));
        }
        await mouse.removePointer();
      } else if (shots) {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/v13_$name.png'));
      }

      await t.tap(jump);
      await t.pumpAndSettle();
      final c = t.widget<Scrollable>(list).controller!;
      expect(c.offset, closeTo(c.position.maxScrollExtent, 1));
    });
  }
}
