import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/api.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'common.dart';

const supportedExt = ['pdf', 'txt', 'md', 'markdown', 'csv', 'json'];

Future<void> showAddSources(BuildContext context, NotebookStore store) =>
    showDialog(context: context, builder: (_) => AddSourcesDialog(store: store));

/// Add sources dialog (UI-SPEC §3.3): 700 wide, pills, drop zone, Websites and Copied text sub-views.
class AddSourcesDialog extends StatefulWidget {
  final NotebookStore store;
  const AddSourcesDialog({super.key, required this.store});

  @override
  State<AddSourcesDialog> createState() => _AddSourcesDialogState();
}

enum _View { main, links, text, find }

class _AddSourcesDialogState extends State<AddSourcesDialog> {
  _View _view = _View.main;
  bool _drag = false, _busy = false;
  final _links = TextEditingController();
  final _text = TextEditingController();
  String? _error;

  // ---- find on the web (1.3.0): a search MCP server (Firecrawl, Tavily or your own) + the cheap model
  final _topic = TextEditingController();
  final _key = TextEditingController();
  final _url = TextEditingController();
  Map<String, dynamic>? _finder; // saved settings; null until loaded
  bool _editFinder = false;
  String _provider = 'firecrawl';
  List<Map<String, dynamic>> _found = [];
  final Set<String> _picked = {};

  Future<void> _openFind() async {
    setState(() {
      _view = _View.find;
      _error = null;
    });
    try {
      final c = Map<String, dynamic>.from(await Api.I.get('/settings/source-finder'));
      setState(() {
        _finder = c;
        _provider = (c['provider'] as String?) ?? 'firecrawl';
        _url.text = (c['url'] as String?) ?? '';
        _editFinder = c['configured'] != true;
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _saveFinder() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = Map<String, dynamic>.from(await Api.I.put('/settings/source-finder', {
        'provider': _provider,
        if (_key.text.trim().isNotEmpty) 'api_key': _key.text.trim(),
        'url': _url.text.trim(),
      }));
      _key.clear();
      setState(() {
        _finder = c;
        _editFinder = c['configured'] != true;
        if (_editFinder) _error = _provider == 'custom' ? 'Enter the server URL.' : 'Enter your API key.';
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _search() async {
    if (_topic.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _found = [];
      _picked.clear();
    });
    try {
      final r = Map<String, dynamic>.from(
          await Api.I.post('/notebooks/${widget.store.id}/sources/discover', {'query': _topic.text.trim()}));
      final found = [for (final x in r['sources'] as List) Map<String, dynamic>.from(x)];
      setState(() {
        _found = found;
        _picked.addAll(found.map((f) => f['url'] as String));
        if (found.isEmpty) _error = 'Nothing worth adding came up. Try other words.';
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _findView(VTokens v) {
    final f = _finder;
    if (f == null) return const SizedBox(height: 4);
    if (_editFinder) {
      final custom = _provider == 'custom';
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Verlium searches the web through a search MCP server, and your Vision model picks the results '
            'worth adding. Pick a provider and add its API key.',
            style: vText(14, 20, color: v.textMuted)),
        const SizedBox(height: 16),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'firecrawl', label: Text('Firecrawl')),
            ButtonSegment(value: 'tavily', label: Text('Tavily')),
            ButtonSegment(value: 'custom', label: Text('Custom MCP')),
          ],
          selected: {_provider},
          onSelectionChanged: (x) => setState(() => _provider = x.first),
        ),
        const SizedBox(height: 16),
        if (custom) ...[
          TextField(
            controller: _url,
            decoration: const InputDecoration(
                labelText: 'MCP server URL (Streamable HTTP)', hintText: 'https://example.com/mcp'),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _key,
          obscureText: true,
          decoration: InputDecoration(
            labelText: custom ? 'Bearer token (optional)' : 'API key',
            hintText: f['provider'] == _provider && f['key_hint'] != null ? 'Saved: ${f['key_hint']}' : null,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          switch (_provider) {
            'firecrawl' => "Uses Firecrawl's hosted MCP server. Get a key at firecrawl.dev.",
            'tavily' => "Uses Tavily's hosted MCP server. Get a key at tavily.com.",
            _ => 'Any MCP server with a search tool (its name should contain "search").',
          },
          style: vText(12, 16, color: v.textMuted),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(onPressed: _busy ? null : _saveFinder, child: const Text('Save')),
        ),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: TextField(
            controller: _topic,
            autofocus: true,
            onSubmitted: (_) => _busy ? null : _search(),
            decoration: const InputDecoration(hintText: 'What do you want sources about?'),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _search, child: const Text('Search')),
        IconButton(
          tooltip: 'Search provider',
          onPressed: () => setState(() => _editFinder = true),
          icon: Icon(Icons.settings_outlined, color: v.iconMuted),
        ),
      ]),
      if (_found.isNotEmpty) ...[
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ListView(shrinkWrap: true, children: [
            for (final r in _found)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _picked.contains(r['url']),
                onChanged: (b) => setState(() => b == true ? _picked.add(r['url']) : _picked.remove(r['url'])),
                title: Text(r['title'] ?? r['url'], style: vText(15, 20, weight: FontWeight.w500, color: v.textStrong)),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(Uri.tryParse(r['url'] ?? '')?.host ?? '', style: vText(12, 16, color: v.link)),
                  if ((r['why'] ?? '').toString().isNotEmpty)
                    Text(r['why'], style: vText(13, 18, color: v.textMuted)),
                ]),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _busy || _picked.isEmpty ? null : () => _run(() => widget.store.addLinks(_picked.toList())),
            child: Text('Add ${_picked.length} source${_picked.length == 1 ? '' : 's'}'),
          ),
        ),
      ],
    ]);
  }

  Future<void> _run(Future<void> Function() fn) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: supportedExt);
    if (files.isEmpty) return;
    await _run(() async {
      for (final f in files) {
        await widget.store.uploadFile(f.name, await f.readAsBytes());
      }
    });
  }

