import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../api/api.dart';
import '../state/study.dart';
import 'rich_content.dart';

/// Keep the lesson mounted and the selected passage anchored while a follow-up is open.
class StudyDesk extends StatefulWidget {
  final Widget child;
  final String? course;
  final int? pageIndex;
  const StudyDesk({required this.child, this.course, this.pageIndex, super.key});
  @override
  State<StudyDesk> createState() => _Desk();
}

class _Discussion extends ChangeNotifier {
  final String passage, quote;
  final List<Json> contextTurns;
  final String? course;
  final String owner;
  String id = const Uuid().v4();
  final turns = <Json>[];
  String draft = '', error = '';
  bool busy = false, closed = false;
  TutorReply? reply;
  String partial = '';
  _Discussion(this.course, this.passage, this.quote, this.contextTurns, this.owner);
  Future<void> persist() async {
    try {
      await Study.put(
        'followup',
        {
          'title': turns.first['content'],
          'quote': quote,
          'turns': turns,
          'passage': TutorReply.excerpt(passage, 23000),
        },
        id: id,
        parent: owner,
        course: course,
      );
    } catch (_) {
      error = 'Follow-up saved in this session only. Check server connectivity.';
    }
  }

  Future<void> ask(String prompt, {bool continuing = false}) async {
    if (busy || prompt.trim().isEmpty) return;
    busy = true;
    error = '';
    final history = [...contextTurns, ...turns];
    if (!continuing) {
      draft = '';
      turns.add({'role': 'user', 'content': prompt.trim()});
    }
    notifyListeners();
    try {
      final selected = TutorReply.excerpt(quote, 16000);
      final background = TutorReply.excerpt(passage, 31800 - selected.runes.length);
      final request = reply = TutorReply();
      final result = await request.send(
        {
          'mode': continuing ? 'continue' : 'ask',
          'course': course,
          'question': prompt.trim(),
          'history': TutorReply.history(history),
          'focus':
              'This is a separate follow-up to the following passage. Answer the current question in context.\n'
              '$background\nSelected part: $selected',
        },
        (text) {
          partial = text;
          if (!closed) notifyListeners();
        },
      );
      if (closed) return;
      if (result['content'].toString().isEmpty) {
        if (!continuing) draft = turns.removeLast()['content'];
      } else {
        final prefix = continuing ? turns.removeLast()['content'] : '';
        turns.add({'role': 'assistant', 'content': '$prefix${result['content']}', 'truncated': result['truncated']});
        await persist();
      }
      if (request.error != null) error = request.error!;
    } catch (e) {
      error = e.toString();
      if (!continuing) draft = turns.removeLast()['content'];
    } finally {
      partial = '';
      reply = null;
      busy = false;
      if (!closed) notifyListeners();
    }
  }

  @override
  void dispose() {
    closed = true;
    reply?.stop();
    super.dispose();
  }
}

class _ThreadScope extends InheritedWidget {
  final int count;
  const _ThreadScope(this.count, {required super.child});
  @override
  bool updateShouldNotify(_ThreadScope oldWidget) => count != oldWidget.count;
}

class _Desk extends State<StudyDesk> {
  final threads = <(String, String), _Discussion>{};
  _Discussion? active;
  bool left = false;
  ScrollPosition? _reading;
  double? _splitAt, _fullAt;

