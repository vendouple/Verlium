import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../api/api.dart';

typedef Json = Map<String, dynamic>;

/// Each action gets a stable id before transmission. Replaying after a timeout
/// updates the same row, even when another device has since submitted a review.
class Study {
  static String get prefix => 'study3:${Api.I.baseUrl}:';
  static String key(String name) => '$prefix$name';
  static Future<List<Json>> fetch(String kind, [String? course]) async =>
      List<Json>.from(await Api.I.get('/study/records', {'kind': kind, 'notebook_id': ?course}));

  static Future<void> put(String kind, Json data, {String? course, String? parent, String? id}) async {
    await Api.I.post('/study/records', {
      'id': id ?? const Uuid().v4(),
      'kind': kind,
      'notebook_id': course,
      'parent_id': parent,
      'payload': data,
    });
  }

  static Future<void> log(
    String? course,
    String topic,
    String question,
    String answer,
    bool correct, {
    String? given,
    String? session,
    int? percent,
    String? feedback,
  }) async {
    final scope = prefix;
    final prefs = await SharedPreferences.getInstance();
    final id = const Uuid().v4();
    final row = {
      'id': id,
      'kind': 'attempt',
      'notebook_id': course,
      'parent_id': session,
      'payload': {
        'topic': topic,
        'question': question,
        'answer': answer,
        'correct': correct,
        'given': given,
        'percent': percent ?? (correct ? 100 : 0),
        'feedback': feedback,
        'at': DateTime.now().toUtc().toIso8601String(),
      },
    };
    await prefs.setString('${scope}out:$id', jsonEncode(row));
    final cache = '${scope}attempts';
    final existing = _cached(prefs, cache)..insert(0, row);
    await prefs.setString(cache, jsonEncode(existing));
    if (scope == prefix) await flush();
  }

  static List<Json> _cached(SharedPreferences prefs, String key) =>
      List<Json>.from(jsonDecode(prefs.getString(key) ?? '[]'));

  static final _active = <String, Future<void>>{};
  static Future<void> flush() {
    final scope = prefix;
    return _active[scope] ??= _send(scope);
  }

  static Future<void> _send(String scope) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final tried = <String>{};
      // A new review can be queued while a previous POST is awaiting its response.
      // Recheck the queue, but don't spin on a trashed notebook or an older server.
      while (scope == prefix) {
        final batch = prefs
            .getKeys()
            .where((k) => k.startsWith('${scope}out:') && !tried.contains(k))
            .toList();
        if (batch.isEmpty) return;
        for (final k in batch) {
          if (scope != prefix) return;
          tried.add(k);
          final raw = prefs.getString(k);
          if (raw == null) continue;
          try {
            await Api.I.post('/study/records', jsonDecode(raw)).timeout(const Duration(seconds: 10));
          } on ApiException catch (e) {
            if (e.status == 404 || e.status == 422) continue;
            if (e.status != 409) return;
            // A deleted id cannot be replayed. Drop its offline copy as well.
            final cache = '${scope}attempts';
            final id = k.substring('${scope}out:'.length);
            final kept = _cached(prefs, cache)..removeWhere((row) => row['id'] == id);
            await prefs.setString(cache, jsonEncode(kept));
          } catch (_) {
            return;
          }
          await prefs.remove(k);
        }
      }
    } finally {
      _active.remove(scope);
    }
  }

  static Future<List<Json>> attempts() async {
    final scope = prefix;
    final prefs = await SharedPreferences.getInstance();
    if (scope != prefix) return [];
    await flush();
    if (scope != prefix) return [];
    final cache = '${scope}attempts';
    final before = prefs.getString(cache);
    try {
      final remote = await fetch('attempt').timeout(const Duration(seconds: 8));
      if (scope != prefix) return [];
      if (before != prefs.getString(cache)) {
        // A concurrent log() may already have been acknowledged and left the queue.
        final known = {
          for (final row in jsonDecode(before ?? '[]')) row['id'],
          for (final row in remote) row['id'],
        };
        remote.addAll(_cached(prefs, cache).where((row) => !known.contains(row['id'])));
      }
      await prefs.setString(cache, jsonEncode(remote));
    } catch (_) {}
    if (scope != prefix) return [];
    final byId = {for (final row in _cached(prefs, cache)) row['id']: row};
    for (final k in prefs.getKeys().where((k) => k.startsWith('${scope}out:'))) {
      final row = jsonDecode(prefs.getString(k)!) as Json;
      byId[row['id']] = row;
    }
    return byId.values.toList()
      ..sort((a, b) => b['payload']['at'].toString().compareTo(a['payload']['at'].toString()));
  }
}

