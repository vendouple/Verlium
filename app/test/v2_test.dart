import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/add_sources_dialog.dart';
import 'package:verlium/widgets/chat_action_cards.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/whats_new.dart';

const _md = '''# Changelog

## 2.0.0

**Chat tools**
- The chat can make a quiz.

## 1.4.0

- Answers like ChatGPT's.

## 1.3.1

- Versions.
''';

Widget _app(Widget child, {Size size = const Size(1200, 900)}) => MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: Scaffold(body: child)),
    );

void main() {
  test('changelog splits into versions, newest first', () {
    final e = parseChangelog(_md);
    expect([for (final x in e) x.version], ['2.0.0', '1.4.0', '1.3.1']);
    expect(e.first.body, contains('make a quiz'));
    expect(e.first.body, isNot(contains('## 1.4.0')));
    expect([for (final x in changesBetween(e, '1.3.1', '2.0.0')) x.version], ['2.0.0', '1.4.0']);
    expect([for (final x in changesBetween(e, '1.4.0', null)) x.version], ['2.0.0']);
  });

  for (final width in [400.0, 1200.0]) {
    testWidgets('changelog opens as a ${width < 700 ? 'drawer' : 'popup'} with past versions folded', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showAdaptivePanel(context,
                    builder: (c, scroll, panel) =>
                        ChangelogView(scroll: scroll, panel: panel, entries: Future.value(parseChangelog(_md)))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(width < 700 ? BottomSheet : Dialog), findsOneWidget);
      expect(find.text('2.0.0'), findsOneWidget);
      expect(find.text('New'), findsOneWidget);
      expect(find.textContaining('make a quiz'), findsOneWidget);
      expect(find.text('Past versions'), findsOneWidget);
      expect(find.textContaining('Answers like'), findsNothing); // folded
      await tester.tap(find.text('1.4.0'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Answers like'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('chat actions parse from the server', () {
    final m = ChatMessage.fromJson({
      'id': 'm1',
      'role': 'assistant',
      'content': 'Here you go.',
      'actions': [
        {'id': 'a1', 'kind': 'studio', 'type': 'quiz', 'title': 'Quiz on limits', 'focus': 'limits', 'status': 'proposed'},
        {
          'id': 'a2',
          'kind': 'tasks',
          'status': 'accepted',
          'items': [
            {'title': 'Hand in lab', 'due_at': '2026-12-04T15:59:00Z', 'remind_at': '2026-12-03T12:00:00Z'}
          ],
          'item_ids': ['p1'],
        },
      ],
    });
    expect(m.actions, hasLength(2));
    expect(m.actions.first.open, isTrue);
    expect(m.actions.last.itemIds, ['p1']);
    expect(ChatMessage.fromJson({'id': 'x', 'role': 'assistant', 'content': ''}).actions, isEmpty);
  });

  testWidgets('studio and to-do suggestions render as cards', (tester) async {
    final m = ChatMessage.fromJson({
      'id': 'm1',
      'role': 'assistant',
      'content': 'ok',
      'actions': [
        {
          'id': 'a1',
          'kind': 'studio',
          'type': 'quiz',
          'title': 'Quiz on limits',
          'focus': 'limits',
          'reason': 'Your test is on Friday',
          'status': 'proposed'
        },
        {
          'id': 'a2',
          'kind': 'tasks',
          'reason': 'You mentioned a deadline',
          'status': 'proposed',
          'items': [
            {'title': 'Hand in lab report', 'due_at': '2026-12-04', 'remind_at': '2026-12-03T12:00:00Z', 'kind': 'assignment'},
            {'title': 'Review chapter 3'},
          ],
        },
        {'id': 'a3', 'kind': 'studio', 'type': 'report', 'title': 'Gone', 'status': 'dismissed'},
      ],
    });
    await tester.pumpWidget(_app(SingleChildScrollView(child: ChatActionCards(store: NotebookStore('nb1'), message: m))));
    await tester.pumpAndSettle();
    expect(find.text('Quiz on limits'), findsOneWidget);
    expect(find.text('Create Quiz'), findsOneWidget);
    expect(find.text('Hand in lab report'), findsOneWidget);
    expect(find.text('Add all 2'), findsOneWidget);
    expect(find.textContaining('Remind'), findsOneWidget);
    expect(find.text('Gone'), findsNothing);
    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    expect(find.text('Add 1'), findsOneWidget);
  });

  test('planner reminders round-trip', () {
    final i = PlannerItem.fromJson({'id': 'p', 'title': 't', 'remind_at': '2026-12-03T12:00:00Z'});
    expect(i.remindAt, DateTime.utc(2026, 12, 3, 12).toLocal());
    expect(i.toJson()['remind_at'], '2026-12-03T12:00:00Z');
    expect(PlannerItem(title: 'x').toJson()['remind_at'], isNull);
  });

  testWidgets('ask about an area: a box on a very tall answer still gives a picture', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: SingleChildScrollView(
        child: RepaintBoundary(
          key: key,
          child: Container(
            width: 400,
            height: 30000, // a long lesson: 90,000 px tall at 3x, far over any GPU texture limit
            color: Colors.white,
            alignment: Alignment.bottomCenter,
            child: Container(width: 200, height: 200, color: Colors.red),
          ),
        ),
      ),
    ));
    final png = await tester.runAsync(() => captureRegion(key, const Rect.fromLTWH(100, 29700, 200, 300), 3));
    expect(png, isNotNull);
    final img = await tester.runAsync(() async => (await (await ui.instantiateImageCodec(png!)).getNextFrame()).image);
    expect(img!.width, 600); // 200 px at 3x: only the box is rendered
    expect(img.height, 900);
    expect(await tester.runAsync(() => captureRegion(key, const Rect.fromLTWH(0, 0, 4000, 30000), 3)), isNotNull);
  });

  for (final width in [400.0, 1200.0]) {
    testWidgets('add sources at $width px: ${width < 700 ? 'full screen' : 'a dialog'}, finder is a chat', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(onPressed: () => showAddSources(context, NotebookStore('nb1')), child: const Text('open')),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), width < 700 ? findsNothing : findsOneWidget);
      expect(find.text('Find on the web'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
