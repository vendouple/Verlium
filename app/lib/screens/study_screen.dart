import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../state/planner_store.dart';
import '../state/study.dart';
import '../widgets/common.dart';
import '../widgets/study_desk.dart';
import '../widgets/rich_content.dart';
import 'practice_screen.dart';
import 'library_screen.dart';

class StudyStrip extends StatefulWidget {
  final PlannerStore planner;
  const StudyStrip(this.planner, {super.key});
  @override
  State<StudyStrip> createState() => _StudyStripState();
}

class _StudyStripState extends State<StudyStrip> {
  late Future<List<Json>> attempts = Study.attempts();
  Future<Json?> recent() async {
    if (!Api.I.configured) return null;
    try {
      return (await Api.I.get('/study/lessons', {'latest': 'true'}) as List).firstOrNull as Json?;
    } catch (_) {
      return null;
    }
  }

  late Future<Json?> latest = recent();
  Future<void> open(int tab, [Json? resume]) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => StudyScreen(widget.planner, tab, resume: resume)),
    );
    if (mounted) {
      setState(() {
        attempts = Study.attempts();
        latest = recent();
      });
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: attempts,
    builder: (context, snap) {
      final reviews = Review.schedule(snap.data ?? []);
      final due = reviews.where((r) => !r.due.isAfter(DateTime.now())).length;
      final weak = reviews.where((r) => r.streak == 0).map((r) => r.data['topic']).toSet();
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                DateFormat('EEEE, d MMMM').format(DateTime.now()),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              Text(
                due > 0 ? '$due questions due for review' : 'What are you working on?',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              if (weak.isNotEmpty) Text('Revisit ${weak.take(3).join(' · ')}'),
              ListenableBuilder(
                listenable: widget.planner,
                builder: (context, _) {
                  final next =
                      widget.planner.items
                          .where(
                            (i) =>
                                i.status == 'open' &&
                                i.kind == 'class' &&
                                i.dueAt != null &&
                                i.dueAt!.isAfter(DateTime.now()),
                          )
                          .toList()
                        ..sort((a, b) => a.dueAt!.compareTo(b.dueAt!));
                  if (next.isEmpty) return const SizedBox.shrink();
                  return Text(
                    'Next class · ${DateFormat.MMMd().add_jm().format(next.first.dueAt!)} · ${next.first.title}',
                  );
                },
              ),
              FutureBuilder(
                future: latest,
                builder: (context, data) {
                  final row = data.data;
                  if (row == null) return const SizedBox.shrink();
                  return TextButton.icon(
                    onPressed: () => open(0, row),
                    icon: const Icon(Icons.history),
                    label: Text(
                      'Continue · ${row['title'] ?? 'Last conversation'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: () => open(due > 0 ? 1 : 0),
                    icon: Icon(due > 0 ? Icons.replay : Icons.auto_awesome_outlined),
                    label: Text(due > 0 ? 'Review now' : 'Ask across courses'),
                  ),
                  for (final (i, name) in ['Assistant', 'Review', 'Practice & exams', 'Library'].indexed)
                    if (i != (due > 0 ? 1 : 0)) OutlinedButton(onPressed: () => open(i), child: Text(name)),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class StudyScreen extends StatefulWidget {
  final PlannerStore planner;
  final int initial;
  final Json? resume;
  const StudyScreen(this.planner, this.initial, {this.resume, super.key});
  @override
  State<StudyScreen> createState() => _StudyState();
}

class _StudyState extends State<StudyScreen> {
  late int tab = widget.initial;
  String? course, source, error;
  final input = TextEditingController(), scope = TextEditingController();
  List<Json> attempts = [], sources = [], chat = [];
  String lessonId = const Uuid().v4();

  final scroll = ScrollController();
  final focus = FocusNode();
  final partial = ValueNotifier<String>('');
  TutorReply? reply;
  String pending = '';

  void toLatest() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && tab == 0 && scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
  });

  Future<void> restore(Json preview) async {
    final row = await Api.I.get('/study/lessons/${preview['id']}');
    if (!mounted) return;
    lessonId = row['id'];
    chat = List<Json>.from(row['payload']['chat']);
    input.clear();
    toLatest();
  }

  Future<void> openHistory() => run(() async {
    final rows = List<Json>.from(await Api.I.get('/study/lessons', {'notebook_id': ?course}));
    if (!mounted) return;
    final row = await showDialog<Json>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Study conversations'),
        children: [
          if (rows.isEmpty) const ListTile(title: Text('No saved conversations for this course.')),
          for (final r in rows)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, r),
              child: Text(r['title'] ?? 'Untitled', maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
        ],
      ),
    );
    if (row != null && mounted) await restore(row);
  });
  bool busy = false, paper = false, timed = false;
  int minutes = 30, count = 5, filter = 0;
  String difficulty = 'mixed';
  final revealed = <String>{};
  List<Json> get selected => attempts.where((r) => course == null || r['notebook_id'] == course).toList();
  @override
  void initState() {
    super.initState();
    reload();
    final recent = widget.resume;
    if (recent != null) {
      course = recent['notebook_id'];
      run(() async {
        await restore(recent);
        if (course != null) await loadSources(course!);
      });
    }
  }

  @override
  void dispose() {
    reply?.stop();
    partial.dispose();
    focus.dispose();
    scroll.dispose();
    input.dispose();
    scope.dispose();
    super.dispose();
  }

  Future<void> reload() async {
    final data = await Study.attempts();
    if (mounted) setState(() => attempts = data);
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> choose(String? id) async {
    setState(() {
      course = id;
      source = null;
      sources = [];
      chat = [];
      lessonId = const Uuid().v4();
    });
    if (id != null) await run(() => loadSources(id));
  }

  Future<void> loadSources(String id) async {
    sources = List<Json>.from(await Api.I.get('/notebooks/$id/sources'))
        .where((s) => s['status'] == 'ready')
        .toList();
  }

  Iterable<Json> historyBefore(int index) sync* {
    for (final m in chat.take(index)) {
      yield {'role': 'user', 'content': m['q']};
      yield {'role': 'assistant', 'content': m['content']};
    }
  }

  Future<void> ask(String mode) => run(() async {
    final continuing = mode == 'continue';
    final query = continuing ? 'Continue where you left off.' : input.text.trim();
    if (query.isEmpty && mode != 'formula') throw Exception('Enter a question first.');
    final history = TutorReply.history(historyBefore(chat.length));
    final weak = Review.schedule(selected).where((r) => r.streak == 0).map((r) => r.data['topic']).toSet();
    final request = reply = TutorReply();
    pending = query.isEmpty ? 'Formula sheet' : query;
    if (!continuing) input.clear();
    toLatest();
    try {
      final result = await request.send(
        {
          'course': course,
          'mode': mode,
          'now': localNowIso(),
          'question': query.isEmpty ? 'Make a formula sheet' : query,
          'history': history,
          if (mode == 'ask' && weak.isNotEmpty) 'focus': 'Recent review topics: ${weak.take(10).join(", ")}',
        },
        (text) {
          if (mounted) partial.value = text;
        },
      );
      if (!mounted) return;
      error = request.error;
      if (result['content'].toString().isEmpty) {
        if (!continuing && input.text.isEmpty) input.text = query;
        return;
      }
      if (continuing) {
        chat.last = {
          ...chat.last,
          'content': '${chat.last['content']}${result['content']}',
          'truncated': result['truncated'] == true,
        };
      } else {
        chat.add({...result, 'q': pending});
      }
    } finally {
      if (mounted) {
        setState(() {
          partial.value = '';
          reply = null;
          pending = '';
        });
      }
    }
    try {
      await Study.put('lesson', {'title': chat.first['q'], 'chat': chat}, course: course, id: lessonId);
    } catch (_) {
      error = 'Conversation saved in this session only. Check server connectivity.';
    }
  });

  Future<void> upload() => run(() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    final material = await Api.I.upload('/study/worksheet', file.name, await file.readAsBytes());
    if (!mounted) return;
    source = null;
    scope.text = material['text'];
  });

  Future<void> start() => run(() async {
    final weak = Review.schedule(selected)
        .where((r) => r.streak == 0)
        .take(12)
        .map((r) => r.data['question'])
        .join('\n');
    if (paper && source == null && scope.text.trim().isEmpty) {
      throw Exception('Select a paper or paste the questions.');
    }
    final result = await Api.I.post('/study/tutor', {
      'course': course,
      'source': source,
      'mode': paper ? 'paper' : 'practice',
      'difficulty': difficulty,
      'count': count,
      'question': paper
          ? 'Extract the original problems. ${scope.text}'
          : 'Focus: ${scope.text}. Previous mistakes: $weak',
    });
    if (!mounted) return;
    final questions = List<Json>.from(result['questions']);
    if (paper) {
      final keep = List<bool>.filled(questions.length, true);
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
          builder: (c, update) => AlertDialog(
            title: const Text('Choose questions'),
            content: SizedBox(
              width: 620,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, q) in questions.indexed)
                    CheckboxListTile(
                      value: keep[i],
                      onChanged: (v) => update(() => keep[i] = v == true),
                      title: Text(
                        '${q["label"] ?? i + 1}. ${q["question"]}',
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
              FilledButton(
                onPressed: keep.contains(true) ? () => Navigator.pop(c, true) : null,
                child: const Text('Begin'),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;
      for (var i = keep.length - 1; i >= 0; i--) {
        if (!keep[i]) questions.removeAt(i);
      }
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PracticeScreen(questions, course, timed ? minutes : 0)),
    );
    await reload();
  });

  Widget assistant(double height) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: busy ? null : openHistory,
            icon: const Icon(Icons.history),
            label: const Text('History'),
          ),
          TextButton.icon(
            onPressed: busy
                ? null
                : () => setState(() {
                    chat = [];
                    lessonId = const Uuid().v4();
                    input.clear();
                  }),
            icon: const Icon(Icons.add),
            label: const Text('New chat'),
          ),
        ],
      ),
      for (final (index, m) in chat.indexed) ...[
        Text(m['q'], style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        StudyPassage(
          '$lessonId:$index',
          m['content'],
          background: m['q'],
          history: historyBefore(index),
        ),
        if (course != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => run(() async {
                await Api.I.post('/notebooks/$course/notes', {'title': m['q'], 'content': m['content']});
                if (mounted) toast(context, 'Note saved');
              }),
              icon: const Icon(Icons.note_add_outlined),
              label: const Text('Save to course'),
            ),
          ),
        const Divider(),
      ],
      if (chat.isEmpty && pending.isEmpty) ...[
        Text('What would you like to understand?', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        const Text('Bring a question, share your attempt, or tell me where you got stuck.'),
        const SizedBox(height: 16),
        Wrap(
          spacing: 6,
          children: [
            for (final q in [
              'Walk me through an example',
              'Plan my week around deadlines',
              'What should I revise tonight?',
              'Connect ideas across my courses',
            ])
              ActionChip(
                label: Text(q),
                onPressed: () {
                  input.text = q;
                  focus.requestFocus();
                },
              ),
          ],
        ),
      ],
      if (chat.lastOrNull?['truncated'] == true && reply == null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.play_arrow_outlined),
            label: const Text('Continue answer'),
            onPressed: busy ? null : () => ask('continue'),
          ),
        ),
      if (reply != null)
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: (height - 180).clamp(80.0, 720.0)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(pending, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              ValueListenableBuilder(
                valueListenable: partial,
                builder: (context, text, _) =>
                    text.isEmpty ? const LinearProgressIndicator() : SelectionArea(child: RichContent(data: text)),
              ),
            ],
          ),
        ),
    ],
  );

  Widget composer() {
    void submit() {
      if (!busy && input.text.trim().isNotEmpty) ask('ask');
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            Text(
              error!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter): submit,
              const SingleActivator(LogicalKeyboardKey.numpadEnter): submit,
            },
            child: TextField(
              controller: input,
              focusNode: focus,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => submit(),
              decoration: InputDecoration(
                hintText: chat.isEmpty ? 'Ask a question' : 'Ask a follow-up',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                prefixIcon: PopupMenuButton<String>(
                  enabled: !busy,
                  tooltip: 'Study tools',
                  icon: const Icon(Icons.add_circle_outline),
                  onSelected: ask,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'research', child: Text('Research the web')),
                    PopupMenuItem(value: 'formula', child: Text('Formula sheet')),
                  ],
                ),
                suffixIcon: reply == null
                    ? IconButton(
                        onPressed: busy ? null : submit,
                        tooltip: 'Send',
                        icon: const Icon(Icons.arrow_upward),
                      )
                    : IconButton(
                        onPressed: reply!.stop,
                        tooltip: 'Stop answering',
                        icon: const Icon(Icons.stop_rounded),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget practice() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, label: Text('Adaptive practice')),
          ButtonSegment(value: true, label: Text('Past paper')),
        ],
        selected: {paper},
        onSelectionChanged: (s) => setState(() => paper = s.first),
      ),
      const SizedBox(height: 16),
      if (sources.isNotEmpty)
        DropdownButtonFormField<String>(
          key: ValueKey((course, source)),
          isExpanded: true,
          initialValue: source ?? '',
          decoration: const InputDecoration(labelText: 'Course material'),
          items: [
            const DropdownMenuItem(value: '', child: Text('Selected sources')),
            for (final s in sources)
              DropdownMenuItem<String>(value: s['id'], child: Text(s['title'] ?? 'Untitled')),
          ],
          onChanged: (id) => setState(() => source = id == '' ? null : id),
        ),
      if (paper)
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: busy ? null : upload,
            icon: const Icon(Icons.attach_file),
            label: const Text('Read a PDF or photo'),
          ),
        ),
      if (paper)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text(
            'Choose a processed paper from your notebook or paste the questions below. Check the numbering before submitting.',
          ),
        ),
      TextField(
        controller: scope,
        minLines: 2,
        maxLines: 12,
        decoration: InputDecoration(
          labelText: paper ? 'Questions' : 'Topics to practise',
          border: const OutlineInputBorder(),
        ),
      ),
      if (!paper) ...[
        DropdownButtonFormField<String>(
          initialValue: difficulty,
          decoration: const InputDecoration(labelText: 'Difficulty'),
          items: [
            for (final d in ['mixed', 'introductory', 'intermediate', 'advanced'])
              DropdownMenuItem(value: d, child: Text(d)),
          ],
          onChanged: (d) => setState(() => difficulty = d!),
        ),
        Text('$count questions'),
        Slider(
          value: count.toDouble(),
          min: 1,
          max: 30,
          divisions: 29,
          onChanged: (v) => setState(() => count = v.round()),
        ),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Timed exam'),
        subtitle: const Text('Hints and solutions unlock after submission.'),
        value: timed,
        onChanged: (v) => setState(() => timed = v),
      ),
      if (timed) ...[
        Text('$minutes minutes'),
        Slider(
          value: minutes.toDouble(),
          min: 5,
          max: 180,
          divisions: 35,
          onChanged: (v) => setState(() => minutes = v.round()),
        ),
      ],
      FilledButton(onPressed: busy ? null : start, child: Text(timed ? 'Start exam' : 'Build problem set')),
    ],
  );

  Widget review() {
    final rows = selected;
    final schedule = Review.schedule(rows);
    final topics = <String, List<int>>{};
    for (final r in rows) {
      final p = r['payload'];
      (topics[p['topic'].toString()] ??= []).add(p['percent'] as int);
    }
    final filtered = schedule.where((r) => filter == 0 ? !r.due.isAfter(DateTime.now()) : r.missed);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final (j, t) in ['Due', 'Mistakes', 'Progress', 'History'].indexed)
              ChoiceChip(label: Text(t), selected: j == filter, onSelected: (_) => setState(() => filter = j)),
          ],
        ),
        const SizedBox(height: 12),
        if (rows.isEmpty) const Text('Answer a quiz, rate a flashcard or check a practice problem to begin.'),
        if (filter < 2 && rows.isNotEmpty && filtered.isEmpty)
          Text(filter == 0 ? 'All caught up.' : 'No missed questions.'),
        if (filter == 2) ...[
          const Text('Readiness estimate · average credit on the last 10 attempts per topic'),
          for (final t in topics.entries)
            Builder(
              builder: (_) {
                final last = t.value.take(10);
                final avg = last.reduce((a, b) => a + b) / last.length;
                return ListTile(
                  title: Text(t.key),
                  subtitle: LinearProgressIndicator(value: avg / 100),
                  trailing: Text('${avg.round()}% · ${t.value.length} tries'),
                );
              },
            ),
        ],
        if (filter == 3)
          for (final row in rows)
            ExpansionTile(
              title: Text(row['payload']['question']),
              subtitle: Text(
                '${row['payload']['percent']}% · ${DateFormat.yMMMd().add_jm().format(DateTime.parse(row['payload']['at']).toLocal())}',
              ),
              children: [
                ListTile(
                  title: Text(row['payload']['given'] ?? ''),
                  subtitle: StudyPassage(
                    'history:${row["id"]}',
                    row['payload']['answer'],
                    background: row['payload']['question'],
                  ),
                ),
              ],
            ),
        if (filter < 2)
          for (final r in filtered)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${r.data['topic']} · ${r.streak} correct in a row · ${DateFormat.MMMd().format(r.due)}'),
                    const SizedBox(height: 10),
                    StudyPassage('review:${r.row["id"]}', r.data['question']),
                    if (!revealed.contains(r.row['id']))
                      TextButton(
                        onPressed: () => setState(() => revealed.add(r.row['id'])),
                        child: const Text('Reveal answer'),
                      )
                    else ...[
                      const Divider(),
                      StudyPassage('answer:${r.row["id"]}', r.data['answer'], background: r.data['question']),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final ok in [false, true])
                            FilledButton.tonal(
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                      await Study.log(
                                        r.row['notebook_id'],
                                        r.data['topic'],
                                        r.data['question'],
                                        r.data['answer'],
                                        ok,
                                      );
                                      await reload();
                                    }),
                              child: Text(ok ? 'Remembered' : 'Again'),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(['Study assistant', 'Review', 'Practice & exams', 'Library'][tab])),
    bottomNavigationBar: NavigationBar(
      selectedIndex: tab,
      onDestinationSelected: (v) => setState(() {
        tab = v;
        error = null;
      }),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.auto_awesome_outlined), label: 'Ask'),
        NavigationDestination(icon: Icon(Icons.history_edu), label: 'Review'),
        NavigationDestination(icon: Icon(Icons.timer_outlined), label: 'Practice'),
        NavigationDestination(icon: Icon(Icons.library_books_outlined), label: 'Library'),
      ],
    ),
    body: SafeArea(
      child: StudyDesk(
        course: course,
        pageIndex: tab,
        key: ValueKey((course, lessonId)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: LayoutBuilder(
              builder: (context, bounds) => Column(
                children: [
                  Expanded(
                    child: ListView(
                      controller: tab == 0 ? scroll : null,
                      key: PageStorageKey((course, tab, lessonId)),
                      padding: const EdgeInsets.all(20),
                      children: [
                        ListenableBuilder(
                          listenable: widget.planner,
                          builder: (context, _) => DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: widget.planner.courses.any((n) => n.id == course) ? course ?? '' : '',
                            decoration: const InputDecoration(labelText: 'Course'),
                            items: [
                              const DropdownMenuItem(value: '', child: Text('All courses')),
                              for (final n in widget.planner.courses)
                                DropdownMenuItem(value: n.id, child: Text(n.title)),
                            ],
                            onChanged: busy ? null : (v) => choose(v == '' ? null : v),
                          ),
                        ),
                        const SizedBox(height: 18),
                        if (busy && reply == null) const LinearProgressIndicator(),
                        if (error != null && tab != 0)
                          Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                        switch (tab) {
                          0 => assistant(bounds.maxHeight),
                          1 => review(),
                          2 => practice(),
                          _ => LibraryPanel(course, widget.planner, key: ValueKey(course)),
                        },
                      ],
                    ),
                  ),
                  if (tab == 0) composer(),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
