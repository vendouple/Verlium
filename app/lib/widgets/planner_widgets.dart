import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/models.dart';
import '../state/planner_store.dart';
import '../theme.dart';
import 'common.dart';
import 'planner_dialogs.dart';

// ---- dates ---------------------------------------------------------------------------------------------------

DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime today() => dayOf(DateTime.now());
bool isPastDay(DateTime d) => dayOf(d).isBefore(today());

/// The item's last day: the end of a multi-day event/holiday/term, otherwise its own day.
DateTime? lastDay(PlannerItem i) => i.endAt != null ? dayOf(i.endAt!) : (i.dueAt == null ? null : dayOf(i.dueAt!));

bool occursOn(PlannerItem i, DateTime day) {
  if (i.dueAt == null) return false;
  final start = dayOf(i.dueAt!);
  return !day.isBefore(start) && !day.isAfter(lastDay(i)!);
}

/// Open work whose deadline has passed. Events, classes and holidays are never "overdue".
bool isOverdue(PlannerItem i) {
  if (i.done || i.dueAt == null || !(i.isDeadline || i.kind == 'exam')) return false;
  return i.allDay ? dayOf(i.dueAt!).isBefore(today()) : i.dueAt!.isBefore(DateTime.now());
}

String dayLabel(DateTime d) {
  final t = today();
  final diff = dayOf(d).difference(t).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  if (diff > 1 && diff < 7) return DateFormat('EEEE').format(d);
  return DateFormat(d.year == t.year ? 'EEE d MMM' : 'EEE d MMM y').format(d);
}

String whenLabel(PlannerItem i, {bool withDate = true}) {
  if (i.dueAt == null) return 'No date';
  final parts = <String>[];
  if (withDate) parts.add(dayLabel(i.dueAt!));
  if (!i.allDay) {
    final t = DateFormat.Hm().format(i.dueAt!);
    parts.add(i.endAt != null && dayOf(i.endAt!) == dayOf(i.dueAt!) ? '$t–${DateFormat.Hm().format(i.endAt!)}' : t);
  }
  if (i.endAt != null && dayOf(i.endAt!) != dayOf(i.dueAt!)) parts.add('until ${dayLabel(i.endAt!)}');
  return parts.join(' · ');
}

String countdown(DateTime d) {
  final n = dayOf(d).difference(today()).inDays;
  if (n <= 0) return 'Today';
  if (n == 1) return 'Tomorrow';
  return 'in $n days';
}

// ---- kinds ---------------------------------------------------------------------------------------------------

class KindStyle {
  final String label;
  final IconData icon;
  final Color dark, light;
  const KindStyle(this.label, this.icon, this.dark, this.light);
  Color of(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? dark : light;
}

const kindStyles = {
  'task': KindStyle('Task', Icons.check_circle_outline, Color(0xFF8AB4F8), Color(0xFF1A73E8)),
  'assignment': KindStyle('Assignment', Icons.assignment_outlined, Color(0xFF76A0FF), Color(0xFF2E64DE)),
  'exam': KindStyle('Exam', Icons.school_outlined, Color(0xFFF872B9), Color(0xFFC43D92)),
  'event': KindStyle('Event', Icons.event_outlined, Color(0xFF3FDDA0), Color(0xFF0AAC6E)),
  'class': KindStyle('Class', Icons.co_present_outlined, Color(0xFFA47DFF), Color(0xFF6858C7)),
  'holiday': KindStyle('Holiday', Icons.beach_access_outlined, Color(0xFFECDF77), Color(0xFFB06000)),
  'term': KindStyle('Term', Icons.date_range_outlined, Color(0xFF4DD2E1), Color(0xFF167F9B)),
};

KindStyle kindStyle(String kind) => kindStyles[kind] ?? kindStyles['task']!;

// ---- layout pieces -------------------------------------------------------------------------------------------

class PlannerList extends StatelessWidget {
  final List<Widget> children;
  const PlannerList({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: ListView(
          padding: EdgeInsets.fromLTRB(w < 600 ? 8 : 24, 4, w < 600 ? 8 : 24, 120),
          children: children,
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  final String title;
  final int? count;
  final Color? color;
  const SectionHeader(this.title, {super.key, this.count, this.color});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
      child: Row(children: [
        Flexible(child: Text(title, style: vText(15, 20, weight: FontWeight.w600, color: color ?? v.textTitle))),
        if (count != null && count! > 0) ...[
          const SizedBox(width: 8),
          Text('$count', style: vText(13, 16, color: v.textMuted)),
        ],
      ]),
    );
  }
}

class CourseTag extends StatelessWidget {
  final Notebook course;
  const CourseTag(this.course, {super.key});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: v.tonal, borderRadius: BorderRadius.circular(999), border: Border.all(color: v.outline)),
      child: Text('${course.emoji ?? '📓'} ${course.title}',
          maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(12, 16, color: v.textStrong)),
    );
  }
}

