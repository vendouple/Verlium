import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/models.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'activity_glyphs.dart';
import 'common.dart';
import 'notice_host.dart';
import 'rich_content.dart';

// "Ask about" sub chats (2.1.0). Asking about an answer (or a part of it) opens a chat of its own that knows the
// conversation it came from, like a sub-agent of the main chat: on phones it opens as a new chat page; on desktop
// it opens beside the chat (and can take the whole chat column). Each answer lists its sub chats under it.

/// Phones: opens [sub] as its own page. Back returns to the main chat; the sub chat stays under its answer.
Future<void> openSubChatPage(BuildContext context, NotebookStore store, SubChat sub) async {
  if (store.activeSubChat != sub) store.openSubChat(sub);
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SubChatPage(store: store, sub: sub)));
  if (store.activeSubChat == sub) store.closeSubChat();
}

class SubChatPage extends StatelessWidget {
  final NotebookStore store;
  final SubChat sub;
  const SubChatPage({super.key, required this.store, required this.sub});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.v.bg,
      body: SafeArea(
        child: SubChatView(
          store: store,
          sub: sub,
          page: true,
          onClose: () => Navigator.of(context).maybePop(),
          onCitation: (c) {
            Navigator.of(context).maybePop();
            store.showSource(c.sourceId, start: c.charStart, end: c.charEnd);
          },
        ),
      ),
    );
  }
}

/// A sub chat: where it came from, what was asked in it, and a box to ask more.
class SubChatView extends StatefulWidget {
  final NotebookStore store;
  final SubChat sub;
  final VoidCallback onClose;
  final bool page; // phones: a full page with a back arrow
  final bool expanded; // desktop: filling the chat column instead of sitting beside it
  final VoidCallback? onToggleExpand;
  final void Function(Citation c)? onCitation;
  const SubChatView({
    super.key,
    required this.store,
    required this.sub,
    required this.onClose,
    this.page = false,
    this.expanded = false,
    this.onToggleExpand,
    this.onCitation,
  });

  @override
  State<SubChatView> createState() => _SubChatViewState();
}

class _SubChatViewState extends State<SubChatView> {
  late final _input = TextEditingController(text: sub.draft);
  final _focus = FocusNode();
  final _scroll = ScrollController();
  bool _stick = true;
  int _lastLen = 0;

  SubChat get sub => widget.sub;

  @override
  void initState() {
    super.initState();
    sub.addListener(_follow);
    if (widget.page) widget.store.addListener(_checkPage);
    _scroll.addListener(() {
      if (_scroll.hasClients) _stick = _scroll.position.maxScrollExtent - _scroll.offset < 80;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      if (sub.messages.isEmpty || sub.quote.isNotEmpty || sub.image != null) _focus.requestFocus();
    });
  }

  // A delete from another device can also close a discussion while this route is open.
  void _checkPage() {
    if (widget.store.activeSubChat != sub && ModalRoute.isCurrentOf(context) == true) widget.onClose();
  }

