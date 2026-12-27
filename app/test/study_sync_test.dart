import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/state/activity_store.dart';
import 'package:verlium/state/study.dart';

class _Reviews {
  final saved = <String, Map<String, Json>>{};
  final writes = <(String, String)>[];
  final errors = <String, int>{};
  bool offline = false, loseReply = false;
  Completer<void>? pausePost, pauseGet;
  final writing = Completer<void>(), reading = Completer<void>();

  Future<http.Response> handle(http.Request r) async {
    final host = r.url.host;
    final rows = saved.putIfAbsent(host, () => {});
    http.Response json(Object data, [int status = 200]) => http.Response(jsonEncode(data), status);
    if (offline) return json({'detail': 'Offline'}, 503);
    if (r.url.path == '/api/activity') return json({'seq': 0, 'jobs': [], 'events': [], 'db_ok': true});
    if (r.method == 'GET') {
      final snapshot = rows.values.toList();
      if (!reading.isCompleted) reading.complete();
      await pauseGet?.future;
      return json(snapshot);
    }
    final row = jsonDecode(r.body) as Json;
    final id = row['id'] as String;
    writes.add((host, id));
    if (!writing.isCompleted) writing.complete();
    await pausePost?.future;
    final status = errors[row['notebook_id']];
    if (status != null) return json({'detail': 'Unavailable'}, status);
    rows[id] = row;
    if (loseReply) throw http.ClientException('Reply lost');
    return json({'id': id});
  }
}

Future<void> _log(String course) => Study.log(course, 'Topic', 'Question $course', 'Answer', true);

void main() {
  late _Reviews server;
  late SharedPreferences prefs;
  Iterable<String> pending() => prefs.getKeys().where((k) => k.startsWith(Study.key('out:')));
  setUpAll(() {
    http.runWithClient(() => Api.I.baseUrl = 'https://one.test', () => MockClient((r) => server.handle(r)));
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    Api.I.baseUrl = 'https://one.test';
    server = _Reviews();
  });

  test('An offline review replays with the same id after a lost acknowledgement', () async {
    server.offline = true;
    await _log('A');
    final queued = (await Study.attempts()).single;
    expect(pending(), hasLength(1));
    server.offline = false;
    server.loseReply = true;
    await Study.flush();
    expect(pending(), hasLength(1));
    server.loseReply = false;
    expect((await Study.attempts()).single['id'], queued['id']);
    expect(server.writes, [('one.test', queued['id']), ('one.test', queued['id'])]);
    expect(pending(), isEmpty);
  });

  test('A review logged while another POST is waiting also reaches the server', () async {
    server.pausePost = Completer<void>();
    final first = _log('A');
    await server.writing.future;
    final second = _log('B');
    await Future<void>.delayed(Duration.zero);
    expect(pending(), hasLength(2));
    server.pausePost!.complete();
    await Future.wait([first, second]);
    expect(server.writes, hasLength(2));
    expect(pending(), isEmpty);
  });

  test('A tombstone wins even if the next refresh is offline', () async {
    server.errors['A'] = 409;
    await _log('A');
    server.offline = true;
    expect(await Study.attempts(), isEmpty);
    expect(pending(), isEmpty);
  });

  test('A trashed course can recover later without blocking another course', () async {
    server.errors['A'] = 404;
    await _log('A');
    await _log('B');
    expect(pending(), hasLength(1));
    expect(server.saved['one.test']!.values.single['notebook_id'], 'B');
    server.errors.clear();
    expect(await Study.attempts(), hasLength(2));
    expect(pending(), isEmpty);
  });

  test('Switching servers during replay keeps separate queues and caches', () async {
    server.pausePost = Completer<void>();
    final first = _log('A');
    await server.writing.future;
    final reading = Study.attempts();
    await Future<void>.delayed(Duration.zero);
    Api.I.baseUrl = 'https://two.test';
    final second = _log('B');
    await Future<void>.delayed(Duration.zero);
    server.pausePost!.complete();
    await Future.wait([first, second]);
    expect(await reading, isEmpty);
    expect(server.saved['one.test']!.values.single['notebook_id'], 'A');
    expect(server.saved['two.test']!.values.single['notebook_id'], 'B');
    expect(pending(), isEmpty);
    server.offline = true;
    expect((await Study.attempts()).single['notebook_id'], 'B');
    Api.I.baseUrl = 'https://one.test';
    expect((await Study.attempts()).single['notebook_id'], 'A');
  });

  test('A slow refresh cannot erase a review saved after it began', () async {
    server.pauseGet = Completer<void>();
    final reading = Study.attempts();
    await server.reading.future;
    await _log('A');
    server.pauseGet!.complete();
    expect((await reading).single['notebook_id'], 'A');
    server.offline = true;
    expect((await Study.attempts()).single['notebook_id'], 'A');
  });

  test('Restoring a connection replays reviews without opening the Review page', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await Api.I.save('https://one.test', 'test');
    final activity = ActivityStore.I;
    addTearDown(activity.stop);
    Future<void> tick() async {
      final done = Completer<void>();
      void updated() => done.complete();
      activity.addListener(updated);
      activity.poke();
      await done.future;
      activity.removeListener(updated);
    }

    await tick();
    server.offline = true;
    await tick();
    await _log('A');
    expect(pending(), hasLength(1));
    server.offline = false;
    await tick();
    await Future<void>.delayed(Duration.zero);
    expect(pending(), isEmpty);
    expect(server.saved['one.test']!.values.single['notebook_id'], 'A');
  });
}