/// One planner row: done checkbox (or kind icon for events), title, course, time, steps and actions.
class PlannerTile extends StatelessWidget {
  final PlannerStore store;
  final PlannerItem item;
  final bool showDate;
  const PlannerTile({super.key, required this.store, required this.item, this.showDate = false});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final ks = kindStyle(item.kind);
    final course = store.course(item.notebookId);
    final steps = item.id == null ? const <PlannerItem>[] : store.subtasks(item.id!);
    final overdue = isOverdue(item);
    final checkable = item.isDeadline || item.kind == 'exam';
    final meta = <String>[
      if (item.dueAt != null) whenLabel(item, withDate: showDate),
      if (item.kind != 'task') ks.label,
      if (item.weight != null) item.weight!,
      if (item.effortMin != null) '~${_dur(item.effortMin!)}',
      if (steps.isNotEmpty) '${steps.where((s) => s.done).length}/${steps.length} steps',
    ].where((s) => s.isNotEmpty).toList();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => editPlannerItem(context, store, item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 44,
              height: 40,
              child: checkable
                  ? Checkbox(
                      value: item.done,
                      activeColor: ks.of(context),
                      shape: const CircleBorder(),
                      onChanged: (_) => store.toggleDone(item).catchError((e) {
                        if (context.mounted) toast(context, e.toString());
                      }),
                    )
                  : Icon(ks.icon, size: 22, color: ks.of(context)),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item.title,
                      style: vText(15, 20,
                              weight: item.priority >= 3 ? FontWeight.w600 : FontWeight.w400,
                              color: item.done ? v.textMuted : v.textStrong)
                          .copyWith(decoration: item.done ? TextDecoration.lineThrough : null)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    if (course != null) CourseTag(course),
                    if (meta.isNotEmpty)
                      Text(meta.join(' · '), style: vText(13, 18, color: overdue ? v.error : v.textMuted)),
                    if (item.priority >= 3) Icon(Icons.flag_rounded, size: 16, color: v.error),
                    if (item.origin == 'feed') Icon(Icons.sync_rounded, size: 14, color: v.iconMuted),
                  ]),
                ]),
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, size: 20, color: v.iconMuted),
              onSelected: (a) async {
                if (a == 'plan') {
                  await planItem(context, store, item);
                } else if (a == 'delete') {
                  await deletePlannerItem(context, store, item);
                }
              },
              itemBuilder: (_) => [
                if (item.isDeadline || item.kind == 'exam')
                  const PopupMenuItem(value: 'plan', child: MenuRow(Icons.auto_awesome_outlined, 'Plan this')),
                const PopupMenuItem(value: 'delete', child: MenuRow(Icons.delete_outline, 'Delete')),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}

String _dur(int min) => min < 60 ? '$min min' : (min % 60 == 0 ? '${min ~/ 60} h' : '${min ~/ 60} h ${min % 60} min');

class ExamCountdown extends StatelessWidget {
  final PlannerStore store;
  final PlannerItem item;
  const ExamCountdown({super.key, required this.store, required this.item});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final c = kindStyle('exam').of(context);
    final course = store.course(item.notebookId);
    return SizedBox(
      width: 220,
      child: Material(
        color: v.tonal,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () => editPlannerItem(context, store, item),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(countdown(item.dueAt!), style: vText(22, 28, weight: FontWeight.w600, color: c)),
              const SizedBox(height: 6),
              Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: vText(15, 20, color: v.textStrong)),
              const SizedBox(height: 4),
              Text([if (course != null) course.title, whenLabel(item)].join(' · '),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(12, 16, color: v.textMuted)),
            ]),
          ),
        ),
      ),
    );
  }
}

class PlannerEmpty extends StatelessWidget {
  final VoidCallback onAdd, onCapture;
  const PlannerEmpty({super.key, required this.onAdd, required this.onCapture});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.event_note_outlined, size: 48, color: v.iconMuted),
            const SizedBox(height: 16),
            Text('Everything due, in one place', style: vText(20, 28, color: v.textTitle), textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
                'Paste an assignment brief, drop a syllabus PDF or a screenshot of a group chat, and Verlium finds the '
                'deadlines and exams for you to confirm.',
                textAlign: TextAlign.center,
                style: vText(14, 20, color: v.textMuted)),
            const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
              FilledButton.icon(
                  onPressed: onCapture, icon: const Icon(Icons.auto_awesome_outlined, size: 18), label: const Text('Capture')),
              OutlinedButton.icon(onPressed: onAdd, icon: const Icon(Icons.add, size: 18), label: const Text('Add by hand')),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ---- calendar ------------------------------------------------------------------------------------------------