  @override
  void didUpdateWidget(SubChatView old) {
    super.didUpdateWidget(old);
    if (old.sub != sub) {
      old.sub.removeListener(_follow);
      sub.addListener(_follow);
      _input.text = sub.draft;
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    if (widget.page) widget.store.removeListener(_checkPage);
    sub.removeListener(_follow);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the newest text in view while it streams in, unless you've scrolled up to read.
  void _follow() {
    final len = sub.messages.fold<int>(0, (a, m) => a + m.content.length + 1);
    if (len == _lastLen) return;
    _lastLen = len;
    if (!_stick) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _send() {
    if (sub.responding) return;
    sub.ask(_input.text);
    _input.clear();
    _stick = true;
  }

  Future<void> _delete() async {
    final ok = await confirm(context,
        title: 'Delete this sub chat?', body: 'What was asked in it is deleted. The main chat stays as it is.', action: 'Delete');
    if (!ok || !mounted) return;
    await widget.store.deleteSubChat(sub);
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return ListenableBuilder(
      listenable: sub,
      builder: (context, _) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onClose},
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _header(context),
          Divider(height: 1, color: v.divider),
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(widget.page ? 16 : 20, 16, widget.page ? 16 : 20, 16),
              children: [
                _FromCard(sub: sub, onTap: widget.onClose),
                if (sub.messages.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      'Ask anything about this answer. It knows the chat it came from; what you ask here stays out '
                      'of the main chat.',
                      style: vText(14, 20, color: v.textMuted),
                    ),
                  ),
                for (final m in sub.messages)
                  m.role == 'user'
                      ? _UserTurn(message: m)
                      : _ReplyTurn(message: m, onCitation: widget.onCitation),
              ],
            ),
          ),
          _composer(context),
        ]),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final v = context.v;
    return SizedBox(
      height: widget.page ? 60 : 52,
      child: Row(children: [
        const SizedBox(width: 4),
        IconButton(
          tooltip: widget.page ? 'Back to the chat' : 'Close (Esc)',
          onPressed: widget.onClose,
          icon: Icon(widget.page ? Icons.arrow_back_rounded : Icons.close_rounded, color: v.iconMuted),
        ),
        const SizedBox(width: 4),
        Icon(Icons.subdirectory_arrow_right_rounded, size: 18, color: v.link),
        const SizedBox(width: 8),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(sub.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: vText(widget.page ? 17 : 15, 22, weight: FontWeight.w500, color: v.textStrong)),
            Text('Sub chat · from ${sub.parentTitle}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(12, 16, color: v.textMuted)),
          ]),
        ),
        if (widget.onToggleExpand != null)
          IconButton(
            tooltip: widget.expanded ? 'Show beside the chat' : 'Fill the chat column',
            onPressed: widget.onToggleExpand,
            icon: Icon(widget.expanded ? Icons.vertical_split_outlined : Icons.open_in_full_rounded,
                size: 20, color: v.iconMuted),
          ),
        if (sub.messages.isNotEmpty || sub.hasDraft)
          IconButton(
            tooltip: 'Delete this sub chat',
            onPressed: _delete,
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: v.iconMuted),
          ),
        const SizedBox(width: 4),
      ]),
    );
  }

  Widget _composer(BuildContext context) {
    final v = context.v;
    final hasFocus = sub.quote.isNotEmpty || sub.image != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(widget.page ? 8 : 12, 4, widget.page ? 8 : 12, widget.page ? 8 : 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 6, 6),
        decoration: BoxDecoration(
          color: v.tonal,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: v.outline),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (hasFocus)
            Padding(
              padding: const EdgeInsets.only(bottom: 6, top: 2),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: FocusQuote(quote: sub.quote, preview: sub.preview, image: sub.image)),
                IconButton(
                  tooltip: 'Ask about the whole answer instead',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  onPressed: sub.clearFocus,
                  icon: Icon(Icons.close_rounded, color: v.iconMuted),
                ),
              ]),
            ),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
              child: CallbackShortcuts(
                bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send},
                child: TextField(
                  controller: _input,
                  onChanged: (text) => sub.draft = text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  style: vText(widget.page ? 17 : 15, 22, color: v.textStrong),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    hintText: sub.messages.isEmpty
                        ? (hasFocus ? 'What do you want to know about it?' : 'Ask about this answer')
                        : 'Ask a follow-up',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 40,
              height: 40,
              child: IconButton.filled(
                tooltip: sub.responding ? 'Stop' : 'Send',
                style: IconButton.styleFrom(backgroundColor: v.primary, foregroundColor: Colors.white),
                onPressed: sub.responding ? sub.stop : _send,
                icon: Icon(sub.responding ? Icons.stop_rounded : Icons.arrow_upward_rounded, size: 20),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// The answer the sub chat is about, as a short card at the top (tap to see more of it).
class _FromCard extends StatefulWidget {
  final SubChat sub;
  final VoidCallback onTap;
  const _FromCard({required this.sub, required this.onTap});

  @override
  State<_FromCard> createState() => _FromCardState();
}

class _FromCardState extends State<_FromCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final plain = widget.sub.answer
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' [code] ')
        .replaceAll(RegExp(r'\[\d+\]'), '')
        .replaceAll(RegExp(r'[#*_`>$|]'), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return Material(
      color: v.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: v.outline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.forum_outlined, size: 16, color: v.iconMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text('About this answer in ${widget.sub.parentTitle}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(12, 16, weight: FontWeight.w500, color: v.textMuted)),
              ),
              Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: v.iconMuted),
            ]),
            const SizedBox(height: 6),
            Text(_open ? plain : plain.replaceAll(RegExp(r'\n\s*'), '\n'),
                maxLines: _open ? 40 : 3, overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.text)),
          ]),
        ),
      ),
    );
  }
}

