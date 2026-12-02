DateTime? _dt(dynamic v) => v == null ? null : DateTime.tryParse(v.toString())?.toLocal();

class Notebook {
  final String id;
  String title;
  String? emoji;
  String? summary;
  Map<String, dynamic> chatConfig;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final int sourceCount;
  int iconRev; // > 0: the notebook has an uploaded picture instead of the emoji

  Notebook.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        title = j['title'] ?? 'Untitled notebook',
        emoji = j['emoji'],
        summary = j['summary'],
        chatConfig = Map<String, dynamic>.from(j['chat_config'] ?? {}),
        createdAt = _dt(j['created_at']),
        updatedAt = _dt(j['updated_at']),
        sourceCount = (j['source_count'] as num?)?.toInt() ?? 0,
        iconRev = (j['icon_rev'] as num?)?.toInt() ?? 0;
}

class Source {
  final String id;
  final String notebookId;
  final String kind;
  String title;
  final String? url;
  final String status; // queued | processing | ready | error
  final String? error;
  final String? summary;
  final List<String> keyTopics;
  bool selected;
  final int? charCount;
  final String? embedModel; // the embeddings model its passages were indexed with (null: keyword search only)
  String? content;
  int contentOffset = 0; // where `content` starts when only the text around a citation was loaded
  int? contentLength; // the whole text's length then
  final DateTime? createdAt;

  Source.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        notebookId = j['notebook_id'],
        kind = j['kind'],
        title = j['title'] ?? 'Untitled source',
        url = j['url'],
        status = j['status'],
        error = j['error'],
        summary = j['summary'],
        keyTopics = List<String>.from(j['key_topics'] ?? const []),
        selected = (j['selected'] ?? 1) == 1 || j['selected'] == true,
        charCount = (j['char_count'] as num?)?.toInt(),
        embedModel = j['embed_model'] as String?,
        content = j['content'],
        contentOffset = (j['content_offset'] as num?)?.toInt() ?? 0,
        contentLength = (j['content_length'] as num?)?.toInt(),
        createdAt = _dt(j['created_at']);

  bool get busy => status == 'queued' || status == 'processing';
}

class Citation {
  final int n;
  final String chunkId, sourceId, sourceTitle, quote;
  final int charStart, charEnd;
  final int? page;

  Citation.fromJson(Map<String, dynamic> j)
      : n = (j['n'] as num).toInt(),
        chunkId = j['chunk_id'],
        sourceId = j['source_id'],
        sourceTitle = j['source_title'] ?? 'Source',
        quote = j['quote'] ?? '',
        charStart = (j['char_start'] as num).toInt(),
        charEnd = (j['char_end'] as num).toInt(),
        page = (j['page'] as num?)?.toInt();

  Map<String, dynamic> toJson() => {
        'n': n,
        'chunk_id': chunkId,
        'source_id': sourceId,
        'source_title': sourceTitle,
        'quote': quote,
        'char_start': charStart,
        'char_end': charEnd,
        'page': page,
      };
}

class ChatStep {
  final String type, label, detail;
  final String? note; // e.g. the personalisation profile under "Personalised"
  ChatStep.fromJson(Map<String, dynamic> j)
      : type = j['type'] ?? '',
        label = j['label'] ?? '',
        detail = j['detail'] ?? '',
        note = j['note'] as String?;
}

/// Something the chat model offered or did with a tool call (2.0.0): a Studio output (`kind` "studio") or planner
/// items to add (`kind` "tasks"). The user accepts or dismisses it from a card under the answer.
class ChatAction {
  final String id, kind;
  String status; // proposed | accepted | dismissed
  final String type, title, focus, reason;
  final Map<String, dynamic> options;
  final bool requested;
  String? outputId, error;
  final List<Map<String, dynamic>> items; // tasks: API-shaped planner items
  List<String> itemIds;

  ChatAction.fromJson(Map<String, dynamic> j)
      : id = j['id']?.toString() ?? '',
        kind = j['kind']?.toString() ?? '',
        status = j['status']?.toString() ?? 'proposed',
        type = j['type']?.toString() ?? '',
        title = j['title']?.toString() ?? '',
        focus = j['focus']?.toString() ?? '',
        reason = j['reason']?.toString() ?? '',
        options = Map<String, dynamic>.from(j['options'] ?? const {}),
        requested = j['requested'] == true,
        outputId = j['output_id'] as String?,
        error = j['error'] as String?,
        items = [for (final i in (j['items'] ?? const [])) Map<String, dynamic>.from(i)],
        itemIds = [for (final i in (j['item_ids'] ?? const [])) i.toString()];

