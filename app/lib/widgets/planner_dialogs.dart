import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pasteboard/pasteboard.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../state/planner_store.dart';
import '../theme.dart';
import 'common.dart';
import 'planner_widgets.dart';

/// Full-screen on phones, a 560 px dialog elsewhere.
Future<T?> showAdaptiveSheet<T>(BuildContext context, {required String title, required Widget Function(BuildContext) body,
    required List<Widget> Function(BuildContext) actions}) {
  final narrow = MediaQuery.sizeOf(context).width < 600;
  return showDialog<T>(
    context: context,
    builder: (c) {
      if (narrow) {
        return Dialog.fullscreen(
          backgroundColor: c.v.bg,
          child: Scaffold(
            backgroundColor: c.v.bg,
            appBar: AppBar(
              backgroundColor: c.v.bg,
              surfaceTintColor: Colors.transparent,
              leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(c)),
              title: Text(title),
            ),
            body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: body(c))),
            bottomNavigationBar: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions(c)),
              ),
            ),
          ),
        );
      }
      return AlertDialog(
        title: Text(title),
        content: SizedBox(width: 560, child: SingleChildScrollView(child: body(c))),
        actions: actions(c),
      );
    },
  );
}

PlannerItem _copy(PlannerItem i) => PlannerItem.fromJson(i.toJson())..feedId = i.feedId;

// ---- editor --------------------------------------------------------------------------------------------------

/// Edit (or create) an item. With [save] false the edited copy is returned instead of saved (used when
/// reviewing proposals from capture or "plan this").
Future<PlannerItem?> editPlannerItem(BuildContext context, PlannerStore store, PlannerItem item, {bool save = true}) async {
  final draft = _copy(item);
  final isNew = item.id == null || !store.items.any((x) => x.id == item.id);
  final result = await showAdaptiveSheet<PlannerItem>(
    context,
    title: save ? (isNew ? 'New item' : 'Edit item') : 'Edit proposal',
    body: (c) => _ItemForm(store: store, item: draft),
    actions: (c) => [
      if (save && !isNew) ...[
        TextButton.icon(
          onPressed: () async {
            Navigator.pop(c);
            await deletePlannerItem(context, store, item);
          },
          icon: const Icon(Icons.delete_outline, size: 18),
          label: const Text('Delete'),
        ),
        if(item.dueAt!=null&&item.origin!='feed')
          TextButton.icon(icon:const Icon(Icons.repeat),label:const Text('Repeat'),onPressed:()async{
            final interval=await showDialog<int>(context:context,builder:(x)=>SimpleDialog(title:const Text('Create more occurrences'),children:[
              for(final (days,name) in [(1,'Daily'),(7,'Weekly'),(14,'Every two weeks')])
                SimpleDialogOption(onPressed:()=>Navigator.pop(x,days),child:Text(name))]));
            if(interval==null||!c.mounted)return;
            final count=int.tryParse(await promptText(c,title:'Additional occurrences',label:'1–100',initial:'4')??'');
            if(count==null||count<1||count>100||!c.mounted)return;
            DateTime? shift(DateTime? date,int n)=>date==null?null:DateTime(date.year,date.month,date.day+interval*n,date.hour,date.minute);
            final copies=[for(int n=1;n<=count;n++)_copy(draft)..id=null..status='open'..dueAt=shift(draft.dueAt,n)..endAt=shift(draft.endAt,n)..remindAt=shift(draft.remindAt,n)];
            try{await store.saveAll(copies);if(c.mounted)Navigator.pop(c);}catch(e){if(c.mounted)toast(c,e.toString());}
          }),
        if (item.isDeadline || item.kind == 'exam')
          TextButton.icon(
            onPressed: () async {
              Navigator.pop(c);
              await planItem(context, store, item);
            },
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            label: const Text('Plan this'),
          ),
      ],
      TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
      FilledButton(
        onPressed: () {
          if (draft.title.trim().isEmpty) {
            toast(c, 'Give it a title');
            return;
          }
          Navigator.pop(c, draft);
        },
        child: Text(save ? 'Save' : 'Done'),
      ),
    ],
  );
  if (result == null || !save) return result;
  try {
    final saved=await store.save(result);
    return saved;
  } catch (e) {
    if (context.mounted) toast(context, e.toString());
    return null;
  }
}

/// "Remind me": a date and time for a reminder (2.0.0). The server pushes it through ntfy when that's set up;
/// the app shows it on the home screen either way.
class _ReminderRow extends StatelessWidget {
  final PlannerItem item;
  final VoidCallback onChanged;
  const _ReminderRow({required this.item, required this.onChanged});

