import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../theme.dart';

/// A notebook's picture if it has one, else its emoji.
class NotebookIcon extends StatelessWidget {
  final Notebook nb;
  final double size;
  const NotebookIcon(this.nb, {super.key, this.size = 24});

  @override
  Widget build(BuildContext context) {
    final emoji = Text(nb.emoji ?? '📓', style: TextStyle(fontSize: size, height: 1.2));
    if (nb.iconRev <= 0) return emoji;
    final box = size * 1.25;
    return ClipRRect(
      borderRadius: BorderRadius.circular(box * 0.22),
      child: Image.network(
        '${Api.I.mediaUrl('/notebooks/${nb.id}/icon')}&v=${nb.iconRev}',
        width: box,
        height: box,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => emoji,
      ),
    );
  }
}

/// Lets the user pick an emoji or upload a picture for a notebook. Returns the updated notebook.
Future<Notebook?> pickNotebookIcon(BuildContext context, Notebook nb) =>
    showDialog<Notebook>(context: context, builder: (_) => _IconPicker(nb: nb));

const _emojis = [
  '📓', '📔', '📒', '📕', '📗', '📘', '📙', '📚', '📝', '✏️', '🖊️', '📐',
  '📏', '🧮', '➗', '∑', '🔢', '📊', '📈', '🧪', '⚗️', '🔬', '🧬', '🧫',
  '🧠', '💡', '🔭', '🪐', '🌍', '🌱', '🌊', '⚡', '🔥', '❄️', '⚙️', '🛠️',
  '💻', '🖥️', '🤖', '🧑‍💻', '📡', '🔌', '🎨', '🎵', '🎬', '📷', '🗺️', '🏛️',
  '⚖️', '💰', '🏥', '💊', '🍎', '🏃', '⚽', '🎯', '🗣️', '🌐', '🇬🇧', '🇨🇳',
  '🇫🇷', '🇪🇸', '🇯🇵', '🇩🇪', '⭐', '❤️', '🚀', '🏆', '📅', '✅', '🔖', '🗂️',
];

class _IconPicker extends StatefulWidget {
  final Notebook nb;
  const _IconPicker({required this.nb});

  @override
  State<_IconPicker> createState() => _IconPickerState();
}

class _IconPickerState extends State<_IconPicker> {
  late Notebook nb = widget.nb;
  final _custom = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<dynamic> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await f();
      if (!mounted) return;
      Navigator.of(context).pop(Notebook.fromJson({...r as Map<String, dynamic>, 'source_count': nb.sourceCount}));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  // Choosing an emoji also drops any uploaded picture, so the emoji is what shows.
  Future<void> _setEmoji(String e) => _run(() async {
        if (nb.iconRev > 0) await Api.I.delete('/notebooks/${nb.id}/icon');
        return Api.I.patch('/notebooks/${nb.id}', {'emoji': e});
      });

  Future<void> _upload() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final f = files.first;
    final Uint8List bytes = await f.readAsBytes();
    await _run(() => Api.I.upload('/notebooks/${nb.id}/icon', f.name, bytes, method: 'PUT'));
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return AlertDialog(
      title: Row(children: [
        NotebookIcon(nb, size: 28),
        const SizedBox(width: 12),
        const Expanded(child: Text('Notebook icon')),
      ]),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 4, runSpacing: 4, children: [
              for (final e in _emojis)
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _busy ? null : () => _setEmoji(e),
                  child: Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: nb.iconRev == 0 && nb.emoji == e ? v.primaryTonal : null,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(e, style: const TextStyle(fontSize: 24)),
                  ),
                ),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _custom,
                  decoration: const InputDecoration(labelText: 'Or type any emoji', isDense: true),
                  onSubmitted: (s) => s.trim().isEmpty ? null : _setEmoji(s.trim()),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _busy ? null : () => _custom.text.trim().isEmpty ? null : _setEmoji(_custom.text.trim()),
                child: const Text('Use'),
              ),
            ]),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _upload,
                icon: const Icon(Icons.image_outlined, size: 18),
                label: const Text('Upload a picture'),
              ),
              if (nb.iconRev > 0)
                TextButton.icon(
                  onPressed: _busy ? null : () => _run(() => Api.I.delete('/notebooks/${nb.id}/icon')),
                  icon: const Icon(Icons.hide_image_outlined, size: 18),
                  label: const Text('Remove picture'),
                ),
            ]),
            if (_busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: vText(13, 18, color: v.error)),
            ],
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel'))],
    );
  }
}
