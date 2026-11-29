import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/state/notices.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/activity_glyphs.dart';
import 'package:verlium/widgets/chat_panel.dart';
import 'package:verlium/widgets/common.dart';
import 'package:verlium/widgets/notice_host.dart';

NotebookStore _store() => NotebookStore('nb')
  ..loading = false
  ..notebook = Notebook.fromJson({'id': 'nb', 'title': 'Maths'})
  ..sources = [
    Source.fromJson({'id': 's1', 'notebook_id': 'nb', 'title': 'Notes.pdf', 'kind': 'pdf', 'status': 'ready'}),
  ];

Future<void> _size(WidgetTester tester, double w, double h) async {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  test('notice level is guessed from the message', () {
    expect(guessLevel('Copied'), 'success');
    expect(guessLevel('Saved to notes'), 'success');
    expect(guessLevel("Couldn't reach GitHub"), 'error');
    expect(guessLevel('Upload failed: too big'), 'error');
    expect(guessLevel('Checking for app updates…'), 'info');
  });

  test('notices drop repeats and keep at most three', () {
    final n = Notices.I..items.clear();
    n.show('Copied');
    n.show('Copied');
    expect(n.items.length, 1);
    for (final m in ['a', 'b', 'c', 'd']) {
      n.show(m);
    }
    expect(n.items.map((e) => e.message), ['b', 'c', 'd']);
    n.items.clear();
  });

  testWidgets('phone composer: text on its own row, tools underneath', (tester) async {
    await _size(tester, 390, 844);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(body: ChatPanel(store: _store(), compact: true)),
    ));
    await tester.pump();
    final field = tester.getRect(find.byType(TextField));
    final plus = tester.getRect(find.byIcon(Icons.add_rounded));
    final mic = tester.getRect(find.byIcon(Icons.mic_none_rounded));
    final send = tester.getRect(find.byIcon(Icons.arrow_upward_rounded));
    expect(field.width, greaterThan(320)); // the text gets the full width
    expect(plus.top, greaterThan(field.bottom - 4)); // tools sit below the text
    expect(mic.center.dy, closeTo(plus.center.dy, 2));
    expect(send.right, greaterThan(mic.right));
    // Phone: the chat header and the disclaimer live elsewhere (top bar / nowhere).
    expect(find.text('Verlium can make mistakes, so double-check it.'), findsNothing);
    expect(find.byIcon(Icons.more_vert), findsNothing);
  });

  testWidgets('desktop keeps the one-row composer and the chat header', (tester) async {
    await _size(tester, 1200, 800);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(body: ChatPanel(store: _store())),
    ));
    await tester.pump();
    expect(find.text('Verlium can make mistakes, so double-check it.'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
  });

  testWidgets('incognito shows a dashed outline, not banners', (tester) async {
    await _size(tester, 390, 844);
    final store = _store()..incognito = true;
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(body: ChatPanel(store: store, compact: true)),
    ));
    await tester.pump();
    expect(find.textContaining("won't be saved"), findsNothing);
    expect(find.textContaining('Incognito:'), findsNothing);
    final outline = tester.widget<DashedOutline>(find.byType(DashedOutline));
    expect(outline.visible, isTrue);
  });

  testWidgets('effort drawer lists every level', (tester) async {
    await _size(tester, 390, 844);
    final store = _store();
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(onPressed: () => showEffortSheet(c, store), child: const Text('open')),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final name in ['Auto', 'Off', 'Low', 'Medium', 'High', 'XHigh', 'Max']) {
      expect(find.text(name), findsOneWidget);
    }
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(store.reasoningEffort, 'high');
  });

  testWidgets('notices sit at the top on phones', (tester) async {
    await _size(tester, 390, 844);
    Notices.I.items.clear();
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: const Scaffold(body: Stack(children: [NoticeHost()])),
    ));
    Notices.I.show('Copied');
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getTopLeft(find.text('Copied')).dy, lessThan(80));
    Notices.I.items.clear();
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('activity glyphs paint every kind', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Row(children: [for (final d in Doing.values) ActivityGlyph(d, color: Colors.white)]),
    ));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byType(ActivityGlyph), findsNWidgets(Doing.values.length));
  });
}