  Future<void> _pick(BuildContext context) async {
    final now = DateTime.now();
    final due = item.dueAt;
    final suggested = item.remindAt ??
        (due != null && due.isAfter(now.add(const Duration(days: 1)))
            ? DateTime(due.year, due.month, due.day - 1, 9)
            : now.add(const Duration(hours: 1)));
    final d = await showDatePicker(
        context: context, initialDate: suggested, firstDate: DateTime(now.year - 1), lastDate: DateTime(2100));
    if (d == null || !context.mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(suggested));
    if (t == null) return;
    item.remindAt = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final r = item.remindAt;
    return Row(children: [
      SizedBox(width: 64, child: Text('Remind', style: vText(14, 20, color: v.textMuted))),
      Expanded(
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton.icon(
            onPressed: () => _pick(context),
            icon: Icon(r == null ? Icons.notifications_none_rounded : Icons.notifications_active_rounded, size: 16),
            label: Text(r == null ? 'Add a reminder' : DateFormat('EEE d MMM, HH:mm').format(r)),
          ),
          if (r != null)
            IconButton(
              tooltip: 'No reminder',
              icon: const Icon(Icons.close, size: 18),
              onPressed: () {
                item.remindAt = null;
                onChanged();
              },
            ),
        ]),
      ),
    ]);
  }
}

class _ItemForm extends StatefulWidget {
  final PlannerStore store;
  final PlannerItem item;
  const _ItemForm({required this.store, required this.item});

  @override
  State<_ItemForm> createState() => _ItemFormState();
}

class _ItemFormState extends State<_ItemForm> {
  PlannerItem get i => widget.item;
  late final _title = TextEditingController(text: i.title);
  late final _notes = TextEditingController(text: i.notes ?? '');
  late final _weight = TextEditingController(text: i.weight ?? '');
  late final _effort = TextEditingController(text: i.effortMin?.toString() ?? '');

  bool get _hasEnd => const {'event', 'class', 'holiday', 'term', 'exam'}.contains(i.kind);

  Future<void> _pickDate({required bool end}) async {
    final cur = (end ? i.endAt : i.dueAt) ?? i.dueAt ?? DateTime.now();
    final d = await showDatePicker(
        context: context, initialDate: cur, firstDate: DateTime(2000), lastDate: DateTime(2100));
    if (d == null) return;
    setState(() {
      final keep = i.allDay ? null : TimeOfDay.fromDateTime(cur);
      final v = keep == null ? d : DateTime(d.year, d.month, d.day, keep.hour, keep.minute);
      if (end) {
        i.endAt = v;
      } else {
        i.dueAt = v;
      }
    });
  }

