// 1.4.0: "Ask about this" always works from the right-click / long-press menu, and clicking it opens the side chat.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/chat_panel.dart';
import 'package:verlium/widgets/rich_content.dart';

NotebookStore _store() => NotebookStore('nb1')
  ..loading = false
  ..notebook = Notebook.fromJson({'id': 'nb1', 'title': 'LA', 'summary': ''})
  ..sources = [
    Source.fromJson({'id': 's1', 'notebook_id': 'nb1', 'kind': 'pdf', 'title': 'Book', 'status': 'ready'}),
  ]
  ..messages.addAll([
    ChatMessage(id: 'u1', role: 'user', content: 'Solve it'),
    ChatMessage(id: 'a1', role: 'assistant', content: 'First answer paragraph.'),
    ChatMessage(id: 'u2', role: 'user', content: 'And this one'),
    ChatMessage(id: 'a2', role: 'assistant', content: 'Second answer paragraph.'),
  ]);

Future<NotebookStore> _pump(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  // A running app clears a selection when its region loses focus (tests otherwise skip that).
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final store = _store();
  await t.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: Scaffold(body: ChatPanel(store: store))));
  await t.pumpAndSettle();
  return store;
}

void main() {
  testWidgets('Select all, then clicking the chip opens the side chat with that answer', (t) async {
    final store = await _pump(t, const Size(1100, 820));
    await t.tap(find.byType(RichContent).last, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    await t.tap(find.byType(AskChip));
    await t.pumpAndSettle();
    expect(store.asides['a2']?.open, isTrue);
    expect(find.byType(AsidePanel), findsOneWidget);
  });

  testWidgets('right-click with nothing selected still offers Ask about this answer', (t) async {
    final store = await _pump(t, const Size(1100, 820));
    await t.tap(find.byType(RichContent).first, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Ask about this answer'), findsOneWidget);
    expect(find.text('Ask about an area'), findsOneWidget);
    await t.tap(find.text('Ask about this answer'));
    await t.pumpAndSettle();
    expect(store.asides['a1']?.open, isTrue);
    expect(find.byType(AsidePanel), findsOneWidget);
  });

  testWidgets('right-click Ask about an area starts the box on that answer', (t) async {
    await _pump(t, const Size(1100, 820));
    await t.tap(find.byType(RichContent).first, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Ask about an area'));
    await t.pumpAndSettle();
    expect(find.byType(SnipOverlay), findsOneWidget);
  });

  testWidgets('Select all highlights the whole answer as one block', (t) async {
    await _pump(t, const Size(1100, 820));
    await t.tap(find.byType(RichContent).last, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('whole-answer-a2')), findsOneWidget);
    expect(find.byKey(const ValueKey('whole-answer-a1')), findsNothing);
  });

  testWidgets('phones: long-press on text selects it and the menu offers Ask about this', (t) async {
    await _pump(t, const Size(390, 800));
    final text = t.getRect(find.text('Second answer paragraph.', findRichText: true));
    await t.longPressAt(text.topLeft + const Offset(12, 10)); // on the first word
    await t.pumpAndSettle();
    expect(find.text('Ask about this'), findsOneWidget);
    expect(find.text('Ask about this answer'), findsNothing); // the sheet stays shut while text is selected
  });

  testWidgets('phones: long-press where there is no text opens the answer sheet', (t) async {
    await _pump(t, const Size(390, 800));
    final box = t.getRect(find.byType(RichContent).last);
    await t.longPressAt(Offset(box.right - 4, box.center.dy)); // past the end of the short line
    await t.pumpAndSettle();
    expect(find.text('Ask about this answer'), findsOneWidget);
    expect(find.text('Ask about an area'), findsOneWidget);
    await t.tap(find.text('Select all').last);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('whole-answer-a2')), findsOneWidget);
  });
}
