import 'package:flutter/material.dart';

import '../api/models.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'add_sources_dialog.dart';
import 'common.dart';
import 'markdown.dart';

IconData sourceIcon(String kind) => switch (kind) {
      'pdf' => Icons.picture_as_pdf_outlined,
      'youtube' => Icons.smart_display_outlined,
      'url' => Icons.language_rounded,
      'paste' => Icons.content_paste_rounded,
      'audio' => Icons.audio_file_outlined,
      'image' => Icons.image_outlined,
      _ => Icons.description_outlined,
    };

/// Shown wherever embeddings are involved: on embedded sources and the "Matched by meaning" answer step.
const embeddingIcon = Icons.hub_outlined;

/// Re-read a source from scratch (extraction, OCR of scanned pages with the Vision model, embeddings, guide).
Future<void> rereadSource(BuildContext context, NotebookStore store, Source s) async {
  final pdf = s.kind == 'pdf';
  if (!await confirm(
    context,
    title: 'Re-read "${s.title}"?',
    body: 'Verlium reads the source again from the start'
        '${pdf ? ', including scanned pages with your Vision model${store.visionModel != null ? ' (${store.visionModel})' : ''}' : ''}'
        ', then embeds it and rewrites its guide. Use this after switching to a more accurate model. '
        'Citations in older answers may point to slightly different places afterwards.',
    action: 'Re-read',
  )) {
    return;
  }
  await store.retrySource(s);
}

Future<void> reembed(BuildContext context, NotebookStore store, Source s) async {
  try {
    await store.reembedSource(s);
  } catch (e) {
    if (context.mounted) toast(context, '$e', level: 'error');
  }
}

/// Small embedding mark on a source: filled when indexed with the current model, amber when an older one.
class EmbeddingBadge extends StatelessWidget {
  final NotebookStore store;
  final Source source;
  const EmbeddingBadge({super.key, required this.store, required this.source});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final m = source.embedModel;
    final current = store.embeddingsModel;
    if (m == null && current == null) return const SizedBox.shrink();
    final stale = current != null && m != current;
    return Tooltip(
      message: m == null
          ? 'Not embedded: only keyword search finds passages. Redo embeddings to search by meaning.'
          : stale
              ? 'Embedded with $m, not your current model ($current). Its passages are only found by keyword '
                  'search until you redo the embeddings.'
              : 'Embedded with $m: passages are found by meaning as well as keywords.',
      child: Icon(embeddingIcon, size: 14, color: stale ? const Color(0xFFE3A008) : v.iconMuted),
    );
  }
}

/// Sources panel (UI-SPEC §3.2): list with checkboxes, or the source viewer when one is open.
class SourcesPanel extends StatelessWidget {
  final NotebookStore store;
  final bool collapsed;
  final VoidCallback? onToggle;
  final VoidCallback? onAsk; // mobile: switch to the chat tab after asking from a topic chip
  const SourcesPanel({super.key, required this.store, this.collapsed = false, this.onToggle, this.onAsk});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (collapsed) {
      return PanelCard(
        child: Column(children: [
          IconButton(tooltip: 'Expand sources', onPressed: onToggle, icon: const Icon(Icons.view_sidebar_outlined)),
          IconButton(tooltip: 'Add sources', onPressed: () => showAddSources(context, store), icon: const Icon(Icons.add)),
        ]),
      );
    }
    if (store.openSource != null) return PanelCard(child: _SourceViewer(store: store, onAsk: onAsk));