  Future<void> _pickTime({required bool end}) async {
    final base = (end ? i.endAt : i.dueAt) ?? i.dueAt ?? DateTime.now();
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (t == null) return;
    setState(() {
      final v = DateTime(base.year, base.month, base.day, t.hour, t.minute);
      if (end) {
        i.endAt = v;
      } else {
        i.dueAt = v;
        i.allDay = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final dateFmt = DateFormat('EEE d MMM y');
    final timeFmt = DateFormat.Hm();
    Widget dateRow(String label, DateTime? d, {required bool end}) => Row(children: [
          SizedBox(width: 64, child: Text(label, style: vText(14, 20, color: v.textMuted))),
          Expanded(
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: () => _pickDate(end: end),
                icon: const Icon(Icons.calendar_today_outlined, size: 16),
                label: Text(d == null ? 'Pick a date' : dateFmt.format(d)),
              ),
              if (!i.allDay && d != null)
                OutlinedButton.icon(
                  onPressed: () => _pickTime(end: end),
                  icon: const Icon(Icons.schedule, size: 16),
                  label: Text(timeFmt.format(d)),
                ),
              if (d != null)
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => end ? i.endAt = null : i.dueAt = null),
                ),
            ]),
          ),
        ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _title,
        autofocus: i.title.isEmpty,
        style: vText(17, 24, color: v.textStrong),
        decoration: const InputDecoration(labelText: 'Title'),
        onChanged: (s) => i.title = s,
      ),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final k in plannerKinds)
          ChoiceChip(
            avatar: Icon(kindStyle(k).icon, size: 16, color: kindStyle(k).of(context)),
            label: Text(kindStyle(k).label),
            selected: i.kind == k,
            onSelected: (_) => setState(() => i.kind = k),
          ),
      ]),
      const SizedBox(height: 16),
      DropdownButtonFormField<String?>(
        initialValue: widget.store.courses.any((c) => c.id == i.notebookId) ? i.notebookId : null,
        decoration: const InputDecoration(labelText: 'Course'),
        items: [
          const DropdownMenuItem(value: null, child: Text('No course')),
          for (final c in widget.store.courses)
            DropdownMenuItem(value: c.id, child: Text('${c.emoji ?? '📓'} ${c.title}', overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (id) => setState(() => i.notebookId = id),
      ),
      const SizedBox(height: 16),
      dateRow(i.isDeadline ? 'Due' : 'Starts', i.dueAt, end: false),
      if (_hasEnd) ...[const SizedBox(height: 8), dateRow('Ends', i.endAt, end: true)],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('All day'),
        value: i.allDay,
        onChanged: (b) => setState(() {
          i.allDay = b;
          if (b) {
            if (i.dueAt != null) i.dueAt = dayOf(i.dueAt!);
            if (i.endAt != null) i.endAt = dayOf(i.endAt!);
          } else if (i.dueAt != null && i.dueAt == dayOf(i.dueAt!)) {
            i.dueAt = i.dueAt!.add(Duration(hours: i.isDeadline ? 23 : 9, minutes: i.isDeadline ? 59 : 0));
          }
        }),
      ),
      _ReminderRow(item: i, onChanged: () => setState(() {})),
      const SizedBox(height: 8),
      Text('Priority', style: vText(14, 20, color: v.textMuted)),
      const SizedBox(height: 8),
      SegmentedButton<int>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 0, label: Text('None')),
          ButtonSegment(value: 1, label: Text('Low')),
          ButtonSegment(value: 2, label: Text('Medium')),
          ButtonSegment(value: 3, label: Text('High')),
        ],
        selected: {i.priority},
        onSelectionChanged: (s) => setState(() => i.priority = s.first),
      ),
      const SizedBox(height: 16),
      Row(children: [
        Expanded(
          child: TextField(
            controller: _effort,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Effort (minutes)'),
            onChanged: (s) => i.effortMin = int.tryParse(s),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextField(
            controller: _weight,
            decoration: const InputDecoration(labelText: 'Grade weight', hintText: 'e.g. 20%'),
            onChanged: (s) => i.weight = s.trim().isEmpty ? null : s.trim(),
          ),
        ),
      ]),
      const SizedBox(height: 16),
      TextField(
        controller: _notes,
        minLines: 2,
        maxLines: 6,
        decoration: const InputDecoration(labelText: 'Notes', alignLabelWithHint: true),
        onChanged: (s) => i.notes = s.trim().isEmpty ? null : s,
      ),
      if (i.id != null && widget.store.subtasks(i.id!).isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('Steps', style: vText(14, 20, weight: FontWeight.w600, color: v.textTitle)),
        for (final s in widget.store.subtasks(i.id!))
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: s.done,
            title: Text(s.title, style: vText(14, 20, color: s.done ? v.textMuted : v.textStrong)),
            subtitle: s.dueAt == null ? null : Text(whenLabel(s), style: vText(12, 16, color: v.textMuted)),
            onChanged: (_) async {
              await widget.store.toggleDone(s);
              if (mounted) setState(() {});
            },
          ),
      ],
    ]);
  }
}

Future<void> deletePlannerItem(BuildContext context, PlannerStore store, PlannerItem item) async {
  final steps = item.id == null ? 0 : store.subtasks(item.id!).length;
  final ok = await confirm(context,
      title: 'Delete "${item.title}"?',
      body: steps > 0 ? 'Its $steps step${steps == 1 ? '' : 's'} will be deleted too.' : 'This can\'t be undone.',
      action: 'Delete');
  if (!ok) return;
  try {
    await store.remove(item);
  } catch (e) {
    if (context.mounted) toast(context, e.toString());
    store.load();
  }
}

// ---- proposals: capture inbox and "plan this" ------------------------------------------------------------------

/// Checkbox list of proposed items. The user can untick or edit each before saving.
class _ProposalReview extends StatefulWidget {
  final PlannerStore store;
  final List<PlannerItem> items;
  final Set<int> keep;
  const _ProposalReview({required this.store, required this.items, required this.keep});

  @override
  State<_ProposalReview> createState() => _ProposalReviewState();
}

