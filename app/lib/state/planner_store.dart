
import 'package:flutter/foundation.dart';

import '../api/api.dart';
import '../api/models.dart';

/// Planner state: every item across all courses, the courses (notebooks) to tag them with, and calendar feeds.
/// The server holds the truth; this keeps a local copy and updates it optimistically.
class PlannerStore extends ChangeNotifier {
  List<PlannerItem> items = [];
  List<Notebook> courses = [];
  List<CalendarFeed> feeds = [];

  /// Reminders that are due and haven't been shown or pushed yet (2.0.0).
  List<PlannerItem> reminders = [];
  bool loading = false;
  String? error;

  Future<void> load() async {
    loading = true;
    notifyListeners();
    try {
      final r = await Future.wait([Api.I.get('/planner/items'), Api.I.get('/notebooks')]);
      items = [for (final j in r[0] as List) PlannerItem.fromJson(j)];
      courses = [for (final j in r[1] as List) Notebook.fromJson(j)];
      error = null;
    } catch (e) {
      error = e.toString();
    }
    loading = false;
    notifyListeners();
  }

  /// Due reminders from the server. Servers before 2.0.0 have none.
  Future<void> loadReminders() async {
    try {
      reminders = [for (final j in await Api.I.get('/planner/reminders') as List) PlannerItem.fromJson(j)];
      notifyListeners();
    } catch (_) {}
  }

  /// "Got it" on a reminder: the server marks it as shown so it doesn't come back.
  Future<void> dismissReminder(PlannerItem item) async {
    reminders.removeWhere((r) => r.id == item.id);
    notifyListeners();
    try {
      await Api.I.post('/planner/items/${item.id}/reminded', const {});
    } catch (_) {}
  }

  Notebook? course(String? id) => id == null ? null : courses.where((c) => c.id == id).firstOrNull;

  List<PlannerItem> subtasks(String id) =>
      items.where((i) => i.parentId == id).toList()..sort(byDate);

  static int byDate(PlannerItem a, PlannerItem b) {
    if (a.dueAt == null && b.dueAt == null) return b.priority - a.priority;
    if (a.dueAt == null) return 1;
    if (b.dueAt == null) return -1;
    final c = a.dueAt!.compareTo(b.dueAt!);
    return c != 0 ? c : b.priority - a.priority;
  }

  void _put(PlannerItem saved) {
    final i = items.indexWhere((x) => x.id == saved.id);
    if (i >= 0) {
      items[i] = saved;
    } else {
      items.add(saved);
    }
    notifyListeners();
  }

  Future<PlannerItem> save(PlannerItem item) async {
    final saved = PlannerItem.fromJson(item.id != null && items.any((x) => x.id == item.id)
        ? await Api.I.patch('/planner/items/${item.id}', item.toJson()..remove('id')..remove('origin'))
        : await Api.I.post('/planner/items', item.toJson()));
    _put(saved);
    return saved;
  }

  Future<void> saveAll(List<PlannerItem> list) async {
    if (list.isEmpty) return;
    final r = await Api.I.post('/planner/items/bulk', {'items': [for (final i in list) i.toJson()]}) as List;
    for (final j in r) {
      _put(PlannerItem.fromJson(j));
    }
  }

  Future<void> toggleDone(PlannerItem item) async {
    final was = item.status;
    item.status = item.done ? 'open' : 'done';
    notifyListeners();
    try {
      _put(PlannerItem.fromJson(await Api.I.patch('/planner/items/${item.id}', {'status': item.status})));
    } catch (e) {
      item.status = was;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> remove(PlannerItem item) async {
    items.removeWhere((x) => x.id == item.id || x.parentId == item.id);
    notifyListeners();
    await Api.I.delete('/planner/items/${item.id}');
  }

  /// Capture inbox: proposals from pasted text and/or a file. Nothing is saved.
  Future<List<PlannerItem>> capture({String? text, String? filename, Uint8List? bytes}) async {
    final r = await Api.I.postForm('/planner/capture', {
      'now': localNowIso(),
      if (text != null && text.trim().isNotEmpty) 'text': text,
    }, filename: filename, bytes: bytes) as Map<String, dynamic>;
    return [for (final j in r['items'] as List) PlannerItem.fromJson(j)..origin = 'capture'];
  }

  /// "Plan this": proposed subtasks before the deadline. Nothing is saved.
  Future<List<PlannerItem>> plan(PlannerItem item) async {
    final r = await Api.I.post('/planner/items/${item.id}/plan', {'now': localNowIso()}) as Map<String, dynamic>;
    return [for (final j in r['items'] as List) PlannerItem.fromJson(j)..origin = 'plan'];
  }

  Future<void> loadFeeds() async {
    feeds = [for (final j in await Api.I.get('/planner/feeds') as List) CalendarFeed.fromJson(j)];
    notifyListeners();
  }

  Future<Map<String, dynamic>> addFeed(String name, String url, {String? notebookId, String kind = 'event'}) async {
    final r = await Api.I.post('/planner/feeds',
        {'name': name, 'url': url, 'notebook_id': notebookId, 'kind': kind}) as Map<String, dynamic>;
    await Future.wait([loadFeeds(), load()]);
    return Map<String, dynamic>.from(r['sync'] ?? {});
  }

  Future<Map<String, dynamic>> syncFeed(String id) async {
    final r = await Api.I.post('/planner/feeds/$id/sync') as Map<String, dynamic>;
    await Future.wait([loadFeeds(), load()]);
    return r;
  }

  Future<void> removeFeed(String id) async {
    await Api.I.delete('/planner/feeds/$id');
    await Future.wait([loadFeeds(), load()]);
  }
}
