import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/state/study.dart';

// Exercise the normal client and preferences with a second, empty device cache.
class _StudyServer {
  final records = <String, Json>{};
  final requests = <Json>[];
  final writes = <String>[];
  bool online = true;
  int? reject;
  Completer<void>? delayWrite;
  final writing = Completer<void>();

  Future<http.Response> handle(http.Request r) async {
    http.Response json(Object data, [int status = 200]) =>
        http.Response.bytes(utf8.encode(jsonEncode(data)), status);
    final path = r.url.path;
    if (path == '/api/notebooks/n/chat') {
      requests.add(jsonDecode(r.body));
      return http.Response('event: done\ndata: {"content":"It affects buyers."}\n\n', 200);
    }
    if (path.startsWith('/api/study/records')) {
      if (!online) return json({'detail': 'Offline'}, 503);
      if (r.method == 'GET') return json(records.values.toList());
      writes.add(r.method);
      if (r.method == 'DELETE') {
        records.remove(r.url.pathSegments.last);
        return json({'ok': true});
      }
      if (!writing.isCompleted) writing.complete();
      await delayWrite?.future;
      if (reject != null) return json({'detail': 'Removed'}, reject!);
      final body = jsonDecode(r.body) as Json;
      records[body['id']] = body;
      return json({'id': body['id']});
    }
    return json(switch (path) {
      '/api/notebooks/n' => {'id': 'n', 'title': 'History'},
      '/api/notebooks/n/threads' => [
        {'id': 't', 'title': 'Trade'},
      ],
      '/api/threads/t/messages' => [
        {'id': 'u', 'role': 'user', 'content': 'Explain the treaty.'},
        {'id': 'a', 'role': 'assistant', 'content': 'The tariff changed.'},
      ],
      '/api/settings/index-models' => {},
      _ => [],
    });
  }
}

Future<NotebookStore> _load() async {
  final store = NotebookStore('n');
  addTearDown(store.dispose);
  await store.load();
  expect(store.error, isNull);
  return store;
}

void _exchange(SubChat sub) {
  sub.messages.addAll([
    ChatMessage(id: 'q', role: 'user', content: 'Explain the change.')..summary = sub.quote,
    ChatMessage(id: 'r', role: 'assistant', content: 'It affects buyers.'),
  ]);
}

void main() {
  late _StudyServer server;
  setUpAll(() {
    http.runWithClient(() => Api.I.baseUrl = 'https://study.test', () => MockClient((r) => server.handle(r)));
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _StudyServer();
  });

  test('Unsent drafts stay attached to their own passages and never reach storage', () async {
    final store = await _load();
    final answer = store.messages.last;
    final first = store.startSubChat(answer, quote: 'The tariff')..draft = 'my first draft';
    store.closeSubChat();
    final second = store.startSubChat(answer, quote: 'changed')..draft = 'another draft';
    store.closeSubChat();
    expect(second, isNot(same(first)));
    expect(store.startSubChat(answer, quote: 'The tariff'), same(first));
    expect(first.draft, 'my first draft');
    await store.saveSubChats();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(Study.key('subchats_n')), '[]');
    expect(server.writes, isEmpty);
    expect((await _load()).subChats, isEmpty);
  });

  test('After sync the next question keeps the long quote and excludes unsent text', () async {
    final first = await _load();
    final passage = '${'a' * 1999}📘 The conclusion matters.';
    final sub = first.startSubChat(first.messages.last, quote: passage);
    _exchange(sub);
    sub.draft = 'unsent text';
    await first.saveSubChats(sub);
    expect(jsonEncode(server.records), isNot(contains('unsent text')));
    SharedPreferences.setMockInitialValues({});
    final second = await _load();
    final restored = second.subChats.single;
    expect(restored.messages.first.summary, passage);
    expect(restored.draft, isEmpty);
    final done = Completer<void>();
    restored.addListener(() {
      if (!restored.responding && restored.messages.last.content.isNotEmpty) done.complete();
    });
    restored.ask('Why?');
    await done.future;
    final request = server.requests.single;
    expect(request['history'][2]['content'], contains(passage));
    expect(request['incognito'], true);
    expect(request['aside'], true);
    expect(second.messages, hasLength(2));
    expect(restored.messages, hasLength(4));
  });

  test('A save in flight cannot recreate a deleted side chat', () async {
    final store = await _load();
    final sub = store.startSubChat(store.messages.last);
    _exchange(sub);
    server.delayWrite = Completer<void>();
    final saving = store.saveSubChats(sub);
    await server.writing.future;
    final deleting = store.deleteSubChat(sub);
    await Future<void>.delayed(Duration.zero);
    server.delayWrite!.complete();
    await Future.wait([saving, deleting]);
    expect(server.records, isEmpty);
    expect(server.writes, ['POST', 'DELETE']);
    expect((await _load()).subChats, isEmpty);
  });

  test('An offline exchange survives another device adding the same number of messages', () async {
    final store = await _load();
    final sub = store.startSubChat(store.messages.last);
    _exchange(sub);
    await store.saveSubChats(sub);
    server.online = false;
    sub.messages.addAll([
      ChatMessage(id: 'phone-q', role: 'user', content: 'What about tea?'),
      ChatMessage(id: 'phone-a', role: 'assistant', content: 'Tea was taxed.'),
    ]);
    await store.saveSubChats(sub);
    (server.records[sub.id]!['payload']['messages'] as List).addAll([
      {'id': 'desktop-q', 'role': 'user', 'content': 'And coffee?'},
      {'id': 'desktop-a', 'role': 'assistant', 'content': 'Coffee was exempt.'},
    ]);
    server.online = true;
    final merged = (await _load()).subChats.single;
    const ids = ['q', 'r', 'desktop-q', 'desktop-a', 'phone-q', 'phone-a'];
    expect(merged.messages.map((m) => m.id), ids);
    await Future<void>.delayed(Duration.zero);
    expect((server.records[sub.id]!['payload']['messages'] as List).map((m) => m['id']), ids);
    SharedPreferences.setMockInitialValues({});
    expect((await _load()).subChats.single.messages.map((m) => m.id), ids);
  });

  test('Offline deletes survive a restart and cannot reappear from the server', () async {
    final store = await _load();
    final sub = store.startSubChat(store.messages.last);
    _exchange(sub);
    await store.saveSubChats(sub);
    server.online = false;
    await store.deleteSubChat(sub);
    expect(server.records, hasLength(1));
    expect((await _load()).subChats, isEmpty);
    server.online = true;
    expect((await _load()).subChats, isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(server.records, isEmpty);
    expect((await _load()).subChats, isEmpty);
  });

  test('A remote tombstone closes the active pane and clears the cache', () async {
    final store = await _load();
    final sub = store.startSubChat(store.messages.last);
    _exchange(sub);
    server.reject = 409;
    await store.saveSubChats(sub);
    expect(store.activeSubChat, isNull);
    expect(store.subChats, isEmpty);
    expect((await _load()).subChats, isEmpty);
  });
}