  bool get open => status == 'proposed';
}

class ChatMessage {
  final String id;
  final String role;
  String content;
  String thinking;
  List<Citation> citations;
  List<ChatStep> steps;
  List<ChatAttachment> attachments;
  List<ChatAction> actions;
  final DateTime createdAt;
  bool streaming;
  String? error;
  DateTime? thinkingStarted;
  Duration? thoughtFor;

  /// Written by the model after the turn: on a question, a short title for what was asked; on an answer,
  /// a line on what it covered. Shown in the chat header and the prompt rail instead of the raw prompt.
  String? summary;

  ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    this.thinking = '',
    this.citations = const [],
    List<ChatStep>? steps,
    this.attachments = const [],
    DateTime? createdAt,
    this.streaming = false,
  })  : steps = steps ?? [],
        actions = [],
        createdAt = createdAt ?? DateTime.now();

  ChatMessage.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        role = j['role'],
        content = j['content'] ?? '',
        thinking = j['thinking'] ?? '',
        citations = [for (final c in (j['citations'] ?? const [])) Citation.fromJson(Map<String, dynamic>.from(c))],
        steps = [for (final s in (j['steps'] ?? const [])) ChatStep.fromJson(Map<String, dynamic>.from(s))],
        attachments = [
          for (final a in (j['attachments'] ?? const [])) ChatAttachment.fromJson(Map<String, dynamic>.from(a))
        ],
        actions = [for (final a in (j['actions'] ?? const [])) ChatAction.fromJson(Map<String, dynamic>.from(a))],
        createdAt = _dt(j['created_at']) ?? DateTime.now(),
        summary = j['summary'] as String?,
        streaming = false;
}

/// An image or video attached to a chat message (served from /attachments/{id}/media|thumb).
class ChatAttachment {
  final String id, kind, mime, name;
  final int? width, height;
  final double? duration;
  ChatAttachment.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        kind = j['kind'] ?? 'image',
        mime = j['mime'] ?? '',
        name = j['name'] ?? '',
        width = (j['width'] as num?)?.toInt(),
        height = (j['height'] as num?)?.toInt(),
        duration = (j['duration_s'] as num?)?.toDouble();

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'mime': mime,
        'name': name,
        'width': width,
        'height': height,
        'duration_s': duration,
      };

  bool get isVideo => kind == 'video';
  double get aspect => (width ?? 0) > 0 && (height ?? 0) > 0 ? width! / height! : (isVideo ? 16 / 9 : 1);
}

class ChatThread {
  final String id;
  String title;
  final DateTime? updatedAt;
  final int messageCount;

  ChatThread.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        title = j['title'] ?? 'New chat',
        updatedAt = _dt(j['updated_at']),
        messageCount = (j['message_count'] as num?)?.toInt() ?? 0;
}

class StudioOutput {
  final String id;
  final String type; // audio | report | flashcards | quiz | mindmap | table
  String title;
  final String status; // queued | running | ready | error
  final int progress;
  final String? error;
  final String prompt;
  final Map<String, dynamic> options;
  final List<String> sourceIds;
  final Map<String, dynamic> content;
  final bool hasMedia;
  final double? durationS;
  bool unread;
  final DateTime? createdAt;

  StudioOutput.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        type = j['type'],
        title = j['title'] ?? '',
        status = j['status'] ?? 'queued',
        progress = (j['progress'] as num?)?.toInt() ?? 0,
        error = j['error'],
        prompt = j['prompt'] ?? '',
        options = Map<String, dynamic>.from(j['options'] ?? {}),
        sourceIds = List<String>.from(j['source_ids'] ?? const []),
        content = Map<String, dynamic>.from(j['content'] ?? {}),
        hasMedia = (j['has_media'] ?? 0) == 1,
        durationS = (j['duration_s'] as num?)?.toDouble(),
        unread = (j['unread'] ?? 0) == 1,
        createdAt = _dt(j['created_at']);

  bool get busy => status == 'queued' || status == 'running';
}

class Note {
  final String id;
  final String kind;
  String title;
  String content;
  final List<Citation> citations;
  int version;
  final DateTime? updatedAt;