/// Month grid with a dot per item and the selected day's list. Side by side on wide screens.
class PlannerCalendar extends StatefulWidget {
  final PlannerStore store;
  final List<PlannerItem> items;
  const PlannerCalendar({super.key, required this.store, required this.items});

  @override
  State<PlannerCalendar> createState() => _PlannerCalendarState();
}

class _PlannerCalendarState extends State<PlannerCalendar> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _day = today();

  List<PlannerItem> _on(DateTime d) => widget.items.where((i) => occursOn(i, d)).toList()..sort(PlannerStore.byDate);

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 900;
      final grid = _MonthGrid(
        month: _month,
        selected: _day,
        itemsOn: _on,
        onMonth: (m) => setState(() => _month = m),
        onDay: (d) => setState(() => _day = d),
      );
      final dayItems = _on(_day);
      final list = [
        SectionHeader(DateFormat('EEEE d MMMM').format(_day), count: dayItems.length),
        if (dayItems.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Row(children: [
              Text('Nothing on this day.', style: vText(14, 20, color: v.textMuted)),
              const Spacer(),
              TextButton.icon(
                onPressed: () => editPlannerItem(context, widget.store, PlannerItem(dueAt: _day)),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add'),
              ),
            ]),
          ),
        for (final i in dayItems) PlannerTile(store: widget.store, item: i),
      ];
      if (wide) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 3, child: SingleChildScrollView(child: grid)),
            const SizedBox(width: 24),
            Expanded(flex: 2, child: ListView(padding: const EdgeInsets.only(bottom: 120), children: list)),
          ]),
        );
      }
      return ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 120), children: [grid, ...list]);
    });
  }
}

class _MonthGrid extends StatelessWidget {
  final DateTime month, selected;
  final List<PlannerItem> Function(DateTime) itemsOn;
  final ValueChanged<DateTime> onMonth, onDay;
  const _MonthGrid(
      {required this.month, required this.selected, required this.itemsOn, required this.onMonth, required this.onDay});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final first = DateTime(month.year, month.month);
    final lead = (first.weekday + 6) % 7; // Monday first
    final start = first.subtract(Duration(days: lead));
    final days = DateTime(month.year, month.month + 1, 0).day;
    final weeks = ((lead + days) / 7).ceil();
    final t = today();
    return Column(children: [
      Row(children: [
        Expanded(
          child: Text(DateFormat('MMMM y').format(month),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: vText(18, 24, weight: FontWeight.w500, color: v.textTitle)),
        ),
        IconButton(
            tooltip: 'Previous month',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => onMonth(DateTime(month.year, month.month - 1))),
        TextButton(
            onPressed: () {
              onMonth(DateTime(t.year, t.month));
              onDay(t);
            },
            child: const Text('Today')),
        IconButton(
            tooltip: 'Next month',
            icon: const Icon(Icons.chevron_right),
            onPressed: () => onMonth(DateTime(month.year, month.month + 1))),
      ]),
      const SizedBox(height: 4),
      Row(children: [
        for (final d in const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'])
          Expanded(child: Center(child: Text(d, style: vText(12, 16, color: v.textMuted)))),
      ]),
      const SizedBox(height: 4),
      for (var w = 0; w < weeks; w++)
        Row(children: [
          for (var d = 0; d < 7; d++)
            Expanded(
              child: Builder(builder: (context) {
                final day = DateTime(start.year, start.month, start.day + w * 7 + d);
                final inMonth = day.month == month.month;
                final items = itemsOn(day);
                final isSel = day == selected;
                final isToday = day == t;
                return Padding(
                  padding: const EdgeInsets.all(2),
                  child: Material(
                    color: isSel ? v.primaryTonal : Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => onDay(day),
                      child: Container(
                        height: 56,
                        decoration: isToday && !isSel
                            ? BoxDecoration(
                                borderRadius: BorderRadius.circular(14), border: Border.all(color: v.primary, width: 1.5))
                            : null,
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Text('${day.day}',
                              style: vText(14, 18,
                                  weight: isToday ? FontWeight.w600 : FontWeight.w400,
                                  color: isSel
                                      ? v.onPrimaryTonal
                                      : inMonth
                                          ? v.textStrong
                                          : v.textMuted)),
                          const SizedBox(height: 4),
                          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            for (final i in items.take(4))
                              Container(
                                width: 6,
                                height: 6,
                                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                                decoration: BoxDecoration(
                                    color: kindStyle(i.kind).of(context).withValues(alpha: i.done ? .35 : 1),
                                    shape: BoxShape.circle),
                              ),
                          ]),
                        ]),
                      ),
                    ),
                  ),
                );
              }),
            ),
        ]),
    ]);
  }
}