class _ProposalReviewState extends State<_ProposalReview> {
  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (widget.items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text('No dates or tasks found.', style: vText(14, 20, color: v.textMuted)),
      );
    }
    return Column(children: [
      for (final (n, item) in widget.items.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Material(
            color: v.tonal,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () async {
                final edited = await editPlannerItem(context, widget.store, item, save: false);
                if (edited != null) setState(() => widget.items[n] = edited);
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Checkbox(
                    value: widget.keep.contains(n),
                    onChanged: (b) => setState(() => b == true ? widget.keep.add(n) : widget.keep.remove(n)),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(item.title, style: vText(15, 20, color: v.textStrong)),
                        const SizedBox(height: 4),
                        Wrap(spacing: 8, runSpacing: 4, children: [
                          if (widget.store.course(item.notebookId) != null)
                            CourseTag(widget.store.course(item.notebookId)!),
                          Text(
                              [
                                kindStyle(item.kind).label,
                                whenLabel(item),
                                if (item.weight != null) item.weight!,
                                if (item.effortMin != null) '~${item.effortMin} min',
                              ].join(' · '),
                              style: vText(13, 18, color: v.textMuted)),
                        ]),
                        if (item.notes != null) ...[
                          const SizedBox(height: 4),
                          Text(item.notes!, maxLines: 3, overflow: TextOverflow.ellipsis,
                              style: vText(13, 18, color: v.text)),
                        ],
                      ]),
                    ),
                  ),
                  Icon(Icons.edit_outlined, size: 18, color: v.iconMuted),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }
}

Future<void> _saveProposals(BuildContext context, PlannerStore store, List<PlannerItem> items, Set<int> keep) async {
  final chosen = [for (final (n, i) in items.indexed) if (keep.contains(n)) i];
  try {
    await store.saveAll(chosen);
    if (context.mounted) toast(context, 'Added ${chosen.length} item${chosen.length == 1 ? '' : 's'}');
  } catch (e) {
    if (context.mounted) toast(context, e.toString());
  }
}

/// "Plan this": ask the model for steps before the deadline, then confirm them.
Future<void> planItem(BuildContext context, PlannerStore store, PlannerItem item) async {
  List<PlannerItem>? steps;
  String? error;
  var started = false;
  final keep = <int>{};
  await showAdaptiveSheet<void>(
    context,
    title: 'Plan "${item.title}"',
    body: (c) => StatefulBuilder(builder: (c, setState) {
      if (steps == null && error == null) {
        if (!started) {
          started = true;
          store.plan(item).then((r) {
          steps = r;
          keep.addAll(List.generate(r.length, (n) => n));
          if (c.mounted) setState(() {});
          }, onError: (e) {
            error = e.toString();
            if (c.mounted) setState(() {});
          });
        }
        return const _Thinking('Spreading the work over the days before the deadline…');
      }
      if (error != null) return ErrorBox(message: error!);
      return _ProposalReview(store: store, items: steps!, keep: keep);
    }),
    actions: (c) => [
      TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
      FilledButton(
        onPressed: () async {
          if (steps == null) return;
          Navigator.pop(c);
          await _saveProposals(context, store, steps!, keep);
        },
        child: const Text('Add steps'),
      ),
    ],
  );
}

class _Thinking extends StatelessWidget {
  final String text;
  const _Thinking(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Row(children: [
          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 16),
          Expanded(child: Text(text, style: vText(14, 20, color: context.v.textMuted))),
        ]),
      );
}

/// Capture inbox: paste text, attach or drop a PDF/image/text file, or paste a screenshot. The model proposes
/// items; the user ticks the ones to keep.
Future<void> showCaptureDialog(BuildContext context, PlannerStore store,{String initial="",String? filename,Uint8List? bytes}) =>
    showDialog(context: context, builder: (_) => _CaptureDialog(store: store,initial:initial,filename:filename,bytes:bytes));

class _CaptureDialog extends StatefulWidget {
  final PlannerStore store;
  final String initial;final String? filename;final Uint8List? bytes;
  const _CaptureDialog({required this.store,required this.initial,this.filename,this.bytes});

  @override
  State<_CaptureDialog> createState() => _CaptureDialogState();
}

class _CaptureDialogState extends State<_CaptureDialog> {
  static const _exts = ['pdf', 'png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif', 'txt', 'md', 'ics', 'csv', 'html'];
  late final _text=TextEditingController(text:widget.initial);
  late String? _fileName=widget.filename;
  late Uint8List? _bytes=widget.bytes;
  bool _busy = false, _dragging = false;
  String? _error;
  List<PlannerItem>? _found;
  final _keep = <int>{};

