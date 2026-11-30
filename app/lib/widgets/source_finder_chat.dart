import 'package:flutter/material.dart';

import '../api/api.dart';
import '../screens/models_screen.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'common.dart';

/// Add sources → Find on the web (2.0.0): chat with the AI about what you want ("lecture notes on eigenvalues",
/// then "only videos", "something more advanced"). Each answer brings source cards; tick the ones you want across
/// the whole chat and add them all at the end.
class SourceFinderChat extends StatefulWidget {
  final NotebookStore store;
  final VoidCallback onAdded;
  const SourceFinderChat({super.key, required this.store, required this.onAdded});

  @override
  State<SourceFinderChat> createState() => _SourceFinderChatState();
}

class _Turn {
  final bool user;
  String text;
  List<String> queries = [];
  List<Map<String, dynamic>> sources = [];
  bool loading;
  String? error;
  _Turn.user(this.text) : user = true, loading = false;
  _Turn.answer() : user = false, text = '', loading = true;
}

class _SourceFinderChatState extends State<SourceFinderChat> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  final _picked = <String>{};
  bool? _configured; // null while loading
  bool _adding = false;

  bool get _busy => _turns.isNotEmpty && _turns.last.loading;

  @override
  void initState() {
    super.initState();
    _checkSetup();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _checkSetup() async {
    try {
      final c = Map<String, dynamic>.from(await Api.I.get('/settings/source-finder'));
      if (mounted) setState(() => _configured = c['configured'] == true);
    } catch (_) {
      if (mounted) setState(() => _configured = false);
    }
  }

  Future<void> _openSetup() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen()));
    _checkSetup();
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) {
      _scroll.animateTo(_scroll.position.maxScrollExtent, duration: VMotion.medium, curve: VMotion.effects);
    }
  });

  Future<void> _send([String? text]) async {
    final q = (text ?? _input.text).trim();
    if (q.isEmpty || _busy) return;
    final history = [
      for (final t in _turns)
        if (!t.loading && t.error == null) {'role': t.user ? 'user' : 'assistant', 'content': t.text},
    ];
    final shown = [
      for (final t in _turns)
        for (final s in t.sources) s['url'] as String,
    ];
    final answer = _Turn.answer();
    setState(() {
      _turns.addAll([_Turn.user(q), answer]);
      _input.clear();
    });
    _toBottom();
    try {
      final r = Map<String, dynamic>.from(
        await Api.I.post('/notebooks/${widget.store.id}/sources/discover', {
          'query': q,
          'history': history,
          'exclude': shown,
        }),
      );
      answer.sources = [for (final x in r['sources'] as List? ?? const []) Map<String, dynamic>.from(x)];
      answer.queries = [for (final x in r['queries'] as List? ?? const []) x.toString()];
      answer.text =
          (r['reply'] as String?) ??
          (answer.sources.isEmpty ? 'Nothing worth adding came up. Try other words.' : 'Here is what I found.');
    } catch (e) {
      answer.error = e.toString();
    }
    if (!mounted) return;
    setState(() => answer.loading = false);
    _toBottom();
  }

  Future<void> _add() async {
    setState(() => _adding = true);
    try {
      await widget.store.addLinks(_picked.toList());
      widget.onAdded();
    } catch (e) {
      if (mounted) {
        setState(() => _adding = false);
        toast(context, "Couldn't add them: $e", level: 'error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (_configured == null) return const Center(child: CircularProgressIndicator());
    if (_configured == false) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExpressiveBadge(icon: Icons.travel_explore_rounded, color: v.blue, size: 64),
              const SizedBox(height: 16),
              Text('Set up web search first', style: vDisplay(20, 26, color: v.textTitle)),
              const SizedBox(height: 8),
              Text(
                'Finding sources uses a search MCP server (Firecrawl, Tavily or your own). Add it once in '
                'Models & providers; it is saved on your server for every device.',
                textAlign: TextAlign.center,
                style: vText(14, 20, color: v.textMuted),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _openSetup,
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('Open Models & providers'),
              ),
            ],
          ),
        ),
      );
    }
    final topic = widget.store.notebook?.title ?? 'this topic';
    return Column(
      children: [
        Expanded(
          child: _turns.isEmpty
              ? _Empty(topic: topic, onPick: _send)
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  itemCount: _turns.length,
                  itemBuilder: (c, i) {
                    final t = _turns[i];
                    if (t.user) return _UserBubble(t.text);
                    return _Answer(
                      turn: t,
                      picked: _picked,
                      onToggle: (url) => setState(() => _picked.contains(url) ? _picked.remove(url) : _picked.add(url)),
                    );
                  },
                ),
        ),
        AnimatedSize(
          duration: VMotion.medium,
          curve: VMotion.effects,
          child: _picked.isEmpty
              ? const SizedBox(width: double.infinity)
              : Container(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  decoration: BoxDecoration(color: v.sourceGuide, borderRadius: BorderRadius.circular(999)),
                  child: Row(
                    children: [
                      Icon(Icons.check_circle_rounded, color: v.link, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${_picked.length} selected',
                          style: vText(14, 20, weight: FontWeight.w600, color: v.textStrong),
                        ),
                      ),
                      TextButton(onPressed: _adding ? null : () => setState(_picked.clear), child: const Text('Clear')),
                      FilledButton.icon(
                        onPressed: _adding ? null : _add,
                        icon: _adding
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.add_rounded, size: 18),
                        label: Text('Add ${_picked.length} source${_picked.length == 1 ? '' : 's'}'),
                      ),
                    ],
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 4, 6, 4),
            decoration: BoxDecoration(
              color: v.panel,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: v.cardBorder),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    autofocus: true,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    style: vText(15, 22, color: v.textStrong),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintText: _turns.isEmpty
                          ? 'What do you want sources about?'
                          : 'Narrow it down, or ask for something else',
                    ),
                  ),
                ),
                IconButton.filled(
                  tooltip: 'Search',
                  onPressed: _busy ? null : _send,
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Empty extends StatelessWidget {
  final String topic;
  final void Function(String) onPick;
  const _Empty({required this.topic, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final ideas = [
      'Lecture notes that explain $topic',
      'Videos that teach $topic step by step',
      'Practice problems on $topic with worked solutions',
    ];
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Center(
          child: ExpressiveBadge(icon: Icons.travel_explore_rounded, color: v.blue, size: 64),
        ),
        const SizedBox(height: 16),
        Text(
          'Tell me what you need',
          textAlign: TextAlign.center,
          style: vDisplay(22, 28, color: v.textTitle),
        ),
        const SizedBox(height: 8),
        Text(
          'Describe it like you would to a friend. I search the web and show sources you can tick; keep chatting to '
          'narrow it down, then add the ones you want.',
          textAlign: TextAlign.center,
          style: vText(14, 20, color: v.textMuted),
        ),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final i in ideas)
              ActionChip(
                avatar: Icon(Icons.auto_awesome_rounded, size: 16, color: v.link),
                label: Text(i),
                onPressed: () => onPick(i),
              ),
          ],
        ),
      ],
    );
  }
}

