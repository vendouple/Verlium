import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../widgets/studio_viewers.dart';
import '../widgets/rich_content.dart';
import '../state/planner_store.dart';
import '../state/study.dart';
import '../widgets/common.dart';
import '../widgets/planner_dialogs.dart';
import 'notebook_screen.dart';
import 'companion_screen.dart';
import 'pdf_screen.dart';

class LibraryPanel extends StatefulWidget {
  final String? course;
  final PlannerStore planner;
  const LibraryPanel(this.course, this.planner, {super.key});
  @override
  State<LibraryPanel> createState() => _LibraryState();
}

class _LibraryState extends State<LibraryPanel> {
  final search = TextEditingController();
  List<Json> items = [];
  String title = '', message = '', tag = '';
  bool busy = false;
  String? get course => widget.course;
  final picked = <String>{};
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> run(String name, Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
      title = name;
      items = [];
      picked.clear();
    });
    try {
      await fn();
    } catch (e) {
      message = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> records(String kind) => run(kind, () async {
    items = await Study.fetch(kind, course);
  });
  Future<void> find() => run('Search', () async {
    if (search.text.trim().isEmpty) return;
    items = List<Json>.from(await Api.I.get('/study/search', {'q': search.text.trim()}))
        .where((m) => course == null || course == m['notebook_id'])
        .toList();
  });

  Future<void> backup(bool offline) => run('Downloads', () async {
    final data = await Api.I.get('/study/snapshot/$course');
    final raw = jsonEncode(data);
    if (offline) {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(Study.key('snapshot:$course'), raw)) throw Exception('Could not write snapshot');
      message = 'Downloaded text and study materials to this device.';
    } else {
      await FilePicker.saveFile(
        fileName: 'Verlium-$course.json',
        bytes: utf8.encode(raw),
        mimeType: 'application/json',
      );
    }
  });

  Future<void> downloads() => run('Downloads', () async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((k) => k.startsWith(Study.key('snapshot:')))) {
      final d = jsonDecode(prefs.getString(key)!);
      items.add({'title': d['notebook']['title'], 'key': key, 'data': d});
    }
  });
  Future<void> restore() => run('Import', () async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    if (files.isEmpty) return;
    final data = jsonDecode(utf8.decode(await files.first.readAsBytes()));
    if (data['format'] != 'verlium-3') throw Exception('Select a Verlium 3 backup.');
    if (!mounted ||
        !await confirm(
          context,
          title: 'Restore a copy?',
          body: 'Import ${data['notebook']['title']} into a new notebook and re-index its text?',
          action: 'Restore',
        )) {
      return;
    }
    await Api.I.post('/study/import', data);
    await widget.planner.load();
    message = 'Restored a separate notebook. Source indexing continues in the background.';
  });

  Future<void> sources() => run('Sources', () async {
    final data = await Api.I.get('/study/snapshot/$course');
    final tags = {for (final t in await Study.fetch('tags', course)) t['parent_id']: t['payload']['text']};
    final seen = <String>{};
    for (final s in data['sources']) {
      final identity = s['sha256'] ?? s['url'] ?? s['content'];
      final duplicate = identity != null && !seen.add(identity);
      items.add({...s as Json, 'tags': tags[s['id']] ?? '', 'duplicate': duplicate});
    }
  });

  Future<void> bulk(String action) async {
    final ids = picked.toList();
    final tags = action == 'Tag'
        ? await promptText(context, title: 'Folder and tags', label: 'e.g. Week 4 / Physics, optics')
        : null;
    if (action == 'Tag' && tags == null) return;
    if (action == 'Copy to course') {
      if (!mounted) return;
      final dest = await showDialog<String>(
        context: context,
        builder: (c) => SimpleDialog(
          title: const Text('Copy source text to'),
          children: [
            for (final n in widget.planner.courses)
              if (n.id != course)
                SimpleDialogOption(onPressed: () => Navigator.pop(c, n.id), child: Text(n.title)),
          ],
        ),
      );
      if (dest == null) return;
      final copies = items.where((s) => ids.contains(s['id'])).toList();
      await run('Copy', () async {
        for (final s in copies) {
          await Api.I.post('/notebooks/$dest/sources/text', {'title': s['title'], 'text': s['content']});
        }
        message = 'Copied ${copies.length} sources.';
      });
      return;
    }
    await run(action, () async {
      for (final id in ids) {
        if (action == 'Tag') {
          await Study.put('tags', {'text': tags}, course: course, parent: id, id: 'tags:$id');
        } else if (action == 'Refresh') {
          await Api.I.post('/sources/$id/retry');
        } else {
          await Api.I.patch('/sources/$id', {'selected': action == 'Select'});
        }
      }
      message = 'Updated ${ids.length} sources.';
    });
  }

  Future<void> diagnostics() => run('Connection & usage', () async {
    final watch = Stopwatch()..start();
    final health = await Api.I.health();
    final ms = watch.elapsedMilliseconds;
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getKeys().where((k) => k.startsWith(Study.key('out:'))).length;
    message =
        'Server ${health['version']} · ${ms}ms · $pending reviews pending\nChat usage for up to 1,000 recent saved answers with provider counts';
    final totals = await Api.I.get('/study/usage') as Json;
    for (final e in totals.entries) {
      final p = e.value['prompt'], o = e.value['output'];
      final key = Study.key('price:${e.key}');
      final prices = (prefs.getString(key) ?? '').split(',').map((v) => double.tryParse(v.trim())).toList();
      final cost = prices.length == 2 && !prices.contains(null)
          ? ' · USD ${((prices.first! * p + prices.last! * o) / 1000000).toStringAsFixed(4)}'
          : '';
      items.add({'title': e.key, 'excerpt': '$p input · $o output tokens$cost', 'key': key});
    }
  });

  Future<void> open(Json r) async {
    final p = r['payload'] ?? {};
    if (title == 'Connection & usage') {
      final value = await promptText(context, title: 'USD per million tokens', label: 'Input, output (e.g. 1, 4)');
      if (value != null) {
        await (await SharedPreferences.getInstance()).setString(r['key'], value);
        await diagnostics();
      }
      return;
    }
    if (title == 'update') {
      if (!await confirm(
        context,
        title: 'Refresh source?',
        body: 'Re-read ${p["title"]} and replace its index?',
        action: 'Refresh',
      )) {
        return;
      }
      await run('Refresh', () async {
        await Api.I.post('/sources/${r["parent_id"]}/retry');
        message = 'Source queued for indexing.';
      });
      return;
    }
    if (title == 'Trash') {
      await run('Restore', () async {
        await Api.I.post('/study/restore/${r['id']}');
        await Study.flush();
        await widget.planner.load();
        message = 'Notebook restored.';
      });
      return;
    }
    if ((title == 'Sources' && r['kind'] == 'pdf') || (title == 'annotation' && p['rect'] != null)) {
      final marked = title == 'annotation';
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PdfScreen(
            course: marked ? r['notebook_id'] : course!,
            source: marked ? r['parent_id'] : r['id'],
            title: marked ? p['title'] : r['title'],
            page: marked ? p['page'] : 1,
          ),
        ),
      );
      return;
    }
    if (title == 'Downloads') {
      final data = r['data'];
      setState(() {
        title = 'Offline';
        items = [
          for (final k in ['sources', 'notes', 'chat_messages', 'studio_outputs'])
            for (final row in data[k])
              {
                'title': row['title'] ?? row['role'],
                'kind': row['type'] ?? k,
                if (k == 'studio_outputs' &&
                    const ['quiz', 'flashcards'].contains(row['type']) &&
                    row['content'] is Map)
                  'deck': row,
                'notebook_id': data['notebook']['id'],
                'content': row['content'] is String
                    ? row['content']
                    : (row['content']?['markdown'] ??
                          row['content']?['text'] ??
                          const JsonEncoder.withIndent('  ').convert(row['content'])),
              },
        ];
      });
      return;
    }
    if (title == 'Offline' && r['deck'] != null) {
      final output = StudioOutput.fromJson(r['deck']);
      await Navigator.push(context, MaterialPageRoute(builder: (_) => OfflineDeck(r['notebook_id'], output)));
      return;
    }
    if (title == 'bookmark' || r['thread_id'] != null) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              NotebookScreen(notebookId: r['notebook_id'], initialThread: r['thread_id'] ?? r['parent_id']),
        ),
      );
      return;
    }
    final thread = title == 'followup'
        ? (p['turns'] as List).map((turn) => '${turn["role"]}\n${turn["content"]}').join('\n\n')
        : null;
    final report = title == 'session'
        ? [
            for (final (i, q) in (p['questions'] as List).indexed)
              '${q["label"] ?? i + 1} · ${q["question"]}\n${p["answers"][i]}\n${p["grades"][i]["percent"]}% · ${p["grades"][i]["feedback"]}',
          ].join('\n\n')
        : null;
    final text = (thread ?? report ?? r['content'] ?? r['excerpt'] ?? p['content'] ?? p['text'] ?? '').toString();
    var selection = '';
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(r['title'] ?? p['title'] ?? title, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 680,
          child: SingleChildScrollView(
            child: title == 'Sources'
                ? SelectableText(text, onSelectionChanged: (s, _) => selection = s.textInside(text))
                : SelectionArea(child: RichContent(data: text)),
          ),
        ),
        actions: [
          if (title == 'Sources')
            TextButton(
              onPressed: () async {
                if (selection.isEmpty) {
                  toast(c, 'Select a passage first');
                  return;
                }
                final quote = selection;
                final note = await promptText(c, title: 'Highlight and annotate', label: 'Note', maxLines: 3);
                if (note != null) {
                  await Study.put(
                    'annotation',
                    {'title': r['title'], 'content': '$quote\n\n$note'},
                    course: course,
                    parent: r['id'],
                  );
                  if (c.mounted) Navigator.pop(c);
                }
              },
              child: const Text('Annotate selection'),
            ),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tools = <String, VoidCallback>{
      'Source updates': () => records('update'),
      'Follow-ups': () => records('followup'),
      'Practice sessions': () => records('session'),
      'Bookmarks': () => records('bookmark'),
      'Highlights': () => records('annotation'),
      'Offline copies': downloads,
      'Import backup': restore,
      'Trash': () => run('Trash', () async => items = List<Json>.from(await Api.I.get('/study/trash'))),
      'Diagnostics & usage': diagnostics,
      'Calendar links': () => showFeedsDialog(context, widget.planner),
      'Companion & school': () =>
          Navigator.push(context, MaterialPageRoute(builder: (_) => CompanionScreen(widget.planner))),
      if (course != null) ...{
        'Sources & tags': sources,
        'Download offline': () => backup(true),
        'Export backup': () => backup(false),
      },
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: search,
          onSubmitted: (_) => find(),
          decoration: InputDecoration(
            labelText: 'Search chats, notes and sources',
            suffixIcon: IconButton(onPressed: find, icon: const Icon(Icons.search)),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 5,
          children: [
            for (final e in tools.entries) ActionChip(onPressed: busy ? null : e.value, label: Text(e.key)),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          course == null
              ? 'Choose a course above to manage its sources, download or export.'
              : 'Backups include text, chats and study data. Original files and generated media are excluded.',
        ),
        const Divider(),
        if (busy) const LinearProgressIndicator(),
        if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleLarge),
        if (message.isNotEmpty) Text(message),
        if (title.isNotEmpty && !busy && items.isEmpty && message.isEmpty) const Text('No entries.'),
        if (title == 'Sources') ...[
          TextField(
            onChanged: (v) => setState(() => tag = v.toLowerCase()),
            decoration: const InputDecoration(labelText: 'Filter by folder or tag'),
          ),
          if (picked.isNotEmpty)
            Wrap(
              children: [
                for (final a in ['Tag', 'Select', 'Deselect', 'Refresh', 'Copy to course'])
                  TextButton(onPressed: () => bulk(a), child: Text(a)),
              ],
            ),
          SelectableText(
            [for (final (i, s) in items.indexed) '[${i + 1}] ${s['title']}. ${s['url'] ?? ''}'].join('\n'),
          ),
        ],
        for (final r in items)
          if (title != 'Sources' || r['tags'].toString().toLowerCase().contains(tag))
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: () => open(r),
              leading: title == 'Sources'
                  ? Checkbox(
                      value: picked.contains(r['id']),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          picked.add(r['id']);
                        } else {
                          picked.remove(r['id']);
                        }
                      }),
                    )
                  : null,
              title: Text(
                r['title'] ??
                    r['payload']?['title'] ??
                    (title == 'session'
                        ? 'Practice · ${r["updated_at"].toString().split("T").first}'
                        : r['kind']) ??
                    'Untitled',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  if (r['duplicate'] == true) 'Duplicate',
                  r['tags'],
                  r['course'],
                  r['excerpt'],
                  r['payload']?['content'],
                  r['kind'],
                ].whereType<String>().join(' · '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: ['Downloads', 'bookmark', 'annotation', 'followup', 'session'].contains(title)
                  ? IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        if (!await confirm(
                          context,
                          title: 'Remove this entry?',
                          body: 'This cannot be undone.',
                          action: 'Remove',
                        )) {
                          return;
                        }
                        if (title == 'Downloads') {
                          await (await SharedPreferences.getInstance()).remove(r['key']);
                        } else {
                          await Api.I.delete('/study/records/${r['id']}');
                        }
                        if (mounted) setState(() => items.remove(r));
                      },
                    )
                  : Icon(title == 'Trash' ? Icons.restore : Icons.chevron_right),
            ),
      ],
    );
  }
}