    final all = store.sources;
    final allSelected = all.isNotEmpty && all.every((s) => s.selected);
    return PanelCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        PanelHeader(title: 'Sources', actions: [
          if (onToggle != null)
            IconButton(tooltip: 'Collapse', onPressed: onToggle, icon: Icon(Icons.view_sidebar_outlined, color: v.iconMuted)),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
                backgroundColor: v.tonal, foregroundColor: v.textStrong, minimumSize: const Size.fromHeight(40)),
            onPressed: () => showAddSources(context, store),
            icon: const Icon(Icons.add, size: 20),
            label: const Text('Add sources'),
          ),
        ),
        const SizedBox(height: 8),
        if (all.isEmpty)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(Icons.description_outlined, size: 40, color: v.iconMuted),
                const SizedBox(height: 16),
                Text('Saved sources will appear here',
                    textAlign: TextAlign.center, style: vText(15, 20, weight: FontWeight.w500, color: v.textStrong)),
                const SizedBox(height: 8),
                Text('Add files, websites, or more. Then ask questions or create things based on these sources.',
                    textAlign: TextAlign.center, style: vText(14, 20, color: v.textMuted)),
              ]),
            ),
          )
        else ...[
          SizedBox(
            height: 36,
            child: Row(children: [
              const SizedBox(width: 12),
              Expanded(child: Text('Select all sources', style: vText(14, 20, color: v.textMuted))),
              Checkbox(value: allSelected, onChanged: (b) => store.selectAll(b ?? false)),
            ]),
          ),
          if (store.staleEmbeddings.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 4),
              child: Row(children: [
                const Icon(embeddingIcon, size: 16, color: Color(0xFFE3A008)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${store.staleEmbeddings.length} source${store.staleEmbeddings.length == 1 ? '' : 's'} '
                    'not embedded with ${store.embeddingsModel}',
                    style: vText(12, 16, color: v.textMuted),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    try {
                      await store.reembedAll();
                    } catch (e) {
                      if (context.mounted) toast(context, '$e', level: 'error');
                    }
                  },
                  child: const Text('Redo all'),
                ),
              ]),
            ),
          Expanded(
            child: ListView(children: [for (final s in all) _SourceRow(store: store, source: s)]),
          ),
        ],
      ]),
    );
  }
}

class _SourceRow extends StatefulWidget {
  final NotebookStore store;
  final Source source;
  const _SourceRow({required this.store, required this.source});

  @override
  State<_SourceRow> createState() => _SourceRowState();
}

class _SourceRowState extends State<_SourceRow> {
  // The menu covers the row, which ends the hover; keep the button mounted while it's open or the
  // selection is dropped (PopupMenuButton ignores results once unmounted).
  bool _hover = false, _menuOpen = false;

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final s = widget.source;
    final failed = s.status == 'error';
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: s.status == 'ready' ? () => widget.store.showSource(s.id) : null,
        child: SizedBox(
          height: 36,
          child: Row(children: [
            SizedBox(
              width: 40,
              child: _hover || _menuOpen
                  ? PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      icon: Icon(Icons.more_vert, color: v.iconMuted),
                      onOpened: () => setState(() => _menuOpen = true),
                      onCanceled: () => setState(() => _menuOpen = false),
                      onSelected: (a) async {
                        setState(() => _menuOpen = false);
                        if (a == 'remove') widget.store.removeSource(s);
                        if (a == 'retry') widget.store.retrySource(s);
                        if (a == 'reembed' && context.mounted) reembed(context, widget.store, s);
                        if (a == 'reread' && context.mounted) rereadSource(context, widget.store, s);
                        if (a == 'rename') {
                          final t = await promptText(context, title: 'Rename source', initial: s.title);
                          if (t != null && t.trim().isNotEmpty) widget.store.renameSource(s, t.trim());
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'remove', child: MenuRow(Icons.delete_outline, 'Remove source')),
                        const PopupMenuItem(value: 'rename', child: MenuRow(Icons.edit_outlined, 'Rename source')),
                        if (failed) const PopupMenuItem(value: 'retry', child: MenuRow(Icons.refresh, 'Retry')),
                        if (!failed && widget.store.embeddingsModel != null)
                          const PopupMenuItem(value: 'reembed', child: MenuRow(embeddingIcon, 'Redo embeddings')),
                        if (!failed)
                          const PopupMenuItem(value: 'reread', child: MenuRow(Icons.menu_book_outlined, 'Re-read source')),
                      ],
                    )
                  : Icon(failed ? Icons.error_outline : sourceIcon(s.kind),
                      size: 20, color: failed ? v.error : v.iconMuted),
            ),
            Expanded(
              child: Tooltip(
                message: failed ? (s.error ?? 'Failed') : s.title,
                waitDuration: const Duration(milliseconds: 600),
                child: Text(s.title,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(14, 24, color: v.textStrong)),
              ),
            ),
            if (s.status == 'ready') ...[
              const SizedBox(width: 4),
              EmbeddingBadge(store: widget.store, source: s),
            ],
            SizedBox(
              width: 40,
              child: s.busy
                  ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                  : Checkbox(value: s.selected && !failed, onChanged: failed ? null : (b) => widget.store.toggleSource(s, b ?? false)),
            ),
          ]),
        ),
      ),
    );
  }
}

class _SourceViewer extends StatefulWidget {
  final NotebookStore store;
  final VoidCallback? onAsk;
  const _SourceViewer({required this.store, this.onAsk});

  @override
  State<_SourceViewer> createState() => _SourceViewerState();
}