  Future<void> _dropped(DropDoneDetails d) async {
    await _run(() async {
      for (final f in d.files) {
        final ext = f.name.split('.').last.toLowerCase();
        if (!supportedExt.contains(ext)) throw Exception('Unsupported file type: .$ext');
        await widget.store.uploadFile(f.name, await f.readAsBytes());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              if (_view != _View.main)
                IconButton(onPressed: () => setState(() => _view = _View.main), icon: const Icon(Icons.arrow_back)),
              Expanded(
                child: _view == _View.main
                    ? Text.rich(TextSpan(children: [
                        const TextSpan(text: 'Create Audio and Video Overviews from\n'),
                        TextSpan(text: 'your documents', style: TextStyle(color: v.link)),
                      ]), style: vText(24, 32, color: v.textTitle))
                    : Text(
                        switch (_view) {
                          _View.links => 'Website and YouTube URLs',
                          _View.find => 'Find sources on the web',
                          _ => 'Paste copied text',
                        },
                        style: vText(20, 24, weight: FontWeight.w500, color: v.textTitle)),
              ),
              IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
            ]),
            const SizedBox(height: 20),
            if (_view == _View.main) ...[
              DropTarget(
                onDragEntered: (_) => setState(() => _drag = true),
                onDragExited: (_) => setState(() => _drag = false),
                onDragDone: (d) {
                  setState(() => _drag = false);
                  _dropped(d);
                },
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: _busy ? null : _pickFiles,
                  child: Container(
                    height: 200,
                    decoration: BoxDecoration(
                      color: _drag ? const Color(0x14C3CAFF) : null,
                      border: Border.all(color: v.outline, width: 1.5),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.upload_file_outlined, size: 32, color: v.iconMuted),
                      const SizedBox(height: 12),
                      Text('Drag & drop your files to upload', style: vText(16, 24, color: v.textStrong)),
                      const SizedBox(height: 4),
                      Text('Supported file types: ${supportedExt.join(', ')}', style: vText(13, 18, color: v.textMuted)),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                _pill(Icons.upload_rounded, 'Upload files', _busy ? null : _pickFiles),
                _pill(Icons.link_rounded, 'Websites', () => setState(() => _view = _View.links)),
                _pill(Icons.content_paste_rounded, 'Copied text', () => setState(() => _view = _View.text)),
                _pill(Icons.travel_explore_rounded, 'Find on the web', _openFind),
              ]),
            ],
            if (_view == _View.find) _findView(v),
            if (_view == _View.links) ...[
              TextField(
                controller: _links,
                autofocus: true,
                minLines: 5,
                maxLines: 8,
                decoration: const InputDecoration(hintText: 'Paste any links'),
              ),
              const SizedBox(height: 12),
              for (final rule in const [
                'To add multiple URLs, separate them with a space or a new line.',
                'Only the visible text on the website will be imported.',
                'Paid articles are not supported.',
                'Only the text transcript of YouTube videos is imported for now.',
                'Only public YouTube videos are supported.',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('•  $rule', style: vText(13, 18, color: v.textMuted)),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() => widget.store.addLinks(
                          _links.text.split(RegExp(r'\s+')).where((s) => s.startsWith('http')).toList())),
                  child: const Text('Insert'),
                ),
              ),
            ],
            if (_view == _View.text) ...[
              TextField(
                controller: _text,
                autofocus: true,
                minLines: 8,
                maxLines: 14,
                decoration: const InputDecoration(hintText: 'Paste text here'),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _busy ? null : () => _run(() => widget.store.addText(_text.text)),
                  child: const Text('Insert'),
                ),
              ),
            ],
            if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
            if (_error != null) ErrorBox(message: _error!),
          ]),
        ),
      ),
    );
  }

  Widget _pill(IconData icon, String label, VoidCallback? onTap) => OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
        onPressed: onTap,
        icon: Icon(icon, size: 18),
        label: Text(label),
      );
}
