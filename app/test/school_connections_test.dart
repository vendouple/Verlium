import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/screens/companion_screen.dart';
import 'package:verlium/state/notices.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/planner_dialogs.dart';

void main() {
  final requests = <http.Request>[];
  late PlannerStore planner;
  Completer<void>? hold;

  setUpAll(() {
    http.runWithClient(
      () => Api.I.baseUrl = 'https://study.test',
      () => MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST') {
          await hold?.future;
          return http.Response('{"events":2,"sync":{"added":2}}', 200);
        }
        return http.Response('[]', 200);
      }),
    );
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    planner = PlannerStore();
    hold = null;
    Api.I.baseUrl = 'https://study.test';
    requests.clear();
    Notices.I.items.clear();
  });
  tearDown(() => planner.dispose());

  Future<void> open(WidgetTester t, {bool direct = false}) async {
    t.view.physicalSize = const Size(1000, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: direct
            ? Scaffold(
                body: Builder(
                  builder: (c) => TextButton(
                    onPressed: () => showFeedsDialog(c, planner),
                    child: const Text('Calendar links'),
                  ),
                ),
              )
            : CompanionScreen(planner),
      ),
    );
    await t.pumpAndSettle();
  }

  test('School credentials require HTTPS or a local development server even if the server changes', () async {
    for (final base in ['https://study.test', 'http://127.0.0.1:8000', 'http://localhost', 'http://[::1]']) {
      Api.I.baseUrl = base;
      expect(Api.I.canSendSchoolCredentials, isTrue);
    }
    for (final base in ['http://study.test', 'http://localhost.example', 'https:///path', '']) {
      Api.I.baseUrl = base;
      for (final path in ['/study/lexue', '/study/school', '/planner/feeds']) {
        await expectLater(Api.I.post(path, {'token': 'example'}), throwsA(isA<ApiException>()));
      }
    }
    expect(requests, isEmpty);
  });

  testWidgets('All school entry points block an insecure remote connection before asking for credentials', (
    t,
  ) async {
    Api.I.baseUrl = 'http://study.test';
    await open(t);
    for (final label in [
      'Lexue / Moodle calendar URL',
      'Lexue assignments & course files',
      'Yanhe Ketang classes',
      'DingTalk calendar',
    ]) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
      expect(Notices.I.items.last.message, contains('HTTPS'));
      expect(find.byType(TextField), findsNothing);
    }
    await t.pump(const Duration(seconds: 8));
    await open(t, direct: true);
    await t.tap(find.text('Calendar links'));
    await t.pumpAndSettle();
    expect(find.text('Use HTTPS to add a calendar link.'), findsOneWidget);
    expect(find.text('Add link'), findsNothing);
    expect(requests.where((r) => r.method != 'GET'), isEmpty);
  });

  testWidgets('A calendar link is posted only once and the form forgets it after refresh', (t) async {
    await open(t);
    await t.tap(find.text('Lexue / Moodle calendar URL'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).first, 'Seminars');
    const url = 'webcal://school.test/courses?token=synthetic';
    await t.enterText(find.byType(TextFormField).last, url);
    await t.tap(find.text('Add link'));
    await t.pumpAndSettle();
    expect(find.text(url), findsNothing);
    await t.tap(find.text('Add link'));
    await t.pumpAndSettle();
    final post = requests.singleWhere((r) => r.method == 'POST');
    expect(post.url.path, '/api/planner/feeds');
    expect(jsonDecode(post.body)['url'], url);
    expect(jsonDecode(post.body)['name'], 'Seminars');
    await t.pump(const Duration(seconds: 8));
  });

  testWidgets('Closing Calendar links while a sync is pending does not update a disposed form', (t) async {
    await open(t, direct: true);
    await t.tap(find.text('Calendar links'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).last, 'https://school.test/calendar.ics');
    hold = Completer<void>();
    await t.tap(find.text('Add link'));
    await t.pump();
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    hold!.complete();
    await t.pumpAndSettle();
    expect(find.text('Add link'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