// ---- home screen strip ---------------------------------------------------------------------------------------

/// "Due soon" on the home screen: overdue work and the next 7 days, with a link to the planner.
class DueSoonStrip extends StatelessWidget {
  final PlannerStore store;
  final VoidCallback onOpen;
  const DueSoonStrip({super.key, required this.store, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final t = today();
    final soon = store.items
        .where((i) =>
            i.parentId == null &&
            !i.done &&
            i.dueAt != null &&
            (i.isDeadline || i.kind == 'exam') &&
            dayOf(i.dueAt!).isBefore(t.add(const Duration(days: 8))))
        .toList()
      ..sort(PlannerStore.byDate);
    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
      decoration: BoxDecoration(color: v.tonal, borderRadius: BorderRadius.circular(28)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.event_note_outlined, size: 20, color: v.iconMuted),
          const SizedBox(width: 8),
          Expanded(child: Text('Due soon', style: vText(17, 24, weight: FontWeight.w500, color: v.textTitle))),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: onOpen,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              visualDensity: VisualDensity.standard,
            ),
            iconAlignment: IconAlignment.end,
            icon: const Icon(Icons.chevron_right_rounded, size: 18),
            label: const Text('Open planner'),
          ),
        ]),
        const SizedBox(height: 4),
        if (soon.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            child: Text(
                store.items.isEmpty
                    ? 'No deadlines yet. Open the planner to capture them from a brief, a PDF or a screenshot.'
                    : 'Nothing due in the next 7 days.',
                style: vText(14, 20, color: v.textMuted)),
          ),
        for (final i in soon.take(5)) PlannerTile(store: store, item: i, showDate: true),
        if (soon.length > 5)
          Padding(
            padding: const EdgeInsets.only(left: 8, top: 4),
            child: Text('+${soon.length - 5} more', style: vText(13, 18, color: v.textMuted)),
          ),
      ]),
    );
  }
}


/// Home-screen reminders (2.0.0): planner items whose reminder time has come. Checks every minute while it's on
/// screen; "Got it" marks one as shown, "Done" ticks it off.
class RemindersCard extends StatefulWidget {
  final PlannerStore store;
  const RemindersCard({super.key, required this.store});

  @override
  State<RemindersCard> createState() => _RemindersCardState();
}

class _RemindersCardState extends State<RemindersCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.store.loadReminders();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => widget.store.loadReminders());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final list = widget.store.reminders;
        return AnimatedSize(
          duration: VMotion.medium,
          curve: VMotion.effects,
          alignment: Alignment.topCenter,
          child: list.isEmpty
              ? const SizedBox(width: double.infinity)
              : Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                  decoration: BoxDecoration(color: v.amberFill, borderRadius: BorderRadius.circular(28)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      ExpressiveBadge(icon: Icons.notifications_active_rounded, color: v.amber, size: 40),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(list.length == 1 ? 'Reminder' : '${list.length} reminders',
                            style: vDisplay(18, 24, color: v.textTitle)),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    for (final r in list)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(children: [
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(r.title, style: vText(15, 20, weight: FontWeight.w600, color: v.textStrong)),
                              if (r.dueAt != null)
                                Text(
                                    'Due ${r.allDay ? DateFormat('EEE d MMM').format(r.dueAt!) : DateFormat('EEE d MMM, HH:mm').format(r.dueAt!)}',
                                    style: vText(12, 16, color: v.text)),
                            ]),
                          ),
                          TextButton(
                            onPressed: () async {
                              await widget.store.toggleDone(r);
                              await widget.store.dismissReminder(r);
                            },
                            child: const Text('Done'),
                          ),
                          IconButton(tooltip:'Snooze 15 minutes',icon:const Icon(Icons.snooze_outlined),onPressed:()async{
                              final draft=PlannerItem.fromJson(r.toJson())..remindAt=DateTime.now().add(const Duration(minutes:15));
                              await widget.store.save(draft);
                              await widget.store.loadReminders();
                            }),
                          FilledButton.tonal(
                            onPressed: () => widget.store.dismissReminder(r),
                            child: const Text('Got it'),
                          ),
                        ]),
                      ),
                  ]),
                ),
        );
      },
    );
  }
}