  void close() {
    final pos = _reading;
    final before = _fullAt;
    // Respect any deliberate scrolling of the lesson while discussing it.
    if (pos != null &&
        before != null &&
        _splitAt != null &&
        pos.hasPixels &&
        (_splitAt! - pos.pixels).abs() < 1 &&
        pos.context.notificationContext?.mounted == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && active == null && pos.context.notificationContext?.mounted == true && pos.hasPixels) {
          pos.jumpTo(before.clamp(pos.minScrollExtent, pos.maxScrollExtent));
        }
      });
    }
    setState(_clearPane);
  }

  void _clearPane() {
    active = null;
    _reading = null;
    _fullAt = null;
    _splitAt = null;
  }

  @override
  void didUpdateWidget(StudyDesk oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keep each draft, but leave the pane and scroll anchor on the original question or tab.
    if (oldWidget.pageIndex != widget.pageIndex) _clearPane();
  }

  @override
  void initState() {
    super.initState();
    if (Api.I.configured) load();
  }

  Future<void> load() async {
    try {
      final rows = await Study.fetch('followup', widget.course);
      if (!mounted) return;
      for (final row in rows) {
        if (row['notebook_id'] != widget.course) continue;
        final p = row['payload'];
        final owner = row['parent_id'];
        if (owner is! String || p['turns'] is! List) continue;
        threads.putIfAbsent(
          (owner, p['quote'] as String),
          () => _Discussion(widget.course, p['passage'], p['quote'], [], owner)
            ..id = row['id']
            ..turns.addAll(List<Json>.from(p['turns'])),
        );
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final t in threads.values) {
      t.dispose();
    }
    super.dispose();
  }

  void open(StudyPassage p, String quote, BuildContext anchor, {Offset? at}) {
    final thread = threads.putIfAbsent((
      p.id,
      quote,
    ), () => _Discussion(widget.course, '${p.background}\n${p.text}', quote, [...p.history], p.id));
    if (thread.contextTurns.isEmpty) thread.contextTurns.addAll(p.history);
    if (MediaQuery.sizeOf(context).width < 840) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (c) => Scaffold(body: SafeArea(child: _Pane(thread, () => Navigator.pop(c)))),
        ),
      );
    } else {
      final box = anchor.findRenderObject() as RenderBox?;
      final pos = Scrollable.maybeOf(anchor)?.position;
      final loc = at?.dy ?? box?.localToGlobal(Offset(0, box.size.height)).dy;
      final fraction = box == null || loc == null
          ? 0.0
          : ((loc - box.localToGlobal(Offset.zero).dy) / box.size.height).clamp(0.0, 1.0);
      if (active == null && pos != null && loc != null && box != null) {
        _reading = pos;
        _fullAt = pos.pixels;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || active != thread || !anchor.mounted || !box.attached || !pos.hasPixels) return;
          final delta = box.localToGlobal(Offset(0, box.size.height * fraction)).dy - loc;
          pos.jumpTo((pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent));
          _splitAt = pos.pixels;
        });
      }
      setState(() {
        active = thread;
        left = at != null && at.dx > MediaQuery.sizeOf(context).width / 2;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    textDirection: left ? TextDirection.rtl : TextDirection.ltr,
    children: [
      Expanded(flex: 3, child: _ThreadScope(threads.length, child: widget.child)),
      if (active != null)
        Expanded(
          flex: 2,
          child: Material(
            elevation: 12,
            color: Theme.of(context).colorScheme.surface,
            child: _Pane(active!, close, swap: () => setState(() => left = !left), key: ObjectKey(active)),
          ),
        ),
    ],
  );
}

class StudyPassage extends StatefulWidget {
  final String id, text, background;
  final Iterable<Json> history;
  final bool enabled;
  const StudyPassage(
    this.id,
    this.text, {
    this.background = '',
    this.history = const [],
    this.enabled = true,
    super.key,
  });
  @override
  State<StudyPassage> createState() => _PassageState();
}