  Note.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        kind = j['kind'] ?? 'note',
        title = j['title'] ?? 'New note',
        content = j['content'] ?? '',
        citations = [for (final c in (j['citations'] ?? const [])) Citation.fromJson(Map<String, dynamic>.from(c))],
        version = (j['version'] as num?)?.toInt() ?? 1,
        updatedAt = _dt(j['updated_at']);
}

/// A planner date from the API: "YYYY-MM-DD" is an all-day date (kept as that local calendar day),
/// anything else is a UTC instant shown in local time.
DateTime? plannerDate(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
    final p = s.split('-').map(int.parse).toList();
    return DateTime(p[0], p[1], p[2]);
  }
  return DateTime.tryParse(s)?.toLocal();
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Local date/time -> API value: all-day as "YYYY-MM-DD", otherwise UTC ISO.
String? plannerApiDate(DateTime? d, bool allDay) {
  if (d == null) return null;
  if (allDay) return '${d.year}-${_two(d.month)}-${_two(d.day)}';
  return d.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z');
}

/// The device's local time with its UTC offset, e.g. 2026-11-28T14:03:00+08:00 (the server's `now`).
String localNowIso([DateTime? at]) {
  final n = at ?? DateTime.now();
  final off = n.timeZoneOffset;
  final sign = off.isNegative ? '-' : '+';
  final m = off.inMinutes.abs();
  return '${n.year}-${_two(n.month)}-${_two(n.day)}T${_two(n.hour)}:${_two(n.minute)}:${_two(n.second)}'
      '$sign${_two(m ~/ 60)}:${_two(m % 60)}';
}

const plannerKinds = ['task', 'assignment', 'exam', 'event', 'class', 'holiday', 'term'];

class PlannerItem {
  String? id;
  String? notebookId, parentId, notes, weight, feedId;
  String kind, title, status, origin;
  DateTime? dueAt, endAt, doneAt;

  /// When to remind the user (2.0.0); [remindedAt] is set once the reminder went out.
  DateTime? remindAt, remindedAt;
  bool allDay;
  int priority;
  int? effortMin;
  final DateTime? createdAt;

  PlannerItem({
    this.id,
    this.notebookId,
    this.parentId,
    this.kind = 'task',
    this.title = '',
    this.notes,
    this.dueAt,
    this.endAt,
    this.allDay = true,
    this.status = 'open',
    this.priority = 0,
    this.effortMin,
    this.weight,
    this.origin = 'manual',
    this.remindAt,
  })  : createdAt = null,
        feedId = null;

  PlannerItem.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        notebookId = j['notebook_id'],
        parentId = j['parent_id'],
        kind = j['kind'] ?? 'task',
        title = j['title'] ?? '',
        notes = j['notes'],
        dueAt = plannerDate(j['due_at']),
        endAt = plannerDate(j['end_at']),
        doneAt = plannerDate(j['done_at']),
        allDay = j['all_day'] == true || j['all_day'] == 1,
        status = j['status'] ?? 'open',
        priority = (j['priority'] as num?)?.toInt() ?? 0,
        effortMin = (j['effort_min'] as num?)?.toInt(),
        weight = j['weight'],
        origin = j['origin'] ?? 'manual',
        feedId = j['feed_id'],
        remindAt = plannerDate(j['remind_at']),
        remindedAt = plannerDate(j['reminded_at']),
        createdAt = _dt(j['created_at']);

  bool get done => status == 'done';

  /// Tasks and assignments have deadlines; the rest are things that happen at a time.
  bool get isDeadline => kind == 'task' || kind == 'assignment';

  Map<String, dynamic> toJson() => {
        'id': ?id,
        'notebook_id': notebookId,
        'parent_id': parentId,
        'kind': kind,
        'title': title,
        'notes': notes,
        'due_at': plannerApiDate(dueAt, allDay),
        'end_at': plannerApiDate(endAt, allDay),
        'all_day': allDay,
        'status': status,
        'priority': priority,
        'effort_min': effortMin,
        'weight': weight,
        'remind_at': plannerApiDate(remindAt, false),
        'origin': origin,
      };
}

class CalendarFeed {
  final String id, name, url, kind;
  final String? notebookId, lastError;
  final DateTime? lastSynced;
  final int itemCount;

  CalendarFeed.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        name = j['name'] ?? 'Calendar',
        url = j['url'] ?? '',
        kind = j['kind'] ?? 'event',
        notebookId = j['notebook_id'],
        lastError = j['last_error'],
        lastSynced = _dt(j['last_synced']),
        itemCount = (j['item_count'] as num?)?.toInt() ?? 0;
}