/// Coalesce token updates so a long, formatted answer is not laid out for every token.
class TutorReply {
  final _abort = Completer<void>();
  final _content = StringBuffer();
  StreamIterator<ChatEvent>? _events;
  String? error;
  bool get stopped => _abort.isCompleted;
  void stop() {
    if (!stopped) _abort.complete();
    _cancelEvents();
  }

  void _cancelEvents() {
    final events = _events;
    _events = null;
    // The terminal event is authoritative. A slow socket close must not
    // delay displaying the answer, restoring the composer or saving the lesson.
    events?.cancel().ignore();
  }

  /// Stay within the tutor API's 96 turns, retaining the opening example.
  /// Very long answers keep both their introduction and the point to resume.
  static List<Json> history(Iterable<Json> messages) {
    final turns = messages.toList();
    if (turns.length > 96) turns.removeRange(2, turns.length - 94);
    return [
      for (final turn in turns) {'role': turn['role'], 'content': excerpt(turn['content'], 100000)},
    ];
  }

  // FastAPI limits Unicode code points. Avoid splitting UTF-16 surrogate pairs.
  static String excerpt(String content, int maxChars) {
    if (content.length <= maxChars) return content;
    final points = content.runes;
    final length = points.length;
    if (length <= maxChars) return content;
    const separator = '\n…\n';
    final prefix = maxChars ~/ 3;
    final head = String.fromCharCodes(points.take(prefix));
    final tail = String.fromCharCodes(points.skip(length - (maxChars - prefix - separator.length)));
    return '$head$separator$tail';
  }

  Future<Json> read(Stream<ChatEvent> events, void Function(String) update) async {
    final clock = Stopwatch()..start();
    final iterator = _events = StreamIterator(events);
    try {
      while (!stopped && await iterator.moveNext()) {
        final event = iterator.current;
        if (event.type == 'error') throw ApiException(502, event.data['message'] ?? 'Unable to answer.');
        if (event.type == 'delta') {
          _content.write(event.data['text']);
          if (clock.elapsedMilliseconds >= 90) {
            update(_content.toString());
            clock.reset();
          }
        }
        if (event.type == 'done') {
          return {...event.data, 'content': _content.toString()};
        }
      }
      if (!stopped) error = 'The answer was interrupted.';
    } catch (e) {
      if (!stopped) error = e.toString();
    } finally {
      _cancelEvents();
    }
    return {'content': _content.toString(), 'truncated': true};
  }

  Future<Json> send(Json request, void Function(String) update) =>
      read(Api.I.tutor(request, _abort.future), update);
}

class Review {
  final Json row;
  final int streak;
  final bool missed;
  Review(this.row, this.streak, this.missed);
  Json get data => row['payload'];
  DateTime get due =>
      DateTime.parse(data['at']).toLocal().add(Duration(days: const [0, 1, 3, 7, 14, 30, 60][streak.clamp(0, 6)]));
  static List<Review> schedule(List<Json> newestFirst) {
    final groups = <(String?, String), List<Json>>{};
    for (final r in newestFirst) {
      final d = r['payload'];
      if (d is! Map || d['question'] is! String || DateTime.tryParse('${d['at']}') == null) continue;
      (groups[(r['notebook_id'] as String?, d['question'] as String)] ??= []).add(r);
    }
    return [
      for (final g in groups.values)
        Review(
          g.first,
          g.takeWhile((r) => r['payload']['correct'] == true).length,
          g.any((r) => r['payload']['correct'] == false),
        ),
    ]..sort((a, b) => a.due.compareTo(b.due));
  }
}
