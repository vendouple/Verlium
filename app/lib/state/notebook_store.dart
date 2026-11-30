import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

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

  /// "Ask about this" side chats, by the answer they're about. Not saved: they live while the notebook is open.
  final Map<String, AsideChat> asides = {};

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
      notebook = Notebook.fromJson(r[0]);
      sources = [for (final s in r[1]) Source.fromJson(s)];
      threads = [for (final t in r[2]) ChatThread.fromJson(t)];
      notes = [for (final n in r[3]) Note.fromJson(n)];
      outputs = [for (final o in r[4]) StudioOutput.fromJson(o)];
      error = null;
      if (threads.isNotEmpty) await openThread(threads.first.id, notify: false);
      _loadIndexModels();
      _schedulePoll();
      if (notebook!.summary != null && suggestions.isEmpty) _loadSuggestions();
    } catch (e) {
      error = e.toString();
    }
    loading = false;
    notifyListeners();
  }

  Future<void> _loadIndexModels() async {
    try {
      final r = Map<String, dynamic>.from(await Api.I.get('/settings/index-models'));
      embeddingsModel = r['embeddings'] as String?;
      visionModel = r['vision'] as String?;
      notifyListeners();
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
    incognito = false;
    threadId = tid;
    messages = [for (final m in await Api.I.get('/threads/$tid/messages')) ChatMessage.fromJson(m)];
    if (notify) notifyListeners();
  }

  /// "New chat": the thread is created on the first question (so empty chats don't pile up).
  /// Starting a new chat also makes the server recap the previous one for personalisation.
  void newChat({bool incognito = false}) {
    if (responding) stop();
    this.incognito = incognito;
    threadId = null;
    messages = [];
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
    threads.removeWhere((x) => x.id == t.id);
    if (threadId == t.id) newChat();
    notifyListeners();
    await Api.I.delete('/threads/${t.id}');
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
    messages.removeRange(i, messages.length);
    ask(text, attachments: m.attachments, replaceFrom: m.id);
  }

  // ---- ask -------------------------------------------------------------------
  void ask(String question, {List<ChatAttachment>? attachments, String? replaceFrom}) {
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

  // ---- "ask about this" ----------------------------------------------------------
  /// Opens (or reuses) the side chat about part of an answer: some selected text, or a picture of a region.
  AsideChat openAside(ChatMessage answer, {String quote = '', ChatAttachment? image}) {
    final i = messages.indexOf(answer);
    final question = i > 0 && messages[i - 1].role == 'user' ? messages[i - 1].content : '';
    final a = asides[answer.id] ??= AsideChat(this, answer.id, question, answer.content);
    a.setFocus(quote, image);
    a.open = true;
    notifyListeners();
    return a;
  }

  void closeAside(String answerId) {
    asides[answerId]?.open = false;
    notifyListeners();
  }

  /// Phones: "ask about this" branches the chat at that answer and asks there, in a new chat.
  Future<void> askInBranch(ChatMessage answer, String question, {String quote = '', ChatAttachment? image}) async {
    final i = messages.indexOf(answer);
    if (i > 0 && !incognito && threadId != null) await branchFrom(messages[i - 1]);
    ask(asideQuestion(question, quote, image != null), attachments: image == null ? const [] : [image]);
  }

  Future<ChatAttachment> uploadSnip(Uint8List png) async => ChatAttachment.fromJson(
      Map<String, dynamic>.from(await Api.I.upload('/notebooks/$id/attachments', 'selection.png', png)));

  Future<void> clearChat() async {
    await Api.I.delete('/notebooks/$id/chat');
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
    _poll?.cancel();
    _answer?.cancel();
    _tail?.cancel();
    for (final a in asides.values) {
      a.dispose();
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

/// A small side conversation about part of one answer (desktop: inline under it). Sent as an incognito chat with
/// the original question and answer as history, so the main thread stays as it was.
class AsideChat extends ChangeNotifier {
  final NotebookStore store;
  final String answerId, question, answer;
  AsideChat(this.store, this.answerId, this.question, this.answer);

  bool open = false;
  String quote = '';
  ChatAttachment? image;
  final List<ChatMessage> messages = [];
  StreamSubscription<ChatEvent>? _sub;
  bool get responding => _sub != null;

  void setFocus(String q, ChatAttachment? img) {
    quote = q;
    image = img;
    notifyListeners();
  }

  void ask(String text) {
    if (responding || (text.trim().isEmpty && quote.isEmpty && image == null)) return;
    final history = <Map<String, String>>[
      if (question.isNotEmpty) {'role': 'user', 'content': question},
      {'role': 'assistant', 'content': answer.length > 16000 ? answer.substring(0, 16000) : answer},
      for (final m in messages.where((m) => m.error == null && m.content.isNotEmpty))
        {'role': m.role, 'content': m.content},
    ];
    final sent = asideQuestion(text, quote, image != null);
    final atts = image == null ? const <ChatAttachment>[] : [image!];
    final user = ChatMessage(
      id: _uuid.v4(),
      role: 'user',
      content: text.trim().isEmpty ? 'Explain this part in more detail.' : text.trim(),
      attachments: atts,
    )..summary = quote.isNotEmpty ? quote : null;
    final reply = ChatMessage(id: 'pending', role: 'assistant', content: '', streaming: true);
    messages.addAll([user, reply]);
    quote = '';
    image = null;
    notifyListeners();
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
  }

  void stop() {
    _sub?.cancel();
    for (final m in messages) {
      m.streaming = false;
    }
    _sub = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
