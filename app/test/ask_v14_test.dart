// 1.4.0: "Ask about this" always works from the right-click / long-press menu, and clicking it opens the side chat.
// 2.1.0: the side chat is a sub chat, opened beside the chat on desktop and as its own page on phones.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/chat_panel.dart';
import 'package:verlium/widgets/rich_content.dart';
import 'package:verlium/widgets/sub_chat.dart';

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
    expect(store.activeSubChat?.answerId, 'a2');
    expect(store.activeSubChat?.quote, contains('Second answer'));
    expect(find.byType(SubChatView), findsOneWidget);
  });

  testWidgets('right-click with nothing selected still offers Ask about this answer', (t) async {
    final store = await _pump(t, const Size(1100, 820));
    await t.tap(find.byType(RichContent).first, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Ask about this answer'), findsOneWidget);
    expect(find.text('Ask about an area'), findsOneWidget);
    await t.tap(find.text('Ask about this answer'));
    await t.pumpAndSettle();
    expect(store.activeSubChat?.answerId, 'a1');
    expect(find.byType(SubChatView), findsOneWidget);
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

  testWidgets('desktop: the sub chat opens beside the chat, can fill the column, and closes', (t) async {
    final store = await _pump(t, const Size(1300, 820));
    store.startSubChat(store.messages[3]);
    await t.pumpAndSettle();
    // Beside: the main chat is still on screen.
    expect(find.byType(SubChatView), findsOneWidget);
    expect(find.text('Second answer paragraph.', findRichText: true), findsWidgets);
    expect(find.textContaining('About this answer in'), findsOneWidget);
    await t.tap(find.byTooltip('Fill the chat column'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Show beside the chat'), findsOneWidget);
    await t.tap(find.byTooltip('Close (Esc)'));
    await t.pumpAndSettle();
    expect(find.byType(SubChatView), findsNothing);
    expect(store.subChats, isEmpty); // nothing was asked in it, so it isn't kept
  });

  testWidgets('phones: Ask about this answer opens the sub chat as a new chat page', (t) async {
    final store = await _pump(t, const Size(390, 800));
    final box = t.getRect(find.byType(RichContent).last);
    await t.longPressAt(Offset(box.right - 4, box.center.dy));
    await t.pumpAndSettle();
    await t.tap(find.text('Ask about this answer'));
    await t.pumpAndSettle();
    expect(find.byType(SubChatPage), findsOneWidget);
    expect(store.activeSubChat?.answerId, 'a2');
    await t.tap(find.byTooltip('Back to the chat'));
    await t.pumpAndSettle();
    expect(find.byType(SubChatPage), findsNothing);
    expect(store.activeSubChat, isNull);
  });

  testWidgets('answers list their sub chats, and tapping one opens it again', (t) async {
    final store = await _pump(t, const Size(1300, 820));
    final sub = store.startSubChat(store.messages[1]);
    sub.messages.addAll([
      ChatMessage(id: 'q', role: 'user', content: 'Why is the first step allowed?'),
      ChatMessage(id: 'r', role: 'assistant', content: 'Because of the rule.'),
    ]);
    store.closeSubChat();
    await t.pumpAndSettle();
    expect(store.subChats, hasLength(1));
    expect(find.byType(SubChatView), findsNothing);
    await t.tap(find.text('Why is the first step allowed?'));
    await t.pumpAndSettle();
    expect(store.activeSubChat, sub);
    expect(find.byType(SubChatView), findsOneWidget);
  });

  test('a sub chat carries the chat up to its answer, and is saved and read back', () {
    final store = _store();
    final sub = store.startSubChat(store.messages[1], quote: 'First answer');
    expect(sub.context.map((m) => m['content']), ['Solve it', 'First answer paragraph.']);
    expect(sub.title, 'Ask about this');
    sub.messages.addAll([
      ChatMessage(id: 'q', role: 'user', content: 'What does it mean?')..summary = 'First answer',
      ChatMessage(id: 'r', role: 'assistant', content: 'It means this.'),
    ]);
    final back = SubChat.fromJson(store, sub.toJson());
    expect(back.answerId, 'a1');
    expect(back.context, sub.context);
    expect(back.messages.map((m) => m.content), ['What does it mean?', 'It means this.']);
    expect(back.messages.first.summary, 'First answer');
    expect(back.title, 'What does it mean?');
  });
}
