import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../api/api.dart';
import '../state/study.dart';
import '../widgets/study_desk.dart';
import '../widgets/common.dart';

/// Solutions are requested independently. The timer is derived from a deadline
/// so a suspended mobile app never grants extra exam time.
class PracticeScreen extends StatefulWidget {
  final List<Json> questions;
  final String? course;
  final int minutes;
  const PracticeScreen(this.questions, this.course, this.minutes, {super.key});
  @override
  State<PracticeScreen> createState() => _PracticeState();
}

class _PracticeState extends State<PracticeScreen> {
  final session = const Uuid().v4();
  late final deadline = DateTime.now().add(Duration(minutes: widget.minutes));
  late final answers = [for (final _ in widget.questions) TextEditingController()];
  final solutions = <int, Json>{}, grades = <int, Json>{};
  final hints = <int, int>{}, steps = <int, int>{};
  final revealed = <int>{};

  int i = 0;
  bool busy = false, submitted = false;
  String? error, submissionError;
  Timer? timer;
  bool get exam => widget.minutes > 0;
  Duration get remaining => deadline.difference(DateTime.now());
  @override
  void initState() {
    super.initState();
    if (exam) {
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (remaining.isNegative) {
          _finish();
        } else {
          setState(() {});
        }
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    for (final a in answers) {
      a.dispose();
    }
    super.dispose();
  }

  Future<Json> _call(String mode, String text) async =>
      await Api.I.post('/study/tutor', {'mode': mode, 'course': widget.course, 'question': text}) as Json;

  Future<void> _grade(int n) async {
    if (grades.containsKey(n)) return;
    final q = widget.questions[n];
    final given = answers[n].text.trim();
    if (given.isEmpty && !submitted) throw Exception('Write an answer or choose Teach the concept first.');
    if (given.isEmpty && !solutions.containsKey(n)) {
      solutions[n] = await _call('solve', q['question'].toString());
    }
    final result = given.isEmpty
        ? <String, dynamic>{'percent': 0, 'feedback': 'Unanswered.\n\n${solutions[n]!['answer']}'}
        : await _call('grade', 'Problem: ${q['question']}\nStudent work: $given');
    final score = result['percent'] as int;
    grades[n] = result;
    await Study.log(
      widget.course,
      q['topic']?.toString() ?? 'Practice',
      q['question'].toString(),
      solutions[n]?['answer']?.toString() ?? result['feedback'],
      score >= 80,
      given: given,
      percent: score,
      feedback: result['feedback'],
      session: session,
    );
  }

  Future<void> _work(Future<void> Function() job, {bool submitting = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      if (submitting) submissionError = null;
    });
    try {
      await job();
    } catch (e) {
      if (submitting) {
        submissionError = e.toString();
      } else {
        error = e.toString();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _finish() async {
    timer?.cancel();
    setState(() => submitted = true);
    await _work(() async {
      for (var n = 0; n < answers.length; n++) {
        if (!mounted) return;
        await _grade(n);
        if (mounted) setState(() {});
      }
      if (mounted) {
        await Study.put(
          'session',
          {
            'questions': widget.questions,
            'answers': answers.map((a) => a.text).toList(),
            'grades': [for (var j = 0; j < answers.length; j++) grades[j]],
            'minutes': widget.minutes,
          },
          course: widget.course,
          id: session,
        );
      }
    }, submitting: true);
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.questions[i], solution = solutions[i], grade = grades[i];
    final hs = solution?['hints'] is List ? solution!['hints'] as List : const [];
    final ss = solution?['steps'] is List ? solution!['steps'] as List : const [];
    final h = hints[i] ?? 0, s = steps[i] ?? 0;
    final canStudy = !exam || submitted;
    final background = 'Question ${q["label"] ?? i + 1}: ${q["question"]}\nMy work: ${answers[i].text}';
    final score = grades.values.fold<int>(0, (a, g) => a + (g['percent'] as int));
    return PopScope(
      canPop: submitted || !exam,
      onPopInvokedWithResult: (popped, _) async {
        if (!popped &&
            await confirm(
              context,
              title: 'Leave exam?',
              body: 'Unsubmitted answers will be lost.',
              action: 'Leave',
            ) &&
            context.mounted) {
          timer?.cancel();
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(exam ? 'Mock exam' : 'Problem set'),
          actions: [
            if (exam && !submitted)
              Padding(padding: const EdgeInsets.all(16), child: Text(remaining.toString().split('.').first)),
          ],
        ),
        body: SafeArea(
          child: StudyDesk(
            course: widget.course,
            questionIndex: i,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (submitted)
                      Text(
                        'Graded ${grades.length} / ${answers.length}'
                        '${grades.length == answers.length ? '  ·  ${(score / answers.length).round()}% overall' : ''}',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    if (busy) const LinearProgressIndicator(),
                    if (submissionError != null)
                      ListTile(
                        title: Text(submissionError!),
                        trailing: TextButton(onPressed: busy ? null : _finish, child: const Text('Retry')),
                      ),
                    if (error != null) ListTile(title: Text(error!)),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (var n = 0; n < answers.length; n++)
                          ChoiceChip(
                            selected: i == n,
                            label: Text(
                              '${widget.questions[n]['label'] ?? n + 1}${grades[n] == null ? '' : ' · ${grades[n]!['percent']}%'}',
                            ),
                            onSelected: busy
                                ? null
                                : (_) => setState(() {
                                    i = n;
                                    error = null;
                                  }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (solution?['concept'] != null)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: StudyPassage(
                            '$session:concept:$i',
                            solution!['concept'].toString(),
                            background: background,
                          ),
                        ),
                      ),
                    StudyPassage(
                      '$session:question:$i',
                      q['question'].toString(),
                      background: background,
                      enabled: canStudy,
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: answers[i],
                      readOnly: submitted || grade != null || busy,
                      minLines: 3,
                      maxLines: 12,
                      decoration: const InputDecoration(labelText: 'Your working', border: OutlineInputBorder()),
                    ),
                    if (grade != null)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('${grade['percent']}% · AI assessment'),
                        subtitle: StudyPassage(
                          '$session:grade:$i',
                          grade['feedback'].toString(),
                          background: background,
                        ),
                      ),
                    if (canStudy) ...[
                      for (final (j, hint) in hs.take(h).indexed)
                        ListTile(
                          leading: const Icon(Icons.lightbulb_outline),
                          title: StudyPassage('$session:hint:$i:$j', hint.toString(), background: background),
                        ),
                      for (final (j, step) in ss.take(s).indexed)
                        StudyPassage(
                          '$session:step:$i:$j',
                          step.toString(),
                          background: '$background\n${ss.take(j).join("\n")}',
                        ),
                      if (revealed.contains(i))
                        StudyPassage('$session:result:$i', solution!['answer'].toString(), background: background),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (!exam && !submitted && grade == null)
                          FilledButton(
                            onPressed: busy ? null : () => _work(() => _grade(i)),
                            child: const Text('Check my work'),
                          ),
                        if (canStudy && solution == null)
                          OutlinedButton(
                            onPressed: busy
                                ? null
                                : () => _work(() async {
                                    solutions[i] = await _call('solve', q['question'].toString());
                                  }),
                            child: const Text('Teach the concept'),
                          ),
                        if (solution != null) ...[
                          if (h < hs.length)
                            OutlinedButton(
                              onPressed: () => setState(() => hints[i] = h + 1),
                              child: const Text('Hint'),
                            ),
                          if (s < ss.length)
                            OutlinedButton(
                              onPressed: () => setState(() => steps[i] = s + 1),
                              child: const Text('Next step'),
                            ),
                          TextButton(
                            onPressed: () => setState(() => revealed.add(i)),
                            child: const Text('Full solution'),
                          ),
                        ],
                        if (i < answers.length - 1)
                          FilledButton.tonal(
                            onPressed: busy ? null : () => setState(() => i++),
                            child: const Text('Next'),
                          ),
                        if (!submitted)
                          OutlinedButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    if (await confirm(
                                          context,
                                          title: 'Submit all answers?',
                                          body: 'Blank answers receive zero. AI marks are estimates.',
                                          action: 'Submit',
                                        ) &&
                                        mounted &&
                                        !submitted) {
                                      await _finish();
                                    }
                                  },
                            child: const Text('Submit all'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