class _PassageState extends State<StudyPassage> {
  String selected = '';
  @override
  void didUpdateWidget(StudyPassage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id || !widget.enabled) selected = '';
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return RichContent(data: widget.text);
    context.dependOnInheritedWidgetOfExactType<_ThreadScope>();
    final desk = context.findAncestorStateOfType<_Desk>()!;
    final opened = desk.threads.keys.where((id) => id.$1 == widget.id && id.$2.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectionArea(
          key: ValueKey(widget.id),
          onSelectionChanged: (v) {
            final next = v?.plainText.trim() ?? '';
            if (mounted && next != selected) setState(() => selected = next);
          },
          contextMenuBuilder: (c, state) {
            final quote = selected;
            final at = state.contextMenuAnchors.primaryAnchor;
            return AdaptiveTextSelectionToolbar.buttonItems(
              anchors: state.contextMenuAnchors,
              buttonItems: [
                ContextMenuButtonItem(
                  label: 'Ask about this',
                  onPressed: () {
                    state.hideToolbar();
                    desk.open(widget, quote, context, at: at);
                    if (mounted) setState(() {});
                  },
                ),
                ...state.contextMenuButtonItems,
              ],
            );
          },
          child: PassageSelection(child: RichContent(data: widget.text)),
        ),
        Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: () {
                desk.open(widget, selected, context);
                setState(() {});
              },
              icon: const Icon(Icons.subdirectory_arrow_right, size: 17),
              label: Text(selected.isEmpty ? 'Ask about this' : 'Ask about selection'),
            ),
            for (final k in opened)
              ActionChip(
                label: Text(k.$2.characters.take(36).toString(), maxLines: 1, overflow: TextOverflow.ellipsis),
                onPressed: () => desk.open(widget, k.$2, context),
              ),
          ],
        ),
      ],
    );
  }
}

class _Pane extends StatefulWidget {
  final _Discussion thread;
  final VoidCallback close;
  final VoidCallback? swap;
  const _Pane(this.thread, this.close, {this.swap, super.key});
  @override
  State<_Pane> createState() => _PaneState();
}

class _PaneState extends State<_Pane> {
  late final input = TextEditingController(text: widget.thread.draft);
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    widget.thread.addListener(change);
  }

  void change() {
    final t = widget.thread;
    if (!t.busy && t.draft.isNotEmpty) input.text = t.draft;
    setState(() {});
    if (t.busy && t.partial.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      });
    }
  }

  @override
  void dispose() {
    widget.thread.removeListener(change);
    widget.thread.draft = input.text;
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void send() {
    if (widget.thread.busy || input.text.trim().isEmpty) return;
    final text = input.text;
    input.clear();
    widget.thread.ask(text);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.thread;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.close},
      child: Column(
        children: [
          ListTile(
            leading: IconButton(
              tooltip: 'Back to lesson',
              onPressed: widget.close,
              icon: const Icon(Icons.arrow_back),
            ),
            title: const Text('Ask about this'),
            trailing: widget.swap == null
                ? null
                : IconButton(tooltip: 'Switch sides', onPressed: widget.swap, icon: const Icon(Icons.swap_horiz)),
          ),
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      t.quote.isEmpty ? t.passage : t.quote,
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                for (final row in t.turns)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: row['role'] == 'user'
                        ? Text(row['content'], style: Theme.of(context).textTheme.titleMedium)
                        : SelectionArea(child: RichContent(data: row['content'])),
                  ),
                if (t.partial.isNotEmpty) SelectionArea(child: RichContent(data: t.partial)),
                if (t.turns.lastOrNull?['truncated'] == true && !t.busy)
                  TextButton(
                    onPressed: () {
                      t.draft = input.text;
                      t.ask('Continue where you left off.', continuing: true);
                    },
                    child: const Text('Continue answer'),
                  ),
                if (t.busy) const LinearProgressIndicator(),
                if (t.error.isNotEmpty) Text(t.error),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: TextField(
              autofocus: true,
              controller: input,
              minLines: 1,
              maxLines: 5,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => send(),
              readOnly: t.busy,
              decoration: InputDecoration(
                hintText: 'Ask a follow-up',
                border: const OutlineInputBorder(),
                suffixIcon: t.busy
                    ? IconButton(
                        onPressed: () => t.reply?.stop(),
                        tooltip: 'Stop answering',
                        icon: const Icon(Icons.stop_rounded),
                      )
                    : IconButton(onPressed: send, tooltip: 'Send', icon: const Icon(Icons.arrow_upward)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
