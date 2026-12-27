import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/state/study.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/screens/practice_screen.dart';
import 'package:verlium/screens/study_screen.dart';
import 'package:verlium/widgets/study_desk.dart';
import 'package:verlium/theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('spaced practice keeps each course separate and resets after a miss', () {
    Json entry(String course, int day, bool right) => {
      'notebook_id': course,
      'payload': {'question': 'Why?', 'at': '2026-11-0${day}T03:00:00Z', 'correct': right},
    };
    final result = Review.schedule([
      entry('A', 4, true),
      entry('A', 3, true),
      entry('B', 2, false),
      entry('A', 2, false),
      entry('A', 1, true),
    ]);
    expect(result, hasLength(2));
    expect(result.first.streak, 0);
    expect(result.last.streak, 2);
    expect(result.last.missed, isTrue);
    expect(result.last.due.toUtc(), DateTime.utc(2026, 11, 7, 3));
  });
  test('incognito side chat never reaches the local cache and is removed on leaving', () async {
    final store = NotebookStore('private')..newChat(incognito: true);
    final answer = ChatMessage(id: 'p', role: 'assistant', content: 'private material');
    store.messages.add(answer);
    final sub = store.startSubChat(answer);
    sub.messages.add(ChatMessage(id: 'a', role: 'assistant', content: 'private reply'));
    await store.saveSubChats();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(Study.key('subchats_private')), '[]');
    store.newChat();
    expect(store.subChats, isEmpty);
    store.dispose();
  });

  test('stream joins deltas and preserves interrupted answers', () async {
    final reply = TutorReply();
    final out = await reply.read(
      Stream.fromIterable([
        ChatEvent('start', {}),
        ChatEvent('delta', {'text': 'The next'}),
        ChatEvent('delta', {'text': ' step.'}),
        ChatEvent('done', {'model': 'demo', 'truncated': false}),
      ]),
      (_) {},
    );
    expect(out, {'content': 'The next step.', 'model': 'demo', 'truncated': false});
    final partial = TutorReply();
    final p = await partial.read(
      Stream.fromIterable([
        ChatEvent('delta', {'text': 'Start'}),
        ChatEvent('error', {'message': 'Disconnected'}),
      ]),
      (_) {},
    );
    expect(p['content'], 'Start');
    expect(p['truncated'], true);
    expect(partial.error, 'Disconnected');
  });
  testWidgets('Opening a side pane and closing restores the original line even after reflow', (t) async {
    t.view.physicalSize = const Size(1120, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final sc = ScrollController();
    final text = List.filled(
      22,
      'Compare the effect of the changing trade policy on local producers and foreign buyers.',
    ).join(' ');
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: StudyDesk(
            child: ListView(
              controller: sc,
              children: [const SizedBox(height: 720), StudyPassage('q2', text), const SizedBox(height: 2000)],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final ask = find.text('Ask about this');
    await Scrollable.ensureVisible(t.element(ask), alignment: .5);
    await t.pumpAndSettle();
    final before = sc.offset, y = t.getCenter(ask).dy;
    await t.tap(ask);
    await t.pumpAndSettle();
    expect(sc.offset, greaterThan(before));
    expect(t.getCenter(find.descendant(of: find.byType(StudyPassage), matching: ask)).dy, closeTo(y, 2));
    await t.tap(find.byTooltip('Back to lesson'));
    await t.pumpAndSettle();
    expect(sc.offset, closeTo(before, 1));
    expect(t.takeException(), isNull);
  });
  for (final width in [390.0, 1360.0]) {
    testWidgets('Follow-ups keep scroll and draft at $width', (t) async {
      t.view.physicalSize = Size(width, 810);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final scroll = ScrollController();
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            body: StudyDesk(
              child: ListView(
                controller: scroll,
                children: const [
                  SizedBox(height: 1100),
                  StudyPassage('hist', '## History\n\nWhy did the treaty matter?'),
                  SizedBox(height: 1200),
                ],
              ),
            ),
          ),
        ),
      );
      scroll.jumpTo(870);
      await t.pumpAndSettle();
      final before = scroll.offset;
      final ask = find.text('Ask about this');
      await t.tap(ask);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'What changed for farmers?');
      if (width > 840) {
        expect(find.byType(StudyPassage), findsOneWidget);
        await t.tap(find.byTooltip('Switch sides'));
        await t.pumpAndSettle();
      }
      await t.tap(find.byTooltip('Back to lesson'));
      await t.pumpAndSettle();
      expect(scroll.offset, before);
      await t.tap(ask);
      await t.pumpAndSettle();
      expect(find.text('What changed for farmers?'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
    for (final tab in [0, 1, 2, 3]) {
      testWidgets('Study tab $tab at $width', (t) async {
        t.view.physicalSize = Size(width, 810);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final planner = PlannerStore()
          ..courses = [
            Notebook.fromJson({'id': 'n', 'title': 'Chemistry'}),
          ];
        await t.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: StudyScreen(planner, tab)));
        await t.pumpAndSettle();
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
    testWidgets('Exam hides all coaching tools at $width', (t) async {
      t.view.physicalSize = Size(width, 810);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const PracticeScreen(
            [
              {'label': '2(b)', 'question': 'Explain free indirect discourse.'},
            ],
            null,
            15,
          ),
        ),
      );
      await t.pump();
      expect(find.text('2(b)'), findsOneWidget);
      expect(find.text('Ask about this'), findsNothing);
      expect(find.text('Teach the concept'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
}