  void _setFile(String name, Uint8List bytes) {
    final ext = name.split('.').last.toLowerCase();
    if (!_exts.contains(ext)) {
      setState(() => _error = 'Unsupported file type: .$ext');
      return;
    }
    setState(() {
      _fileName = name;
      _bytes = bytes;
      _error = null;
    });
  }

  Future<void> _pick() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: _exts);
    if (files.isEmpty) return;
    _setFile(files.first.name, await files.first.readAsBytes());
  }

  Future<bool> _paste() async {
    try {
      final files = await Pasteboard.files();
      if (files.isNotEmpty) {
        _setFile(files.first.split(RegExp(r'[\\/]')).last, await File(files.first).readAsBytes());
        return true;
      }
      final img = await Pasteboard.image;
      if (img != null && img.isNotEmpty) {
        _setFile('screenshot.png', img);
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> _run() async {
    if (_text.text.trim().isEmpty && _bytes == null) {
      setState(() => _error = 'Paste some text or attach a file first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final found = await widget.store.capture(text: _text.text, filename: _fileName, bytes: _bytes);
      setState(() {
        _found = found;
        _keep
          ..clear()
          ..addAll(List.generate(found.length, (n) => n));
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final reviewing = _found != null;

    final input = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Paste an assignment brief, an announcement, a syllabus or a timetable. You can also attach a PDF or a '
          'screenshot. Nothing is saved until you confirm.',
          style: vText(14, 20, color: v.textMuted)),
      const SizedBox(height: 16),
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyV, control: true): () async {
            if (!await _paste()) {
              final d = await Clipboard.getData(Clipboard.kTextPlain);
              if (d?.text != null) {
                final sel = _text.selection;
                final t = _text.text;
                final s = sel.isValid ? sel.start : t.length, e = sel.isValid ? sel.end : t.length;
                _text.value = TextEditingValue(
                    text: t.replaceRange(s, e, d!.text!), selection: TextSelection.collapsed(offset: s + d.text!.length));
              }
            }
          },
        },
        child: TextField(
          controller: _text,
          minLines: narrow ? 8 : 6,
          maxLines: 14,
          decoration: const InputDecoration(hintText: 'Paste text here (Ctrl+V also pastes screenshots)'),
        ),
      ),
      const SizedBox(height: 12),
      DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (d) async {
          setState(() => _dragging = false);
          if (d.files.isNotEmpty) _setFile(d.files.first.name, await d.files.first.readAsBytes());
        },
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _dragging ? v.primaryTonal.withValues(alpha: .3) : v.tonal,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _dragging ? v.primary : v.outline),
          ),
          child: Row(children: [
            Icon(_fileName == null ? Icons.upload_file_outlined : Icons.description_outlined, color: v.iconMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(_fileName ?? (narrow ? 'Attach a PDF or image' : 'Drop a PDF or image here, or'),
                  overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.textStrong)),
            ),
            if (_fileName != null)
              IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() {
                        _fileName = null;
                        _bytes = null;
                      }))
            else
              TextButton(onPressed: _pick, child: const Text('Choose file')),
          ]),
        ),
      ),
    ]);

    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (_error != null) ErrorBox(message: _error!),
      if (_busy) const _Thinking('Reading it and finding deadlines, exams and events…'),
      if (!_busy && !reviewing) input,
      if (!_busy && reviewing) ...[
        Text(
            _found!.isEmpty
                ? 'Nothing with a date was found.'
                : 'Found ${_found!.length}. Untick anything you don\'t want, or tap one to fix it.',
            style: vText(14, 20, color: v.textMuted)),
        const SizedBox(height: 12),
        _ProposalReview(store: widget.store, items: _found!, keep: _keep),
      ],
    ]);

    final actions = <Widget>[
      if (reviewing && !_busy)
        TextButton(onPressed: () => setState(() => _found = null), child: const Text('Back')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      if (!reviewing)
        FilledButton.icon(
          onPressed: _busy ? null : _run,
          icon: const Icon(Icons.auto_awesome_outlined, size: 18),
          label: const Text('Find dates'),
        )
      else
        FilledButton(
          onPressed: _busy || _keep.isEmpty
              ? null
              : () async {
                  final nav = Navigator.of(context);
                  await _saveProposals(context, widget.store, _found!, _keep);
                  nav.pop();
                },
          child: Text('Add ${_keep.length}'),
        ),
    ];

    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: v.bg,
        child: Scaffold(
          backgroundColor: v.bg,
          appBar: AppBar(
            backgroundColor: v.bg,
            surfaceTintColor: Colors.transparent,
            leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
            title: const Text('Capture'),
          ),
          body: SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: body)),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Wrap(alignment: WrapAlignment.end, spacing: 8, children: actions),
            ),
          ),
        ),
      );
    }
    return AlertDialog(
      title: const Text('Capture'),
      content: SizedBox(width: 600, child: SingleChildScrollView(child: body)),
      actions: actions,
    );
  }
}

