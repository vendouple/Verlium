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
    await prefs.setString(key('out:$id'), jsonEncode(row));
    final cache = key('attempts');
    final existing = List<Json>.from(jsonDecode(prefs.getString(cache) ?? '[]'));
    existing.insert(0, row);
    await prefs.setString(cache, jsonEncode(existing));
    await flush();
  }

  static Future<void>? _active;
  static Future<void> flush() => _active ??= _send().whenComplete(() => _active = null);
  static Future<void> _send() async {
    final scope = prefix;
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys().where((k) => k.startsWith('${scope}out:'))) {
      if (scope != prefix) return;
      try {
        final raw = prefs.getString(k);
        if (raw == null) continue;
        await Api.I.post('/study/records', jsonDecode(raw)).timeout(const Duration(seconds: 10));
        await prefs.remove(k);
      } on ApiException catch (e) {
        if (e.status == 404 || e.status == 409 || e.status == 422) continue;
        return;
      } catch (_) {
        return;
      }
    }
  }

  static Future<List<Json>> attempts() async {
    final prefs = await SharedPreferences.getInstance();
    final cache = key('attempts');
    var list = List<Json>.from(jsonDecode(prefs.getString(cache) ?? '[]'));
    try {
      await flush();
      list = await fetch('attempt').timeout(const Duration(seconds: 8));
      await prefs.setString(cache, jsonEncode(list));
    } catch (_) {}
    final byId = {for (final row in list) row['id']: row};
    for (final k in prefs.getKeys().where((k) => k.startsWith(key('out:')))) {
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
  String? error;
  bool get stopped => _abort.isCompleted;
  void stop() {
    if (!stopped) _abort.complete();
  }

  Future<Json> read(Stream<ChatEvent> events, void Function(String) update) async {
    final clock = Stopwatch()..start();
    try {
      await for (final event in events) {
        if (stopped) break;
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
