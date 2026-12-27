import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../state/planner_store.dart';
import '../state/study.dart';
import '../widgets/common.dart';

class LexueScreen extends StatefulWidget {
  final PlannerStore planner;
  const LexueScreen(this.planner, {super.key});
  @override
  State<LexueScreen> createState() => _LexueState();
}

class _LexueState extends State<LexueScreen> {
  final token = TextEditingController();
  final selected = <Json>{};
  List<Json> courses = [], files = [], tasks = [];
  int? course;
  String? destination;
  String info = '';
  bool busy = false, seen = false;

  @override
  void dispose() {
    token.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      info = '';
      busy = true;
    });
    try {
      await fn();
    } catch (e) {
      info = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<Json> call([String? resource]) async => await Api.I.post('/study/lexue', {
    'token': token.text.trim(),
    'course': ?course,
    if (resource != null) ...{'resource': resource, 'notebook': destination},
  }) as Json;

  Future<void> browse(int? id) => run(() async {
    if (token.text.trim().isEmpty) throw Exception('Enter a Lexue web service token.');
    selected.clear();
    files = [];
    tasks = [];
    course = id;
    seen = false;
    final result = await call();
    if (id == null) {
      courses = List<Json>.from(result['courses']);
      if (courses.isEmpty) info = 'No courses are available through this token.';
      return;
    }
    files = List<Json>.from(result['files']);
    tasks = List<Json>.from(result['assignments']);
    final blocked = result['unavailable'] as List;
    if (blocked.isNotEmpty) info = 'Access unavailable for ${blocked.join(', ')}.';
    if (files.isEmpty && tasks.isEmpty && info.isEmpty) info = 'No supported files or assignments in this course.';
    seen = true;
  });

  bool existing(Json task) => widget.planner.items.any((i) => i.notes == task['notes']);

  Future<void> save() => run(() async {
    final assignments = tasks.where((t) => selected.contains(t) && !existing(t)).toList();
    final resources = files.where(selected.contains).toList();
    var copies = 0, duplicates = 0;
    if (!await confirm(
          context,
          title: 'Import selection?',
          body:
              'Add ${assignments.length} assignments to the planner and index ${resources.length} files in the selected notebook?',
          action: 'Import',
        ) ||
        !mounted) {
      return;
    }
    await widget.planner.saveAll([
      for (final t in assignments) PlannerItem.fromJson({...t, 'notebook_id': destination}),
    ]);
    selected.removeAll(assignments);
    for (final file in resources) {
      if (!mounted) return;
      final result = await call(file['id']);
      if (result['duplicate'] == true) {
        duplicates++;
      } else {
        copies++;
      }
      selected.remove(file);
    }
    info = 'Added ${assignments.length} assignments and $copies files. Skipped $duplicates existing files.';
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Import from Lexue')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                'Use a web service token issued by lexue.bit.edu.cn if your school enables Moodle web services. Verlium uses it for this import and does not store it. You can also import a calendar link or a downloaded file.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: token,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                enabled: !busy,
                onChanged: (_) => setState(() {
                  courses = [];
                  course = null;
                  tasks = [];
                  files = [];
                  selected.clear();
                  seen = false;
                  info = '';
                }),
                decoration: const InputDecoration(labelText: 'Web service token', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              OutlinedButton(onPressed: busy ? null : () => browse(null), child: const Text('List my courses')),
              if (courses.isNotEmpty)
                DropdownButtonFormField<int>(
                  key: ValueKey(course),
                  initialValue: course,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Lexue course'),
                  items: [
                    for (final c in courses)
                      DropdownMenuItem(
                        value: c['id'] as int,
                        child: Text(c['title'], overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: busy ? null : browse,
                ),
              if (seen)
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: destination,
                  decoration: const InputDecoration(labelText: 'Destination notebook'),
                  items: [
                    for (final n in widget.planner.courses)
                      DropdownMenuItem(
                        value: n.id,
                        child: Text(n.title, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: busy ? null : (v) => setState(() => destination = v),
                ),
              if (seen && widget.planner.courses.isEmpty) const Text('Create a notebook first.'),
              if (busy) const LinearProgressIndicator(),
              if (info.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Text(info)),
              for (final row in [...tasks, ...files])
                Builder(
                  builder: (context) {
                    final deadline = row['due_at'] == null ? null : DateTime.tryParse(row['due_at'])?.toLocal();
                    final task = row['kind'] == 'assignment';
                    final skipped = task && existing(row);
                    final large = !task && (row['bytes'] ?? 0) > 25 * 1024 * 1024;
                    return CheckboxListTile(
                      title: Text(row['title']),
                      subtitle: Text(
                        skipped
                            ? 'Already in planner'
                            : large
                            ? 'Over 25 MB'
                            : task
                            ? (deadline == null ? 'Assignment' : DateFormat.yMMMd().add_jm().format(deadline))
                            : 'Course file',
                      ),
                      value: selected.contains(row),
                      onChanged: busy || skipped || large
                          ? null
                          : (v) => setState(() {
                              if (v == true) {
                                selected.add(row);
                              } else {
                                selected.remove(row);
                              }
                            }),
                    );
                  },
                ),
              if (seen)
                FilledButton(
                  onPressed: busy || destination == null || selected.isEmpty ? null : save,
                  child: Text('Import selected (${selected.length})'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
