import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'study.dart';
import '../api/api.dart';
import '../api/models.dart';

const _uuid = Uuid();

const _imageExt = {'png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp'};
const _videoExt = {'mp4', 'mov', 'webm', 'mkv', 'm4v', 'avi'};

/// 'image' | 'video' | null (not attachable), from the file name.
String? attachmentKind(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return _imageExt.contains(ext) ? 'image' : (_videoExt.contains(ext) ? 'video' : null);
}

/// A file picked/dropped/pasted into the chat box, uploading or ready to send.
class PendingAttachment {
  final String localId = _uuid.v4();
  final String name, kind;
  final Uint8List bytes; // kept for the instant local preview (images)
  ChatAttachment? uploaded;
  String? error;
  PendingAttachment(this.name, this.kind, this.bytes);
  bool get uploading => uploaded == null && error == null;
}

/// State for one open notebook: sources, chat threads, notes, Studio outputs.
/// Polls while sources are processing or Studio outputs are generating.
class NotebookStore extends ChangeNotifier {
  final String id;
  NotebookStore(this.id);

  Notebook? notebook;
  List<Source> sources = [];
  List<Note> notes = [];
  List<StudioOutput> outputs = [];
  List<String> suggestions = [];
  String? error;

  /// The models sources are embedded and read (OCR) with now; sources done with others can be redone.
  String? embeddingsModel, visionModel;
  bool loading = true;
  bool _disposed = false;
  Timer? _poll;

  // ---- chat state
  List<ChatThread> threads = [];
  String? threadId; // null = a fresh chat that has no thread yet
  List<ChatMessage> messages = [];
  bool incognito = false;
  String? reasoningEffort; // null = model default | none | low | medium | high | xhigh | max
  StreamSubscription<ChatEvent>? _answer;
  // After 'done' the stream stays open briefly for the turn summary ('turn'); the chat box is free by then.
  StreamSubscription<ChatEvent>? _tail;

  /// "Ask about" sub chats (2.1.0): small chats of their own about one answer, that know the chat they came
  /// from. Only conversations with replies in a saved thread are cached and synced.
  final List<SubChat> subChats = [];

  /// The sub chat open now: beside the chat on desktop, as its own page on phones.
  SubChat? activeSubChat;

  List<SubChat> subChatsFor(String answerId) => [for (final s in subChats) if (s.answerId == answerId) s];

  /// Bumped when something (topic chip, mind-map node, flashcard "Explain") posts to chat,
  /// so the narrow layout can switch to the Chat tab.
  final chatRequests = ValueNotifier<int>(0);

  /// Source opened in the Sources panel viewer, if any.
  Source? openSource;
  ({int start, int end})? highlight;

  /// Note or Studio output opened in the Studio panel, if any.
  Note? openNote;
  StudioOutput? openOutput;

  bool get responding => _answer != null;

  // ---- chat attachments ---------------------------------------------------------
  final List<PendingAttachment> pending = [];
  bool get attachmentsUploading => pending.any((p) => p.uploading);
  List<ChatAttachment> get readyAttachments => [for (final p in pending) if (p.uploaded != null) p.uploaded!];

  /// Returns an error message for files that can't be attached (wrong type / too big / too many).
  String? attach(String name, Uint8List bytes) {
    final kind = attachmentKind(name);
    if (kind == null) return '$name: only images and videos can be attached to chat';
    if (pending.length >= 10) return 'Up to 10 attachments per message';
    final max = kind == 'image' ? 25 : 300;
    if (bytes.length > max * 1024 * 1024) return '$name is larger than $max MB';
    final p = PendingAttachment(name, kind, bytes);
    pending.add(p);
    notifyListeners();
    Api.I.upload('/notebooks/$id/attachments', name, bytes).then((r) {
      p.uploaded = ChatAttachment.fromJson(Map<String, dynamic>.from(r));
    }, onError: (Object e) {
      p.error = e.toString();
    }).whenComplete(notifyListeners);
    return null;
  }

  void removeAttachment(PendingAttachment p) {
    pending.remove(p);
    notifyListeners();
  }
  bool get viewerOpen => openNote != null || openOutput != null;
  List<Source> get selectedSources => sources.where((s) => s.selected && !s.busy && s.status == 'ready').toList();

