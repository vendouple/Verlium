import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../api/api.dart';
import '../state/study.dart';
import '../widgets/common.dart';

class PdfScreen extends StatefulWidget {
  final String course, source, title;
  final int page;
  const PdfScreen({required this.course, required this.source, required this.title, this.page = 1, super.key});
  @override
  State<PdfScreen> createState() => _PdfState();
}

class _PdfState extends State<PdfScreen> {
  late int page = widget.page;
  int pages = 1;
  bool marking = false, busy = false;
  String? error;
  Uint8List? image;
  Offset? origin;
  Rect? area;
  final transform = TransformationController();

  @override
  void initState() {
    super.initState();
    load(page);
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await fn();
    } catch (e) {
      error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> render(int next) async {
    final (bytes, count) = await Api.I.pdf(widget.source, page: next);
    if (!mounted) return;
    if (page != next) transform.value = Matrix4.identity();
    image = bytes;
    page = next;
    pages = count;
    area = null;
  }

  Future<void> load(int next) => run(() => render(next));

  Future<void> export() => run(() async {
    final (bytes, _) = await Api.I.pdf(widget.source);
    if (!mounted) return;
    await FilePicker.saveFile(fileName: 'Verlium-highlights.pdf', mimeType: 'application/pdf', bytes: bytes);
  });

  Future<void> annotate(Size size) async {
    final r = area?.intersect(Offset.zero & size);
    if (r == null || r.width < 4 || r.height < 4) {
      setState(() => area = null);
      return;
    }
    final note = await promptText(context, title: 'Highlight on page $page', label: 'Note', maxLines: 4);
    if (!mounted) return;
    setState(() => area = null);
    if (note == null) return;
    await run(() async {
      await Study.put(
        'annotation',
        {
          'title': widget.title,
          'content': note,
          'page': page,
          'rect': [r.left / size.width, r.top / size.height, r.right / size.width, r.bottom / size.height],
        },
        parent: widget.source,
        course: widget.course,
      );
      await render(page);
    });
  }

  Widget document(Uint8List bytes) {
    // PNG IHDR always contains the pixel width and height at offsets 16 and 20.
    final header = ByteData.sublistView(bytes);
    final ratio = header.getUint32(16) / header.getUint32(20);
    return InteractiveViewer(
      transformationController: transform,
      panEnabled: !marking,
      scaleEnabled: !marking,
      maxScale: 6,
      child: Center(
        child: AspectRatio(
          aspectRatio: ratio,
          child: LayoutBuilder(
            builder: (context, bounds) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: marking && !busy ? (d) => origin = d.localPosition : null,
              onPanUpdate: marking && !busy
                  ? (d) {
                      if (origin != null) setState(() => area = Rect.fromPoints(origin!, d.localPosition));
                    }
                  : null,
              onPanEnd: marking && !busy ? (_) => annotate(bounds.biggest) : null,
              onPanCancel: () => setState(() => area = null),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(bytes, fit: BoxFit.fill, gaplessPlayback: true),
                  if (area != null)
                    Positioned.fromRect(
                      rect: area!,
                      child: ColoredBox(color: Colors.amber.withValues(alpha: .45)),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        IconButton(
          onPressed: busy ? null : export,
          icon: const Icon(Icons.file_download_outlined),
          tooltip: 'Export annotated PDF',
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            ListTile(
              title: Text(error!),
              trailing: TextButton(onPressed: () => load(page), child: const Text('Retry')),
            ),
          Expanded(child: image == null ? const SizedBox.shrink() : document(image!)),
          if (marking) const Text('Drag over a passage or diagram to add a note.'),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                onPressed: busy || page <= 1 ? null : () => load(page - 1),
                icon: const Icon(Icons.chevron_left),
                tooltip: 'Previous page',
              ),
              Text('$page / $pages'),
              IconButton(
                onPressed: busy || page >= pages ? null : () => load(page + 1),
                icon: const Icon(Icons.chevron_right),
                tooltip: 'Next page',
              ),
              IconButton(
                onPressed: () => transform.value = Matrix4.identity(),
                icon: const Icon(Icons.fit_screen_outlined),
                tooltip: 'Fit page',
              ),
              FilterChip(
                label: const Text('Highlight'),
                selected: marking,
                onSelected: (v) => setState(() => marking = v),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