class _UserTurn extends StatelessWidget {
  final ChatMessage message;
  const _UserTurn({required this.message});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final m = message;
    return Padding(
      padding: const EdgeInsets.only(top: 20, left: 40),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (m.summary != null)
          Padding(padding: const EdgeInsets.only(bottom: 6), child: FocusQuote(quote: m.summary!)),
        if (m.attachments.isNotEmpty && m.summary == null)
          Padding(padding: const EdgeInsets.only(bottom: 6), child: FocusQuote(image: m.attachments.first)),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(color: v.tonal, borderRadius: BorderRadius.circular(22)),
          child: SelectableText(m.content, style: vText(15, 22, color: v.textStrong)),
        ),
      ]),
    );
  }
}

class _ReplyTurn extends StatelessWidget {
  final ChatMessage message;
  final void Function(Citation c)? onCitation;
  const _ReplyTurn({required this.message, this.onCitation});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final m = message;
    if (m.content.isEmpty && m.streaming) {
      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Row(children: [
          ActivityGlyph(m.thinking.isNotEmpty ? Doing.thinking : Doing.reading, size: 18, color: v.link),
          const SizedBox(width: 8),
          Expanded(
            child: Text(m.thinking.isNotEmpty ? 'Thinking…' : 'Reading the chat and your sources…',
                style: vText(14, 20, color: v.textMuted)),
          ),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (m.content.isNotEmpty)
          SelectionArea(
            child: RichContent(data: m.content, citations: m.citations, onCitation: onCitation, fontSize: 15, lineHeight: 24),
          ),
        if (m.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(m.error!, style: vText(13, 18, color: v.error)),
          ),
        if (!m.streaming && m.content.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: IconButton(
              tooltip: 'Copy',
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              color: v.iconMuted,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: m.content.replaceAll(RegExp(r'\[\d+\]'), '')));
                toast(context, 'Copied');
              },
              icon: const Icon(Icons.copy_rounded),
            ),
          ),
      ]),
    );
  }
}

/// The selected text (as a quote) or the picture of the selected area.
class FocusQuote extends StatelessWidget {
  final String quote;
  final Uint8List? preview;
  final ChatAttachment? image;
  const FocusQuote({super.key, this.quote = '', this.preview, this.image});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (quote.isEmpty && preview == null && image == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(border: Border(left: BorderSide(color: v.primary, width: 3))),
      child: quote.isNotEmpty
          ? Text(quote, maxLines: 4, overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.textMuted))
          : preview != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: Align(alignment: Alignment.centerLeft, child: Image.memory(preview!, fit: BoxFit.contain)),
                )
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.image_outlined, size: 16, color: v.iconMuted),
                  const SizedBox(width: 6),
                  Text('The selected area', style: vText(14, 20, color: v.textMuted)),
                ]),
    );
  }
}

/// Under an answer: its sub chats, to open again.
class SubChatChips extends StatelessWidget {
  final NotebookStore store;
  final String answerId;
  final void Function(SubChat sub) onOpen;
  const SubChatChips({super.key, required this.store, required this.answerId, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final subs = [
      for (final s in store.subChatsFor(answerId))
        if (s.messages.isNotEmpty || s.hasDraft) s,
    ];
    if (subs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in subs)
          ListenableBuilder(
            listenable: s,
            builder: (context, _) {
              final active = store.activeSubChat == s && !isPhone(context);
              return Material(
                color: active ? v.primaryTonal : v.tonal,
                shape: StadiumBorder(side: BorderSide(color: active ? v.primary : v.outline)),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onOpen(s),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 14, 6),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.subdirectory_arrow_right_rounded, size: 16, color: active ? v.onPrimaryTonal : v.link),
                      const SizedBox(width: 6),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: Text(s.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: vText(13, 18, color: active ? v.onPrimaryTonal : v.textStrong)),
                        ),
                      ),
                      if (s.responding) ...[
                        const SizedBox(width: 8),
                        SizedBox.square(
                          dimension: 12,
                          child: CircularProgressIndicator(strokeWidth: 2, color: active ? v.onPrimaryTonal : v.link),
                        ),
                      ] else if (s.messages.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text('${s.messages.where((m) => m.role == 'user').length}',
                            style: vText(12, 16, color: active ? v.onPrimaryTonal : v.textMuted)),
                      ],
                    ]),
                  ),
                ),
              );
            },
          ),
      ]),
    );
  }
}