class _UserBubble extends StatelessWidget {
  final String text;
  const _UserBubble(this.text);

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(left: 48, bottom: 12, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: v.sourceGuide,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
            bottomLeft: Radius.circular(24),
            bottomRight: Radius.circular(6),
          ),
        ),
        child: Text(text, style: vText(15, 22, color: v.textStrong)),
      ),
    );
  }
}

const _kindIcons = {
  'video': Icons.smart_display_outlined,
  'paper': Icons.science_outlined,
  'docs': Icons.description_outlined,
  'book': Icons.menu_book_outlined,
  'course': Icons.school_outlined,
  'article': Icons.article_outlined,
};

class _Answer extends StatelessWidget {
  final _Turn turn;
  final Set<String> picked;
  final void Function(String url) onToggle;
  const _Answer({required this.turn, required this.picked, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (turn.loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 12),
            Text('Searching the web and picking the best…', style: vText(14, 20, color: v.textMuted)),
          ],
        ),
      );
    }
    if (turn.error != null) return ErrorBox(message: turn.error!);
    final all = turn.sources.isNotEmpty && turn.sources.every((s) => picked.contains(s['url']));
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(turn.text, style: vText(15, 22, color: v.text)),
          if (turn.queries.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final q in turn.queries)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: v.greyFill, borderRadius: BorderRadius.circular(8)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.search_rounded, size: 13, color: v.textMuted),
                        const SizedBox(width: 4),
                        Text(q, style: vText(12, 16, color: v.textMuted)),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          for (final s in turn.sources)
            _SourceCard(source: s, picked: picked.contains(s['url']), onTap: () => onToggle(s['url'] as String)),
          if (turn.sources.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  for (final s in turn.sources) {
                    final u = s['url'] as String;
                    if (all == picked.contains(u)) onToggle(u);
                  }
                },
                icon: Icon(all ? Icons.remove_done_rounded : Icons.done_all_rounded, size: 18),
                label: Text(all ? 'Unselect these' : 'Select all ${turn.sources.length}'),
              ),
            ),
        ],
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  final Map<String, dynamic> source;
  final bool picked;
  final VoidCallback onTap;
  const _SourceCard({required this.source, required this.picked, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final url = source['url'] as String? ?? '';
    final why = (source['why'] ?? '').toString();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PressSquish(
        scale: .98,
        child: Material(
          color: picked ? Color.alphaBlend(v.primary.withValues(alpha: .12), v.card) : v.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(picked ? 24 : 18),
            side: BorderSide(color: picked ? v.primary.withValues(alpha: .6) : v.cardBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(_kindIcons[source['kind']] ?? Icons.public_rounded, color: v.iconMuted, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          source['title']?.toString() ?? url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: vText(15, 20, weight: FontWeight.w600, color: v.textStrong),
                        ),
                        Text(Uri.tryParse(url)?.host ?? url, style: vText(12, 16, color: v.link)),
                        if (why.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(why, style: vText(13, 18, color: v.textMuted)),
                        ],
                      ],
                    ),
                  ),
                  Checkbox(value: picked, onChanged: (_) => onTap()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
