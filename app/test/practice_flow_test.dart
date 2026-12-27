import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/screens/practice_screen.dart';
import 'package:verlium/state/study.dart';
import 'package:verlium/theme.dart';

const _paper = [
  {'label': '4(a)', 'question': 'What is the first reason?', 'topic': 'Trade'},
  {'label': '4(b)', 'question': 'What is the second reason?', 'topic': 'Trade'},
];

class _PracticeServer {
  int grades = 0, sessions = 0;
  final attempts = <Json>[];
  Json? report;

  Future<http.Response> handle(http.Request r) async {
    http.Response json(Object data, [int status = 200]) => http.Response(jsonEncode(data), status);
    final body = jsonDecode(r.body) as Json;
    if (body['mode'] == 'grade') {
      grades++;
      if (grades == 2) return json({'detail': 'Grading interrupted'}, 502);
      return json({'percent': grades == 1 ? 55 : 95, 'feedback': 'Check the dates.'});
    }
    if (body['mode'] == 'solve') return json({'answer': 'More trade.', 'concept': 'Exports'});
    if (body['kind'] == 'attempt') attempts.add(body);
    if (body['kind'] == 'session') {
      sessions++;
      if (sessions == 1) return json({'detail': 'Failed to save report'}, 503);
      report = body;
    }
    return json({'id': body['id']});
  }
}

Future<void> _start(WidgetTester tester, {required int minutes}) async {
  tester.view.physicalSize = const Size(1280, 980);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(theme: buildTheme(Brightness.light), home: PracticeScreen(_paper, 'course', minutes)),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label);
  await t.ensureVisible(target);
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  late _PracticeServer server;
  setUpAll(() {
    http.runWithClient(
      () => Api.I.baseUrl = 'https://practice.test',
      () => MockClient((r) => server.handle(r)),
    );
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _PracticeServer();
  });

  testWidgets('An exam locks coaching and retries unfinished grades and the report exactly once', (t) async {
    await _start(t, minutes: 30);
    expect(find.text('Ask about this'), findsNothing);
    expect(find.text('Teach the concept'), findsNothing);
    await t.enterText(find.byType(TextField), 'First answer');
    await _tap(t, 'Next');
    await t.enterText(find.byType(TextField), 'Second answer');
    expect(server.grades, 0);
    await _tap(t, 'Submit all');
    await _tap(t, 'Submit');
    expect(find.text('Grading interrupted'), findsOneWidget);
    expect(find.text('Teach the concept'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    await _tap(t, '4(a) · 55%');
    expect(find.text('Retry'), findsOneWidget);
    await _tap(t, 'Retry');
    expect(find.text('Failed to save report'), findsOneWidget);
    await _tap(t, '4(b) · 95%');
    await _tap(t, 'Teach the concept');
    await _tap(t, 'Retry');
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Graded 2 / 2  ·  75% overall'), findsOneWidget);
    expect(server.grades, 3);
    expect(server.sessions, 2);
    final session = server.report!;
    expect(session['payload']['questions'], _paper);
    expect(session['payload']['answers'], ['First answer', 'Second answer']);
    expect(server.attempts, hasLength(2));
    expect(server.attempts.map((r) => r['parent_id']), everyElement(session['id']));
    expect(server.attempts.map((r) => r['payload']['percent']), [55, 95]);
  });

  testWidgets('Advancing closes the previous question discussion and returning restores its draft', (
    t,
  ) async {
    await _start(t, minutes: 0);
    await _tap(t, 'Ask about this');
    await t.enterText(find.byType(TextField).last, 'Explain the first reason.');
    await _tap(t, 'Next');
    expect(find.byTooltip('Back to lesson'), findsNothing);
    await _tap(t, 'Ask about this');
    expect(find.text('Explain the first reason.'), findsNothing);
    await _tap(t, '4(a)');
    await _tap(t, 'Ask about this');
    expect(find.text('Explain the first reason.'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
