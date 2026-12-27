import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../state/notebook_store.dart';
import '../state/study.dart';
import 'common.dart';
import 'rich_content.dart';

class AnswerMenu extends StatelessWidget {
  final NotebookStore store;
  final ChatMessage answer;
  const AnswerMenu(this.store, this.answer, {super.key});

  Future<void> _export(String ext) async {
    final text = store.messages
        .where((m) => !m.streaming && m.content.isNotEmpty)
        .map(
          (m) =>
              '## ${m.role == 'user' ? 'You' : 'Verlium'}\n\n${m.content}\n${m.citations.map((c) => '[${c.n}] ${c.sourceTitle}${c.page == null ? '' : ' · p. ${c.page}'}').join('\n')}',
        )
        .join('\n\n');
    final bytes = ext == 'md'
        ? utf8.encode(text)
        : base64Decode((await Api.I.post('/study/export', {'text': text, 'format': ext}))['bytes']);
    await FilePicker.saveFile(
      fileName: 'Verlium-chat.$ext',
      bytes: bytes,
      mimeType: switch (ext) {
        'md' => 'text/markdown',
        'pdf' => 'application/pdf',
        _ => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      },
    );
  }

  Future<void> _select(BuildContext context, String action) async {
    try {
      final index = store.messages.indexOf(answer);
      if (index < 0) return;
      final before = store.messages.take(index).toList();
      final user = before.where((m) => m.role == 'user').lastOrNull;
      if (['pdf', 'md', 'docx'].contains(action)) {
        await _export(action);
        return;
      }
      if (action == 'bookmark') {
        await Study.put(
          'bookmark',
          {
            'answer_id': answer.id,
            'content': answer.content,
            'title': answer.summary ?? user?.content ?? 'Answer',
          },
          course: store.id,
          parent: store.threadId,
        );
        if (context.mounted) toast(context, 'Saved to Library');
        return;
      }
      if (action == 'source') {
        final name = await promptText(
          context,
          title: 'Add answer as a source',
          label: 'Title',
          initial: answer.summary ?? 'Chat answer',
        );
        if (name != null) await store.addText(answer.content, title: name);
        return;
      }
      if (user == null) return;
      if (action == 'continue') {
        store.ask(
          'Continue the preceding answer from the last complete step without repeating it.\n${answer.content}',
          attachments: [],
        );
        return;
      }
      String? model;
      if (action == 'model') {
        final roles = await Api.I.get('/settings/roles') as List;
        final role = roles.firstWhere((r) => r['role'] == 'chat');
        final models =
            await Api.I.get('/settings/providers/${role['provider_id']}/models', {'role': 'chat'}) as List;
        if (!context.mounted) return;
        model = await showDialog<String>(
          context: context,
          builder: (c) => SimpleDialog(
            title: const Text('Compare with another model'),
            children: [
              for (final m in models)
                SimpleDialogOption(onPressed: () => Navigator.pop(c, m['id']), child: Text(m['id'])),
            ],
          ),
        );
        if (model == null || !context.mounted) return;
      }
      final history = [
        for (final m in before.take(before.length - 1)) {'role': m.role, 'content': m.content},
      ];
      final stream = Api.I.ask(
        store.id,
        user.content,
        model: model,
        history: history,
        incognito: true,
        aside: true,
        attachmentIds: user.attachments.map((a) => a.id).toList(),
        now: localNowIso(),
      );
      await showDialog(
        context: context,
        builder: (c) => Dialog.fullscreen(
          child: Scaffold(
            appBar: AppBar(title: const Text('Compare answers')),
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, size) {
                  final split = size.maxWidth >= 750;
                  Widget pane(String label, Widget content) => Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label, style: Theme.of(c).textTheme.titleMedium),
                          const SizedBox(height: 12),
                          content,
                        ],
                      ),
                    ),
                  );
                  return Flex(
                    direction: split ? Axis.horizontal : Axis.vertical,
                    children: [
                      pane('Original', SelectionArea(child: RichContent(data: answer.content))),
                      if (split) const VerticalDivider() else const Divider(),
                      pane(model ?? 'New answer', _Alternative(stream, store)),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) toast(context, e.toString(), level: 'error');
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Answer options',
    iconSize: 18,
    onSelected: (a) => _select(context, a),
    itemBuilder: (_) => [
      if (!store.incognito && store.threadId != null)
        const PopupMenuItem(value: 'bookmark', child: Text('Bookmark')),
      const PopupMenuItem(value: 'retry', child: Text('Regenerate and compare')),
      const PopupMenuItem(value: 'model', child: Text('Compare another model')),
      const PopupMenuItem(value: 'continue', child: Text('Continue answer')),
      const PopupMenuItem(value: 'source', child: Text('Add as source')),
      const PopupMenuDivider(),
      for (final (id, title) in [('md', 'Markdown'), ('pdf', 'PDF'), ('docx', 'Word')])
        PopupMenuItem(value: id, child: Text('Export chat · $title')),
    ],
  );
}

class _Alternative extends StatefulWidget {
  final Stream<ChatEvent> stream;
  final NotebookStore store;
  const _Alternative(this.stream, this.store);
  @override
  State<_Alternative> createState() => _AlternativeState();
}

class _AlternativeState extends State<_Alternative> {
  late final Stream<String> text = _answer();
  Stream<String> _answer() async* {
    var content = '';
    await for (final event in widget.stream) {
      switch (event.type) {
        case 'delta':
          content += event.data['text'];
        case 'replace':
          content = event.data['text'];
        case 'done':
          content = event.data['content'] ?? content;
        case 'error':
          throw Exception(event.data['message']);
        default:
          continue;
      }
      yield content;
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: text,
    builder: (c, s) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (s.hasError) Text(s.error.toString()),
        if (s.connectionState != ConnectionState.done) const LinearProgressIndicator(),
        if (s.hasData) SelectionArea(child: RichContent(data: s.data!)),
        if (s.hasData && s.connectionState == ConnectionState.done)
          TextButton(
            onPressed: () async {
              try {
                await widget.store.createNote(title: 'Alternative answer', content: s.data!);
                if (c.mounted) toast(c, 'Saved');
              } catch (e) {
                if (c.mounted) toast(c, e.toString());
              }
            },
            child: const Text('Save to note'),
          ),
      ],
    ),
  );
}
