import 'package:flutter/material.dart';

import '../api/api.dart';
import '../theme.dart';

/// Models & providers → Web search (2.0.0): the search MCP server that "Find on the web" uses (Firecrawl, Tavily or
/// any MCP server with a search tool). Saved on the server with the key encrypted, so every device gets it.
class WebSearchSettings extends StatefulWidget {
  const WebSearchSettings({super.key});

  @override
  State<WebSearchSettings> createState() => _WebSearchSettingsState();
}

class _WebSearchSettingsState extends State<WebSearchSettings> {
  final _key = TextEditingController();
  final _url = TextEditingController();
  Map<String, dynamic>? _saved;
  String _provider = 'firecrawl';
  bool _busy = false, _editing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _key.dispose();
    _url.dispose();
    super.dispose();
  }

  void _apply(Map<String, dynamic> c) {
    _saved = c;
    _provider = (c['provider'] as String?) ?? 'firecrawl';
    _url.text = (c['url'] as String?) ?? '';
    _editing = c['configured'] != true;
  }

  Future<void> _load() async {
    try {
      final c = Map<String, dynamic>.from(await Api.I.get('/settings/source-finder'));
      if (mounted) setState(() => _apply(c));
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final c = Map<String, dynamic>.from(
        await Api.I.put('/settings/source-finder', {
          'provider': _provider,
          if (_key.text.trim().isNotEmpty) 'api_key': _key.text.trim(),
          'url': _url.text.trim(),
        }),
      );
      _key.clear();
      setState(() {
        _apply(c);
        if (_editing) _error = _provider == 'custom' ? 'Enter the server URL.' : 'Enter your API key.';
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _busy = false);
  }

  static const _names = {'firecrawl': 'Firecrawl', 'tavily': 'Tavily', 'custom': 'Custom MCP server'};

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final s = _saved;
    final custom = _provider == 'custom';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: v.panel, borderRadius: BorderRadius.circular(24)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ExpressiveBadge(icon: Icons.travel_explore_rounded, color: v.blue, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Web search (MCP)', style: vDisplay(16, 22, color: v.textTitle)),
                    Text(
                      s == null
                          ? 'Loading…'
                          : s['configured'] == true
                          ? '${_names[s['provider']] ?? s['provider']}'
                                '${s['key_hint'] != null ? '  ·  key ${s['key_hint']}' : ''}'
                                '${(s['url'] as String? ?? '').isNotEmpty ? '  ·  ${s['url']}' : ''}'
                          : 'Not set up: Find on the web needs it',
                      style: vText(13, 18, color: v.textMuted),
                    ),
                  ],
                ),
              ),
              if (s != null && !_editing)
                IconButton(
                  tooltip: 'Edit',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => setState(() => _editing = true),
                ),
            ],
          ),
          if (_editing) ...[
            const SizedBox(height: 12),
            Text(
              'Add sources → Find on the web searches through a search MCP server, and your Vision model picks the '
              'results worth adding. Saved on the server, so all your devices use it.',
              style: vText(13, 18, color: v.textMuted),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'firecrawl', label: Text('Firecrawl')),
                ButtonSegment(value: 'tavily', label: Text('Tavily')),
                ButtonSegment(value: 'custom', label: Text('Custom MCP')),
              ],
              selected: {_provider},
              onSelectionChanged: (x) => setState(() => _provider = x.first),
            ),
            const SizedBox(height: 12),
            if (custom) ...[
              TextField(
                controller: _url,
                decoration: const InputDecoration(
                  labelText: 'MCP server URL (Streamable HTTP)',
                  hintText: 'https://example.com/mcp',
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _key,
              obscureText: true,
              decoration: InputDecoration(
                labelText: custom ? 'Bearer token (optional)' : 'API key',
                hintText: s?['provider'] == _provider && s?['key_hint'] != null ? 'Saved: ${s!['key_hint']}' : null,
              ),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            Text(switch (_provider) {
              'firecrawl' => "Uses Firecrawl's hosted MCP server. Get a key at firecrawl.dev.",
              'tavily' => "Uses Tavily's hosted MCP server. Get a key at tavily.com.",
              _ => 'Any MCP server with a search tool (its name should contain "search").',
            }, style: vText(12, 16, color: v.textMuted)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (s?['configured'] == true)
                  TextButton(onPressed: () => setState(() => _apply(s!)), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
              ],
            ),
          ],
          if (_error != null) ...[const SizedBox(height: 8), Text(_error!, style: vText(13, 18, color: v.error))],
        ],
      ),
    );
  }
}