  Future<void> load() async {
    try {
      final r = await Future.wait([
        Api.I.get('/notebooks/$id'),
        Api.I.get('/notebooks/$id/sources'),
        Api.I.get('/notebooks/$id/threads'),
        Api.I.get('/notebooks/$id/notes'),
        Api.I.get('/notebooks/$id/studio'),
      ]);
      if (_disposed) return;
      notebook = Notebook.fromJson(r[0]);
      sources = [for (final s in r[1]) Source.fromJson(s)];
      threads = [for (final t in r[2]) ChatThread.fromJson(t)];
      notes = [for (final n in r[3]) Note.fromJson(n)];
      outputs = [for (final o in r[4]) StudioOutput.fromJson(o)];
      error = null;
      if (threads.isNotEmpty) await openThread(threads.first.id, notify: false);
      if (_disposed) return;
      await _loadSubChats();
      if (_disposed) return;
      _loadIndexModels();
      _schedulePoll();
      if (notebook!.summary != null && suggestions.isEmpty) _loadSuggestions();
    } catch (e) {
      error = e.toString();
    }
    loading = false;
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadIndexModels() async {
    try {
      final r = Map<String, dynamic>.from(await Api.I.get('/settings/index-models'));
      embeddingsModel = r['embeddings'] as String?;
      visionModel = r['vision'] as String?;
      if (!_disposed) notifyListeners();
    } catch (_) {} // an older server: no embedding info
  }

  /// Ready sources embedded with another model than the current one (or not at all, when one is set now).
  List<Source> get staleEmbeddings => embeddingsModel == null
      ? []
      : [for (final s in sources) if (s.status == 'ready' && s.embedModel != embeddingsModel) s];

  /// Embed a source's passages again with the current embeddings model (fast: no re-reading).
  Future<void> reembedSource(Source s) async {
    final i = sources.indexWhere((x) => x.id == s.id);
    final updated = Source.fromJson(await Api.I.post('/sources/${s.id}/reembed'));
    if (i >= 0) sources[i] = updated;
    _schedulePoll();
    notifyListeners();
  }

  Future<void> reembedAll() async {
    for (final s in staleEmbeddings) {
      await reembedSource(s);
    }
  }

  Future<void> _loadSuggestions() async {
    try {
      suggestions = List<String>.from(await Api.I.get('/notebooks/$id/suggestions'));
      notifyListeners();
    } catch (_) {}
  }

  void _schedulePoll() {
    _poll?.cancel();
    if (sources.any((s) => s.busy) || outputs.any((o) => o.busy)) {
      _poll = Timer(const Duration(seconds: 3), _refresh);
    }
  }

  Future<void> _refresh() async {
    final wasBusy = sources.where((s) => s.busy).length;
    try {
      if (wasBusy > 0) {
        sources = [for (final s in await Api.I.get('/notebooks/$id/sources')) Source.fromJson(s)];
        if (sources.where((s) => s.busy).length < wasBusy) {
          notebook = Notebook.fromJson(await Api.I.get('/notebooks/$id'));
          if (!sources.any((s) => s.busy)) _loadSuggestions();
        }
      }
      if (outputs.any((o) => o.busy)) {
        outputs = [for (final o in await Api.I.get('/notebooks/$id/studio')) StudioOutput.fromJson(o)];
        if (openOutput != null) openOutput = outputs.where((o) => o.id == openOutput!.id).firstOrNull;
      }
      notifyListeners();
    } catch (_) {}
    _schedulePoll();
  }

  // ---- notebook ------------------------------------------------------------
  void setNotebook(Notebook nb) {
    notebook = nb;
    notifyListeners();
  }

  Future<void> rename(String title) async {
    notebook = Notebook.fromJson(await Api.I.patch('/notebooks/$id', {'title': title}));
    notifyListeners();
  }

  Future<void> setChatConfig(Map<String, dynamic> cfg) async {
    notebook = Notebook.fromJson(await Api.I.patch('/notebooks/$id', {'chat_config': cfg}));
    notifyListeners();
  }

  // ---- sources -------------------------------------------------------------
  void _addSource(dynamic json) {
    sources.add(Source.fromJson(json));
    _schedulePoll();
    notifyListeners();
  }

  Future<void> uploadFile(String name, Uint8List bytes) async =>
      _addSource(await Api.I.upload('/notebooks/$id/sources/upload', name, bytes, fields: {'id': _uuid.v4()}));

  Future<void> addLinks(List<String> urls) async {
    for (final u in urls) {
      _addSource(await Api.I.post('/notebooks/$id/sources/link', {'id': _uuid.v4(), 'url': u}));
    }
  }

  Future<void> addText(String text, {String? title}) async =>
      _addSource(await Api.I.post('/notebooks/$id/sources/text', {'id': _uuid.v4(), 'text': text, 'title': title}));

  Future<void> toggleSource(Source s, bool v) async {
    s.selected = v;
    notifyListeners();
    await Api.I.patch('/sources/${s.id}', {'selected': v});
  }

  Future<void> selectAll(bool v) async {
    for (final s in sources) {
      s.selected = v;
    }
    notifyListeners();
    await Api.I.post('/notebooks/$id/sources/select?selected=$v');
  }

  Future<void> renameSource(Source s, String title) async {
    s.title = title;
    notifyListeners();
    await Api.I.patch('/sources/${s.id}', {'title': title});
  }

  Future<void> removeSource(Source s) async {
    sources.remove(s);
    if (openSource?.id == s.id) openSource = null;
    notifyListeners();
    await Api.I.delete('/sources/${s.id}');
  }

  Future<void> retrySource(Source s) async {
    final i = sources.indexOf(s);
    sources[i] = Source.fromJson(await Api.I.post('/sources/${s.id}/retry'));
    _schedulePoll();
    notifyListeners();
  }

  /// Opens a source on its guide (summary and key points). From a citation, only the text around the cited
  /// passage is loaded; the whole text loads on request (loadFullSource).
  Future<void> showSource(String sourceId, {int? start, int? end}) async {
    final cited = start != null && end != null;
    openSource = Source.fromJson(await Api.I.get('/sources/$sourceId', {
      if (cited) ...{'content': 'true', 'start': '$start', 'end': '$end'},
    }));
    highlight = cited ? (start: start, end: end) : null;
    notifyListeners();
  }

  Future<void> loadFullSource() async {
    final s = openSource;
    if (s == null) return;
    final full = Source.fromJson(await Api.I.get('/sources/${s.id}', {'content': 'true'}));
    if (openSource?.id == s.id) openSource = full;
    notifyListeners();
  }

  void closeSource() {
    openSource = null;
    highlight = null;
    notifyListeners();
  }

  // ---- chat threads ---------------------------------------------------------
  Future<void> openThread(String tid, {bool notify = true}) async {
    if (responding) stop();
    _forgetPrivate();
    incognito = false;
    threadId = tid;
    activeSubChat = null;
    messages = [for (final m in await Api.I.get('/threads/$tid/messages')) ChatMessage.fromJson(m)];
    if (notify) notifyListeners();
  }

  /// "New chat": the thread is created on the first question (so empty chats don't pile up).
  /// Starting a new chat also makes the server recap the previous one for personalisation.
  void newChat({bool incognito = false}) {
    if (responding) stop();
    _forgetPrivate();
    this.incognito = incognito;
    threadId = null;
    messages = [];
    activeSubChat = null;
    notifyListeners();
  }

  void setIncognito(bool v) => newChat(incognito: v);

  void setReasoningEffort(String? e) {
    reasoningEffort = e;
    notifyListeners();
  }

  Future<void> refreshThreads() async {
    threads = [for (final t in await Api.I.get('/notebooks/$id/threads')) ChatThread.fromJson(t)];
    notifyListeners();
  }

  Future<void> renameThread(ChatThread t, String title) async {
    t.title = title;
    notifyListeners();
    await Api.I.patch('/threads/${t.id}', {'title': title});
  }

  Future<void> deleteThread(ChatThread t) async {
    await Api.I.delete('/threads/${t.id}');
    _discard((s)=>s.threadId==t.id);
    await saveSubChats();
    threads.removeWhere((x) => x.id == t.id);
    if (threadId == t.id) newChat();
    notifyListeners();
  }

  /// "Branch to new chat": copies the chat up to this user message's answer into a new thread and opens it.
  Future<void> branchFrom(ChatMessage m) async {
    if (incognito || threadId == null) return;
    final t = ChatThread.fromJson(await Api.I.post('/threads/$threadId/branch', {'message_id': m.id}));
    threads.insert(0, t);
    await openThread(t.id);
  }

  /// Edit a sent message: it and everything after it are replaced by the edited question and a new answer.
  void editMessage(ChatMessage m, String text) {
    final i = messages.indexOf(m);
    if (i < 0 || responding || (text.trim().isEmpty && m.attachments.isEmpty)) return;
    final removed=messages.skip(i).map((m)=>m.id).toSet();
    _discard((s)=>removed.contains(s.answerId));
    saveSubChats();
    messages.removeRange(i, messages.length);
    ask(text, attachments: m.attachments, replaceFrom: m.id);
  }

  // ---- ask -------------------------------------------------------------------
  void ask(String question, {List<ChatAttachment>? attachments, String? replaceFrom, String? model}) {
    final atts = attachments ?? readyAttachments;
    if (responding || (attachments == null && attachmentsUploading) || (question.trim().isEmpty && atts.isEmpty)) {
      return;
    }
    chatRequests.value++;
    final history = [
      for (final m in messages.where((m) => !m.streaming && m.error == null && m.content.isNotEmpty))
        {'role': m.role, 'content': m.content}
    ];
    final userMsg = ChatMessage(id: _uuid.v4(), role: 'user', content: question.trim(), attachments: atts);
    if (attachments == null) pending.clear();
    final answer = ChatMessage(id: 'pending', role: 'assistant', content: '', streaming: true);
    messages.addAll([userMsg, answer]);
    notifyListeners();

    final isNewThread = threadId == null && !incognito;
    _answer = Api.I
        .ask(id, userMsg.content,
            messageId: userMsg.id,
            model: model,
            threadId: incognito ? null : threadId,
            incognito: incognito,
            history: history,
            reasoningEffort: reasoningEffort,
            attachmentIds: [for (final a in atts) a.id],
            replaceFrom: incognito ? null : replaceFrom,
            now: localNowIso())
        .listen(
      (e) {
        switch (e.type) {
          case 'start':
            if (!incognito) threadId = e.data['thread_id'] as String?;
          case 'step':
            answer.steps.add(ChatStep.fromJson(e.data));
          case 'thinking':
            answer.thinkingStarted ??= DateTime.now();
            answer.thinking += e.data['text'] as String;
          case 'delta':
            if (answer.thinkingStarted != null && answer.thoughtFor == null) {
              answer.thoughtFor = DateTime.now().difference(answer.thinkingStarted!);
            }
            answer.content += e.data['text'] as String;
          case 'replace': // the server dropped text written before a tool call
            answer.content = e.data['text'] as String;
          case 'action': // a Studio or planner card (2.0.0); a Studio output it already started shows up too
            final a = ChatAction.fromJson(e.data);
            answer.actions.add(a);
            if (a.outputId != null) _reloadOutputs();
          case 'done':
            final done = ChatMessage.fromJson({...e.data, 'role': 'assistant'});
            done.thoughtFor = answer.thoughtFor;
            final i = messages.indexOf(answer);
            if (i >= 0) messages[i] = done;
            answer.streaming = false;
            _tail = _answer;
            _answer = null; // the answer is complete: free the chat box while the summary is written
          case 'turn':
            for (final m in messages) {
              if (m.id == e.data['user_message_id']) m.summary = e.data['title'] as String?;
              if (m.id == e.data['id']) m.summary = e.data['summary'] as String?;
            }
            final title = e.data['thread_title'] as String?;
            if (title != null) threads.where((t) => t.id == threadId).firstOrNull?.title = title;
          case 'error':
            answer.error = e.data['message']?.toString();
        }
        notifyListeners();
      },
      onError: (Object err) {
        if (!answer.streaming) return; // the summary failed after a finished answer: nothing to show
        answer.error = err.toString();
        _finishAnswer(answer);
      },
      onDone: () {
        if (answer.streaming) _finishAnswer(answer);
        _tail = null;
        if (isNewThread || !incognito) refreshThreads();
      },
      cancelOnError: true,
    );
  }

  void _finishAnswer(ChatMessage answer) {
    answer.streaming = false;
    if (_tail == null) _answer = null;
    notifyListeners();
  }

  void stop() {
    _answer?.cancel();
    for (final m in messages.where((m) => m.streaming)) {
      m.streaming = false;
    }
    _answer = null;
    notifyListeners();
  }

  // ---- "ask about": sub chats (2.1.0) ----------------------------------------------------
  /// Starts a sub chat about [answer] (or part of it: some selected text, or a picture of an area) and makes it
  /// the open one. It carries the chat up to that answer as context, so it knows what was said, but what's asked
  /// in it stays out of the main chat. An unused sub chat about the same answer is reused.
  SubChat startSubChat(ChatMessage answer, {String quote = '', ChatAttachment? image, Uint8List? preview}) {
    final i = messages.indexOf(answer);
    final before = [
      for (final m in messages.take(i + 1))
        if (!m.streaming && m.error == null && m.content.isNotEmpty) m,
    ];
    final ctx = <Map<String, String>>[
      for (final m in before.skip(before.length > 8 ? before.length - 8 : 0))
        {'role': m.role, 'content': _clip(m.content, m.id == answer.id ? 16000 : 4000)},
    ];
    final parent = incognito ? 'Incognito chat' : (threads.where((t) => t.id == threadId).firstOrNull?.title ?? 'Chat');
    final focus = _clip(quote, 16000);
    // An unfinished question belongs to its specific passage. Selecting a different part
    // of the same answer must never silently retarget it.
    var sub = subChats.where((x) =>
        x.answerId == answer.id && x.messages.isEmpty &&
        (!x.hasDraft || (x.quote == focus && x.image?.id == image?.id))).firstOrNull;
    if (sub == null) {
      sub = SubChat(this,
          id: _uuid.v4(),
          answerId: answer.id,
          threadId: incognito ? null : threadId,
          parentTitle: parent,
          answer: _clip(answer.content, 16000),
          context: ctx);
      subChats.add(sub);
    }
    sub.setFocus(focus, image, preview);
    activeSubChat = sub;
    notifyListeners();
    return sub;
  }

  /// Lets a sub chat tell the chat that something it shows changed (its name under the answer).
  void touch() => notifyListeners();

  void openSubChat(SubChat? sub) {
    activeSubChat = sub;
    notifyListeners();
  }

  /// Keep unfinished questions for this notebook session, but drop untouched panes.
  void closeSubChat() {
    final sub = activeSubChat;
    activeSubChat = null;
    if (sub != null && sub.messages.isEmpty && !sub.hasDraft && !sub.responding) {
      subChats.remove(sub);
      sub.dispose();
    }
    notifyListeners();
  }

  Future<void> deleteSubChat(SubChat sub) async {
    subChats.remove(sub);
    if (activeSubChat == sub) activeSubChat = null;
    notifyListeners();
    sub.dispose();
    if (sub.threadId == null || sub.messages.isEmpty) return;
    await Future.wait([saveSubChats(), _removeRemote(sub.id, after: sub._syncDone)]);
  }

  void _discard(bool Function(SubChat) test) {
    for (final sub in subChats.where(test).toList()) {
      subChats.remove(sub);
      if (activeSubChat == sub) activeSubChat = null;
      sub.dispose();
    }
  }

  void _forgetPrivate() => _discard((s) => s.threadId == null);
  final _studyScope = Study.prefix;
  String get _subChatsKey => '${_studyScope}subchats_$id';

  Future<void> _removeRemote(String sid, {Future<void>? after}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_subChatsKey:deleted:$sid';
    await prefs.setBool(key, true);
    // DELETE must run after the last POST, including a first save still in flight.
    await after;
    if (_studyScope != Study.prefix) return;
    try {
      await Api.I.delete('/study/records/$sid');
      await prefs.remove('$_subChatsKey:synced:$sid');
      await prefs.remove(key);
    } catch (_) {
      // Retain the deletion marker for the next notebook load.
    }
  }

  Future<void> _loadSubChats() async {
    final prefs = await SharedPreferences.getInstance();
    final old = 'subchats_$id';
    final raw = prefs.getString(_subChatsKey) ?? prefs.getString(old);
    final saved = <String, SubChat>{};
    final prefix = '$_subChatsKey:deleted:';
    final deleted = {for (final k in prefs.getKeys()) if (k.startsWith(prefix)) k.substring(prefix.length)};
    for (final sid in deleted) {
      unawaited(_removeRemote(sid));
    }
    SubChat? read(dynamic data) {
      try {
        final sub = SubChat.fromJson(this, Map<String, dynamic>.from(data));
        if (!deleted.contains(sub.id) && threads.any((t) => t.id == sub.threadId)) return sub;
      } catch (_) {
        // An unreadable entry shouldn't hide other discussions.
      }
      return null;
    }

    if (raw != null) {
      try {
        for (final row in jsonDecode(raw) as List) {
          final sub = read(row);
          if (sub != null) saved[sub.id] = sub;
        }
      } catch (_) {
        // Recover from the server if the local cache is malformed.
      }
    }
    if (_disposed || _studyScope != Study.prefix) return;
    try {
      final records = await Study.fetch('subchat', id);
      final remoteIds = records.map((r) => r['id']).toSet();
      saved.removeWhere((sid, _) => prefs.getBool('$_subChatsKey:synced:$sid') == true && !remoteIds.contains(sid));
      for (final r in records) {
        final sub = read(r['payload']);
        if (sub == null || sub.id != r['id'] || sub.threadId != r['parent_id']) continue;
        final local = saved[sub.id];
        final key = '$_subChatsKey:synced:${sub.id}';
        var pending = false;
        if (local != null && local.threadId == sub.threadId && local.answerId == sub.answerId) {
          // Two devices can each add an exchange while one is offline. Keep the
          // server's order, followed by the messages it hasn't acknowledged.
          final known = sub.messages.map((m) => m.id).toSet();
          for (final message in local.messages) {
            if (known.add(message.id)) {
              sub.messages.add(message);
              pending = true;
            }
          }
        }
        saved[sub.id] = sub;
        await prefs.setBool(key, !pending);
      }
    } catch (_) {
      // Offline or on a pre-3.0 server, keep the last local copy.
    }
    if (_disposed) return;
    subChats
      ..clear()
      ..addAll(saved.values);
    await saveSubChats();
    await prefs.remove(old);
    for (final s in saved.values) {
      if (prefs.getBool('$_subChatsKey:synced:${s.id}') != true) unawaited(_sync(s));
    }
  }

  Future<void> _sync(SubChat s) {
    if (s.threadId == null || !subChats.contains(s)) return Future.value();
    final payload = s.toJson();
    // Serialize turns for one discussion. Other discussions can sync independently.
    return s._syncDone = s._syncDone.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final key = '$_subChatsKey:synced:${s.id}';
      await prefs.setBool(key, false);
      if (!subChats.contains(s) || _studyScope != Study.prefix) return;
      try {
        await Study.put('subchat', payload, id: s.id, parent: s.threadId, course: id);
        await prefs.setBool(key, true);
      } on ApiException catch (e) {
        if (e.status == 409 && subChats.remove(s)) {
          if (activeSubChat == s) activeSubChat = null;
          if (!_disposed) {
            s.dispose();
            notifyListeners();
          }
          await prefs.remove(key);
          await saveSubChats();
        }
      } catch (_) {
        // A later load retries the unsynced copy.
      }
    });
  }

  Future<void> saveSubChats([SubChat? changed]) async {
    final list = [for (final s in subChats) if (s._canSave) s.toJson()];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_subChatsKey, jsonEncode(list));
    if (changed != null && changed._canSave) await _sync(changed);
  }

  Future<ChatAttachment> uploadSnip(Uint8List png) async => ChatAttachment.fromJson(
      Map<String, dynamic>.from(await Api.I.upload('/notebooks/$id/attachments', 'selection.png', png)));

  Future<void> clearChat() async {
    await Api.I.delete('/notebooks/$id/chat');
    _discard((_)=>true);
    await saveSubChats();
    threads.clear();
    newChat();
  }

  // ---- notes ---------------------------------------------------------------
  Future<Note> createNote(
      {String title = 'New note', String content = '', String kind = 'note', List<Citation> citations = const []}) async {
    final n = Note.fromJson(await Api.I.post('/notebooks/$id/notes', {
      'id': _uuid.v4(),
      'kind': kind,
      'title': title,
      'content': content,
      'citations': [for (final c in citations) c.toJson()],
    }));
    notes.insert(0, n);
    notifyListeners();
    return n;
  }

  Future<void> saveNote(Note n, {String? title, String? content}) async {
    final updated = Note.fromJson(await Api.I.patch('/notes/${n.id}', {
      'title': ?title,
      'content': ?content,
      'base_version': n.version,
    }));
    notes[notes.indexWhere((x) => x.id == n.id)] = updated;
    if (openNote?.id == n.id) openNote = updated;
    notifyListeners();
  }

  Future<void> deleteNote(Note n) async {
    notes.removeWhere((x) => x.id == n.id);
    if (openNote?.id == n.id) openNote = null;
    notifyListeners();
    await Api.I.delete('/notes/${n.id}');
  }

  void showNote(Note? n) {
    openNote = n;
    openOutput = null;
    notifyListeners();
  }

  // ---- chat actions (2.0.0) ---------------------------------------------------
  Future<void> _reloadOutputs() async {
    try {
      outputs = [for (final o in await Api.I.get('/notebooks/$id/studio')) StudioOutput.fromJson(o)];
      _schedulePoll();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveAction(ChatMessage m, ChatAction a) async {
    if (incognito || m.id == 'pending') return; // not stored on the server
    try {
      await Api.I.patch('/messages/${m.id}/actions/${a.id}', {
        'status': a.status,
        'output_id': ?a.outputId,
        if (a.kind == 'tasks') 'item_ids': a.itemIds,
      });
    } catch (_) {} // the card already changed; the server copy is only for reopening the chat
  }

  /// Make the suggested Studio output, or add the chosen planner items ([items]; all of them by default).
  Future<void> acceptAction(ChatMessage m, ChatAction a, {List<Map<String, dynamic>>? items}) async {
    if (a.kind == 'studio') {
      await generate(a.type, prompt: a.focus, options: a.options);
      a.outputId = outputs.firstOrNull?.id;
    } else {
      final r = await Api.I.post('/planner/items/bulk', {
        'items': [for (final i in items ?? a.items) {...i, 'origin': 'chat'}],
      }) as List;
      a.itemIds = [for (final j in r) (j as Map)['id'].toString()];
    }
    a.status = 'accepted';
    notifyListeners();
    await _saveAction(m, a);
  }

  Future<void> acceptSave(ChatMessage message,ChatAction a,String content)async{
    if(a.type=='note'){
      await createNote(title:a.title,content:content);
    }else if(a.type=='link'){
      await addLinks([content]);
    }else{
      await addText(content,title:a.title);
    }
    a.status='accepted';
    notifyListeners();
    await _saveAction(message,a);
  }

  Future<void> dismissAction(ChatMessage m, ChatAction a) async {
    a.status = 'dismissed';
    notifyListeners();
    await _saveAction(m, a);
  }

  // ---- studio ----------------------------------------------------------------
  Future<void> generate(String type, {String prompt = '', Map<String, dynamic> options = const {}}) async {
    final o = StudioOutput.fromJson(await Api.I.post('/notebooks/$id/studio', {
      'id': _uuid.v4(),
      'type': type,
      'prompt': prompt,
      'options': options,
      'source_ids': [for (final s in selectedSources) s.id],
    }));
    outputs.insert(0, o);
    _schedulePoll();
    notifyListeners();
  }

  void showOutput(StudioOutput? o) {
    openOutput = o;
    openNote = null;
    if (o != null && o.unread) {
      o.unread = false;
      Api.I.patch('/studio/${o.id}', {'unread': false});
    }
    notifyListeners();
  }

  Future<void> renameOutput(StudioOutput o, String title) async {
    o.title = title;
    notifyListeners();
    await Api.I.patch('/studio/${o.id}', {'title': title});
  }

  Future<void> retryOutput(StudioOutput o) async {
    final i = outputs.indexWhere((x) => x.id == o.id);
    outputs[i] = StudioOutput.fromJson(await Api.I.post('/studio/${o.id}/retry'));
    _schedulePoll();
    notifyListeners();
  }

  Future<void> deleteOutput(StudioOutput o) async {
    outputs.removeWhere((x) => x.id == o.id);
    if (openOutput?.id == o.id) openOutput = null;
    notifyListeners();
    await Api.I.delete('/studio/${o.id}');
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _answer?.cancel();
    _tail?.cancel();
    for (final x in subChats) {
      x.dispose();
    }
    chatRequests.dispose();
    super.dispose();
  }
}

/// The question sent for "ask about this": the user's words plus the part of the answer they mean.
String asideQuestion(String question, String quote, bool hasImage) {
  final whole = quote.trim().isEmpty && !hasImage; // "Ask about this answer"
  final q = question.trim().isNotEmpty
      ? question.trim()
      : whole
          ? 'Explain this answer in more detail.'
          : 'Explain this part in more detail.';
  if (quote.trim().isNotEmpty) {
    final quoted = quote.trim().split('\n').map((l) => '> $l').join('\n');
    return 'About this part of your answer:\n$quoted\n\n$q';
  }
  return hasImage ? 'About the part of your answer in the attached picture:\n\n$q' : q;
}

String _clip(String text, int max) {
  if (text.length <= max) return text;
  final prefix = text.characters.take(max).toString();
  return prefix.length == text.length ? text : '$prefix…';
}

/// An "Ask about" sub chat (2.1.0): a chat of its own about one answer, like a sub-agent of the main chat. It's
/// sent as an incognito chat whose history is the main chat up to that answer plus what was said in it, so the
/// model knows the conversation it came from and the main chat stays as it was.
class SubChat extends ChangeNotifier {
  final NotebookStore store;
  final String id, answerId, parentTitle, answer;
  final String? threadId; // the chat it came from (null: a new or incognito chat)
  final List<Map<String, String>> context; // the main chat up to and including [answer]
  final DateTime createdAt;
  SubChat(this.store,
      {required this.id,
      required this.answerId,
      required this.threadId,
      required this.parentTitle,
      required this.answer,
      required this.context,
      DateTime? createdAt})
      : createdAt = createdAt ?? DateTime.now();

  // What the next question is about: a quote, or a picture of an area (with its local preview).
  String quote = '';
  // Unlike sent messages, this is deliberately absent from toJson and the sync queue.
  String draft = '';
  bool get hasDraft => draft.trim().isNotEmpty;
  Future<void> _syncDone = Future.value();
  bool get _canSave => threadId != null &&
      messages.any((m) => m.role == 'assistant' && !m.streaming && m.content.isNotEmpty);
  ChatAttachment? image;
  Uint8List? preview;
  final List<ChatMessage> messages = [];
  StreamSubscription<ChatEvent>? _sub;
  bool get responding => _sub != null;

  /// The first question, as the sub chat's name.
  String get title {
    final q = messages.where((m) => m.role == 'user').firstOrNull;
    if (q == null && !hasDraft) return 'Ask about this';
    final t = (q?.content ?? 'Draft · $draft').replaceAll(RegExp(r'\s+'), ' ').trim();
    return _clip(t, 60);
  }

  void setFocus(String q, ChatAttachment? img, [Uint8List? png]) {
    quote = q;
    image = img;
    preview = png;
    notifyListeners();
  }

  void clearFocus() => setFocus('', null);

  /// History sent with a question: the main chat's context first (it always ends with the answer this is
  /// about), then the latest of this chat. The server fits them to the model context window.
  List<Map<String, String>> _history() {
    final own = [
      for (final m in messages.where((m) => !m.streaming && m.error == null && m.content.isNotEmpty))
        {
          'role': m.role,
          'content': m.role == 'user' && m.summary != null
              ? asideQuestion(m.content, m.summary!, false)
              : m.content,
        },
    ];
    final mine = own.skip(own.length > 80 ? own.length - 80 : 0).toList();
    final room = 96 - mine.length;
    return [...context.skip(context.length > room ? context.length - room : 0), ...mine];
  }

  void ask(String text) {
    if (responding || (text.trim().isEmpty && quote.isEmpty && image == null)) return;
    final history = _history();
    final sent = asideQuestion(text, quote, image != null);
    final atts = image == null ? const <ChatAttachment>[] : [image!];
    final whole = quote.isEmpty && image == null;
    final user = ChatMessage(
      id: _uuid.v4(),
      role: 'user',
      content: text.trim().isNotEmpty
          ? text.trim()
          : (whole ? 'Explain this answer in more detail.' : 'Explain this part in more detail.'),
      attachments: atts,
    )..summary = quote.isNotEmpty ? quote : null;
    final reply = ChatMessage(id: _uuid.v4(), role: 'assistant', content: '', streaming: true);
    messages.addAll([user, reply]);
    draft = '';
    quote = '';
    image = null;
    preview = null;
    notifyListeners();
    store.touch(); // the chip under the answer shows the new title
    _sub = Api.I
        .ask(store.id, sent,
            incognito: true,
            aside: true,
            history: history,
            reasoningEffort: store.reasoningEffort,
            attachmentIds: [for (final a in atts) a.id])
        .listen((e) {
      switch (e.type) {
        case 'step':
          reply.steps.add(ChatStep.fromJson(e.data));
        case 'thinking':
          reply.thinkingStarted ??= DateTime.now();
          reply.thinking += e.data['text'] as String;
        case 'delta':
          reply.content += e.data['text'] as String;
        case 'replace':
          reply.content = e.data['text'] as String;
        case 'done':
          reply.content = e.data['content'] as String? ?? reply.content;
          reply.citations = [
            for (final c in (e.data['citations'] as List? ?? const [])) Citation.fromJson(Map<String, dynamic>.from(c))
          ];
          reply.streaming = false;
        case 'error':
          reply.error = e.data['message']?.toString();
      }
      notifyListeners();
    }, onError: (Object err) {
      reply.error = err.toString();
      _end(reply);
    }, onDone: () => _end(reply), cancelOnError: true);
  }

  void _end(ChatMessage reply) {
    reply.streaming = false;
    _sub = null;
    notifyListeners();
    if (threadId != null) unawaited(store.saveSubChats(this));
  }

  void stop() {
    _sub?.cancel();
    for (final m in messages) {
      m.streaming = false;
    }
    _sub = null;
    notifyListeners();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'answer_id': answerId,
        'thread_id': threadId,
        'parent_title': parentTitle,
        'answer': answer,
        'context': context,
        'created_at': createdAt.toIso8601String(),
        'messages': [
          for (final m in messages)
            if (!m.streaming && (m.content.isNotEmpty || m.error == null))
              {
                'id': m.id,
                'role': m.role,
                'content': m.content,
                'summary': m.summary,
                'citations': [for (final c in m.citations) c.toJson()],
                'attachments': [for (final a in m.attachments) a.toJson()],
              },
        ],
      };

  factory SubChat.fromJson(NotebookStore store, Map<String, dynamic> j) {
    final sub = SubChat(store,
        id: j['id'] as String,
        answerId: j['answer_id'] as String,
        threadId: j['thread_id'] as String?,
        parentTitle: j['parent_title'] as String? ?? 'Chat',
        answer: j['answer'] as String? ?? '',
        context: [
          for (final c in (j['context'] as List? ?? const []))
            {'role': (c as Map)['role'].toString(), 'content': c['content'].toString()},
        ],
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? ''));
    for (final m in (j['messages'] as List? ?? const [])) {
      sub.messages.add(ChatMessage.fromJson(Map<String, dynamic>.from(m as Map)));
    }
    return sub;
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
