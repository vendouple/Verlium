import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../state/notebook_store.dart';
import '../theme.dart';
import 'common.dart';
import 'notice_host.dart';
import 'source_finder_chat.dart';

const supportedExt = ['pdf', 'txt', 'md', 'markdown', 'csv', 'json'];

/// A dialog on desktop; a full-screen page on phones (2.0.0).
Future<void> showAddSources(BuildContext context, NotebookStore store) {
  if (isPhone(context)) {
    return Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => AddSourcesDialog(store: store, fullScreen: true)));
  }
  return showDialog(
    context: context,
    builder: (_) => AddSourcesDialog(store: store),
  );
}

/// Add sources (UI-SPEC §3.3): drop zone, Upload, Websites, Copied text and Find on the web. 700 wide as a dialog;
/// a full-screen page on phones.
class AddSourcesDialog extends StatefulWidget {
  final NotebookStore store;
  final bool fullScreen;
  const AddSourcesDialog({super.key, required this.store, this.fullScreen = false});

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

  String get _title => switch (_view) {
    _View.links => 'Website and YouTube URLs',
    _View.find => 'Find sources on the web',
    _View.text => 'Paste copied text',
    _View.main => 'Add sources',
  };

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final finder = SourceFinderChat(store: widget.store, onAdded: () => Navigator.pop(context));
    final footer = [
      if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
      if (_error != null) ErrorBox(message: _error!),
    ];
    if (widget.fullScreen) {
      return Scaffold(
        appBar: AppBar(
          backgroundColor: v.bg,
          surfaceTintColor: Colors.transparent,
          leading: _view == _View.main
              ? IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close))
              : IconButton(
                  tooltip: 'Back',
                  onPressed: () => setState(() => _view = _View.main),
                  icon: const Icon(Icons.arrow_back),
                ),
          title: Text(_title, style: vDisplay(20, 26, color: v.textTitle)),
        ),
        body: SafeArea(
          top: false,
          child: _view == _View.find
              ? finder
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if (_view == _View.main) ...[
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(text: 'Create Audio and Video Overviews from '),
                            TextSpan(
                              text: 'your documents',
                              style: TextStyle(color: v.link),
                            ),
                          ],
                        ),
                        style: vDisplay(24, 30, color: v.textTitle),
                      ),
                      const SizedBox(height: 20),
                    ],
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
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.upload_file_outlined, size: 32, color: v.iconMuted),
                                const SizedBox(height: 12),
                                Text('Drag & drop your files to upload', style: vText(16, 24, color: v.textStrong)),
                                const SizedBox(height: 4),
                                Text(
                                  'Supported file types: ${supportedExt.join(', ')}',
                                  style: vText(13, 18, color: v.textMuted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _pill(Icons.upload_rounded, 'Upload files', _busy ? null : _pickFiles),
                          _pill(Icons.link_rounded, 'Websites', () => setState(() => _view = _View.links)),
                          _pill(Icons.content_paste_rounded, 'Copied text', () => setState(() => _view = _View.text)),
                          _pill(
                            Icons.travel_explore_rounded,
                            'Find on the web',
                            () => setState(() {
                              _view = _View.find;
                              _error = null;
                            }),
                          ),
                        ],
                      ),
                    ],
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
                              : () => _run(
                                  () => widget.store.addLinks(
                                    _links.text.split(RegExp(r'\s+')).where((s) => s.startsWith('http')).toList(),
                                  ),
                                ),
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
                    ...footer,
                  ],
                ),
        ),
      );
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 700),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (_view != _View.main)
                    IconButton(onPressed: () => setState(() => _view = _View.main), icon: const Icon(Icons.arrow_back)),
                  Expanded(
                    child: _view == _View.main
                        ? Text.rich(
                            TextSpan(
                              children: [
                                const TextSpan(text: 'Create Audio and Video Overviews from\n'),
                                TextSpan(
                                  text: 'your documents',
                                  style: TextStyle(color: v.link),
                                ),
                              ],
                            ),
                            style: vText(24, 32, color: v.textTitle),
                          )
                        : Text(_title, style: vDisplay(20, 26, color: v.textTitle)),
                  ),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ],
              ),
              const SizedBox(height: 20),
              if (_view == _View.find)
                SizedBox(height: (MediaQuery.sizeOf(context).height - 200).clamp(320.0, 620.0), child: finder),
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
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.upload_file_outlined, size: 32, color: v.iconMuted),
                          const SizedBox(height: 12),
                          Text('Drag & drop your files to upload', style: vText(16, 24, color: v.textStrong)),
                          const SizedBox(height: 4),
                          Text(
                            'Supported file types: ${supportedExt.join(', ')}',
                            style: vText(13, 18, color: v.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _pill(Icons.upload_rounded, 'Upload files', _busy ? null : _pickFiles),
                    _pill(Icons.link_rounded, 'Websites', () => setState(() => _view = _View.links)),
                    _pill(Icons.content_paste_rounded, 'Copied text', () => setState(() => _view = _View.text)),
                    _pill(
                      Icons.travel_explore_rounded,
                      'Find on the web',
                      () => setState(() {
                        _view = _View.find;
                        _error = null;
                      }),
                    ),
                  ],
                ),
              ],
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
                        : () => _run(
                            () => widget.store.addLinks(
                              _links.text.split(RegExp(r'\s+')).where((s) => s.startsWith('http')).toList(),
                            ),
                          ),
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
              ...footer,
            ],
          ),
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