// ---- calendar feeds ------------------------------------------------------------------------------------------

/// Calendar links (ICS / webcal): the school's calendar export, Lexue (Moodle) "Export calendar", etc.
Future<void> showFeedsDialog(BuildContext context, PlannerStore store) async {
  store.loadFeeds().catchError((e) {
    if (context.mounted) toast(context, e.toString());
  });
  final form = GlobalKey<FormState>();
  var name = '', url = '';
  String? course;
  var kind = 'event';
  var busy = false;
  await showAdaptiveSheet<void>(
    context,
    title: 'Calendar links',
    body: (c) => ListenableBuilder(
      listenable: store,
      builder: (c, _) => StatefulBuilder(builder: (c, setState) {
        final v = c.v;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
              'Add a calendar link (ICS or webcal) and the server keeps its events in your planner, re-checking every '
              'few hours. On Lexue: Calendar → Export calendar → Get calendar URL.',
              style: vText(14, 20, color: v.textMuted)),
          const SizedBox(height: 12),
          for (final f in store.feeds)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.link_rounded, color: v.iconMuted),
              title: Text(f.name, style: vText(15, 20, color: v.textStrong)),
              subtitle: Text(
                  f.lastError != null
                      ? f.lastError!
                      : '${f.itemCount} events · synced ${relTime(f.lastSynced)}'
                          '${store.course(f.notebookId) != null ? ' · ${store.course(f.notebookId)!.title}' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: vText(12, 16, color: f.lastError != null ? v.error : v.textMuted)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'Sync now',
                  icon: const Icon(Icons.sync_rounded),
                  onPressed: () async {
                    try {
                      final r = await store.syncFeed(f.id);
                      if (c.mounted) toast(c, '${r['added']} added, ${r['changed']} changed, ${r['removed']} removed');
                    } catch (e) {
                      if (c.mounted) toast(c, e.toString());
                    }
                  },
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (await confirm(c,
                        title: 'Remove "${f.name}"?', body: 'Its events are removed from the planner too.', action: 'Remove')) {
                      await store.removeFeed(f.id);
                    }
                  },
                ),
              ]),
            ),
          const Divider(height: 32),
          if (!Api.I.canSendSchoolCredentials)
            const Text('Use HTTPS to add a calendar link.')
          else ...[
            Text('Add a link', style: vText(15, 20, weight: FontWeight.w600, color: v.textTitle)),
            const SizedBox(height: 12),
            Form(
              key: form,
              child: Column(children: [
                TextFormField(onChanged: (v) => name = v, enabled: !busy,
                    decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Lexue deadlines')),
                const SizedBox(height: 12),
                TextFormField(onChanged: (v) => url = v, enabled: !busy, autocorrect: false, enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Link', hintText: 'https://… or webcal://…')),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<String?>(
                  initialValue: course,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Course'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('No course')),
                    for (final nb in store.courses)
                      DropdownMenuItem(value: nb.id, child: Text(nb.title, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (id) => setState(() => course = id),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: kind,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Events are'),
                  items: [
                    for (final k in plannerKinds) DropdownMenuItem(value: k, child: Text(kindStyle(k).label)),
                  ],
                  onChanged: (k) => setState(() => kind = k ?? 'event'),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        if (url.trim().isEmpty) return;
                        setState(() => busy = true);
                        try {
                          final r = await store.addFeed(
                              name.trim().isEmpty ? 'Calendar' : name.trim(), url.trim(),
                              notebookId: course, kind: kind);
                          name = url = '';
                          form.currentState?.reset();
                          if (c.mounted) toast(c, r['error']?.toString() ?? 'Added ${r['added'] ?? 0} events');
                        } catch (e) {
                          if (c.mounted) toast(c, e.toString());
                        }
                        if (c.mounted) setState(() => busy = false);
                      },
                icon: busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add, size: 18),
                label: const Text('Add link'),
              ),
            ),
          ],
        ]);
      }),
    ),
    actions: (c) => [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
  );
}
