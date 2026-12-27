import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/screens/study_screen.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/state/study.dart';
import 'package:verlium/theme.dart';

class _Tutor {
  final requests = <Json>[];
  final saved = <Json>[];
  List<Json> chat = [];

  Future<http.Response> handle(http.Request r) async {
    if (r.url.path == '/api/study/tutor') {
      requests.add(jsonDecode(r.body));
      final first = requests.length == 1;
      final events = [
        'event: start\ndata: {"model":"test"}',
        'event: delta\ndata: ${jsonEncode({'text': first ? 'The cost of' : ' importing rose.'})}',
        'event: done\ndata: ${jsonEncode({'truncated': first, 'model': 'test', 'sources': []})}',
      ];
      return http.Response('${events.join('\n\n')}\n\n', 200);
    }
    if (r.url.path == '/api/study/lessons/lesson') {
      return http.Response(
        jsonEncode({
          'id': 'lesson',
          'payload': {'chat': chat},
        }),
        200,
      );
    }
    if (r.method == 'POST') {
      saved.add(jsonDecode(r.body));
      return http.Response('{}', 200);
    }
    return http.Response('[]', 200);
  }
}

Future<void> _open(WidgetTester t, {bool resume = false}) async {
  t.view.physicalSize = const Size(1280, 920);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: StudyScreen(PlannerStore(), 0, resume: resume ? {'id': 'lesson'} : null),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _ask(WidgetTester t, String query) async {
  await t.enterText(find.byType(TextField), query);
  await t.tap(find.byTooltip('Send'));
  await t.pumpAndSettle();
}

void main() {
  late _Tutor tutor;
  setUpAll(() {
    http.runWithClient(() => Api.I.baseUrl = 'https://study.test', () => MockClient((r) => tutor.handle(r)));
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tutor = _Tutor();
  });

  testWidgets('Continue extends the saved answer while keeping the next question private', (t) async {
    await _open(t);
    await _ask(t, 'How did the tariff work?');
    expect(find.text('Continue answer'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Unsent next question');
    await t.tap(find.text('Continue answer'));
    await t.pumpAndSettle();
    expect(find.text('Unsent next question'), findsOneWidget);
    expect(find.text('Continue answer'), findsNothing);
    expect(tutor.requests.last['mode'], 'continue');
    expect(tutor.requests.last['history'].last['content'], 'The cost of');
    expect(tutor.saved.last['id'], tutor.saved.first['id']);
    final chat = tutor.saved.last['payload']['chat'] as List;
    expect(chat.single['q'], 'How did the tariff work?');
    expect(chat.single['content'], 'The cost of importing rose.');
    expect(chat.single['truncated'], isFalse);
    expect(jsonEncode([tutor.saved, tutor.requests]), isNot(contains('Unsent next question')));
  });

  testWidgets('A resumed long lesson keeps its opening example and latest context in the request', (t) async {
    tutor.chat = [
      {'q': 'Use the port at Liverpool', 'content': 'A cargo ship.'},
      for (var i = 1; i <= 52; i++) {'q': 'Step $i', 'content': 'Detail $i'},
    ];
    await _open(t, resume: true);
    await _ask(t, 'Why did that change?');
    final history = tutor.requests.single['history'] as List;
    expect(history, hasLength(96));
    expect(history[0]['content'], 'Use the port at Liverpool');
    expect(history[1]['content'], 'A cargo ship.');
    expect(history[94]['content'], 'Step 52');
    expect(history[95]['content'], 'Detail 52');
    expect(tutor.saved.single['id'], 'lesson');
    expect(tutor.saved.single['payload']['chat'], hasLength(54));
  });

  testWidgets('Switching away from Ask closes the pane without losing its unsent draft', (t) async {
    tutor.chat = [
      {'q': 'What changed?', 'content': 'Prices rose.'},
    ];
    await _open(t, resume: true);
    await t.tap(find.text('Ask about this'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'Why were buyers affected?');
    await t.tap(find.text('Review'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Back to lesson'), findsNothing);
    await t.tap(find.text('Ask'));
    await t.pumpAndSettle();
    await t.tap(find.text('Ask about this'));
    await t.pumpAndSettle();
    expect(find.text('Why were buyers affected?'), findsOneWidget);
    expect(tutor.requests, isEmpty);
  });

  testWidgets('Continue in a passage keeps the side draft and a single saved exchange', (t) async {
    tutor.chat = [
      {'q': 'What changed?', 'content': 'Prices rose.'},
    ];
    await _open(t, resume: true);
    await t.tap(find.text('Ask about this'));
    await t.pumpAndSettle();
    final input = find.byType(TextField).last;
    await t.enterText(input, 'What do you mean?');
    await t.tap(find.byTooltip('Send').last);
    await t.pumpAndSettle();
    expect(find.text('Continue answer'), findsOneWidget);
    await t.enterText(input, 'Private next question');
    await t.tap(find.text('Continue answer'));
    await t.pumpAndSettle();
    expect(find.text('Private next question'), findsOneWidget);
    expect(find.text('Continue answer'), findsNothing);
    expect(tutor.requests.last['mode'], 'continue');
    final followup = tutor.saved.last;
    expect(followup['kind'], 'followup');
    expect(followup['parent_id'], 'lesson:0');
    expect(followup['id'], tutor.saved.first['id']);
    final turns = followup['payload']['turns'] as List;
    expect(turns, hasLength(2));
    expect(turns.last['content'], 'The cost of importing rose.');
    expect(jsonEncode([tutor.saved, tutor.requests]), isNot(contains('Private next question')));
  });

  test('A terminal event or stop finishes before asynchronous stream cleanup', () async {
    for (final stop in [false, true]) {
      final cleanup = Completer<void>();
      final events = StreamController<ChatEvent>(onCancel: () => cleanup.future);
      final reply = TutorReply();
      final answer = reply.read(events.stream, (_) {});
      events.add(ChatEvent('delta', {'text': 'First half'}));
      await Future<void>.delayed(Duration.zero);
      if (stop) {
        reply.stop();
      } else {
        events.add(ChatEvent('done', {'truncated': false}));
      }
      try {
        final result = await answer.timeout(const Duration(seconds: 2));
        expect(result, {'content': 'First half', 'truncated': stop});
        expect(reply.error, isNull);
        expect(events.hasListener, isFalse);
      } finally {
        cleanup.complete();
        await events.close();
      }
    }
  });

  test('Long Unicode replies fit the API without modifying the saved answer', () {
    final original = 'Introduction ${'📖' * 100010} conclusion';
    final row = <String, dynamic>{'role': 'assistant', 'content': original};
    final history = TutorReply.history([row]);
    final clipped = history.single['content'] as String;
    expect(clipped.runes, hasLength(100000));
    expect(clipped, startsWith('Introduction '));
    expect(clipped, endsWith(' conclusion'));
    expect(utf8.decode(utf8.encode(clipped)), clipped);
    expect(row['content'], original);
  });
}