class _SourceViewerState extends State<_SourceViewer> {
  bool _guideOpen = true;
  final _hlKey = GlobalKey();

  @override
  void didUpdateWidget(covariant _SourceViewer old) {
    super.didUpdateWidget(old);
    _scrollToHighlight();
  }

  @override
  void initState() {
    super.initState();
    _scrollToHighlight();
  }

  void _scrollToHighlight() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _hlKey.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, alignment: .2, duration: const Duration(milliseconds: 300));
    });
  }

  bool _loadingFull = false;

  Future<void> _loadFull() async {
    setState(() => _loadingFull = true);
    try {
      await widget.store.loadFullSource();
    } catch (e) {
      if (mounted) toast(context, 'Could not load the text: $e', level: 'error');
    }
    if (mounted) setState(() => _loadingFull = false);
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final s = widget.store.openSource!;
    final text = s.content;
    // Highlight offsets are in the whole text; only a window around them may be loaded.
    final hl = widget.store.highlight;
    final start = hl == null ? null : hl.start - s.contentOffset;
    final end = hl == null ? null : hl.end - s.contentOffset;
    final partial = text != null && s.contentLength != null && text.length < s.contentLength!;
    final fullButton = Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: _loadingFull ? null : _loadFull,
        icon: _loadingFull
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.article_outlined, size: 18),
        label: Text(text == null ? 'Show the full text' : 'Show all of the text'),
      ),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PanelHeader(
        title: 'Sources',
        leading: IconButton(onPressed: widget.store.closeSource, icon: const Icon(Icons.arrow_back)),
      ),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(s.title, style: vText(22, 30, color: v.textTitle)),
            const SizedBox(height: 4),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
              EmbeddingBadge(store: widget.store, source: s),
              Text(
                s.embedModel == null ? 'Keyword search only' : 'Embedded with ${s.embedModel}',
                style: vText(12, 16, color: v.textMuted),
              ),
              if (widget.store.embeddingsModel != null)
                TextButton(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: s.busy ? null : () => reembed(context, widget.store, s),
                  child: const Text('Redo embeddings'),
                ),
              TextButton(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: s.busy ? null : () => rereadSource(context, widget.store, s),
                child: const Text('Re-read'),
              ),
            ]),
            const SizedBox(height: 12),
            if (s.summary != null)
              Container(
                decoration: BoxDecoration(color: v.sourceGuide, borderRadius: BorderRadius.circular(16)),
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  InkWell(
                    onTap: () => setState(() => _guideOpen = !_guideOpen),
                    child: Row(children: [
                      const Icon(Icons.auto_awesome, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Text('Source guide', style: vText(14, 20, weight: FontWeight.w500))),
                      Icon(_guideOpen ? Icons.expand_less : Icons.expand_more),
                    ]),
                  ),
                  if (_guideOpen) ...[
                    const SizedBox(height: 8),
                    VMarkdown(data: s.summary!, fontSize: 14, lineHeight: 22),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final t in s.keyTopics)
                        ActionChip(
                          label: Text(t, style: vText(13, 18)),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                          onPressed: () {
                            widget.store.ask('Discuss what these sources say about $t');
                            widget.onAsk?.call();
                          },
                        ),
                    ]),
                  ],
                ]),
              )
            else if (text == null)
              Text('No guide for this source yet.', style: vText(14, 20, color: v.textMuted)),
            const SizedBox(height: 16),
            // The text itself only loads when asked for, or around a cited passage (1.3.0).
            if (text == null)
              fullButton
            else ...[
              if (hl != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(partial ? 'The cited passage, with the text around it' : 'The cited passage',
                      style: vText(12, 16, weight: FontWeight.w500, color: v.textMuted)),
                ),
              if (start != null && end != null && start >= 0 && end <= text.length && start <= end)
                SelectableText.rich(TextSpan(style: vText(14, 24, color: v.text), children: [
                  TextSpan(text: '${s.contentOffset > 0 ? '… ' : ''}${text.substring(0, start)}'),
                  WidgetSpan(child: SizedBox(key: _hlKey, width: 0, height: 0)),
                  TextSpan(
                    text: text.substring(start, end),
                    style: TextStyle(backgroundColor: v.primary.withValues(alpha: .35), color: v.textTitle),
                  ),
                  TextSpan(text: '${text.substring(end)}${partial ? ' …' : ''}'),
                ]))
              else
                SelectableText(text, style: vText(14, 24, color: v.text)),
              if (partial) ...[const SizedBox(height: 8), fullButton],
            ],
          ]),
        ),
      ),
    ]);
  }
}
