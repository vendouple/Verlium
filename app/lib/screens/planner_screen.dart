import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/models.dart';
import '../state/planner_store.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/notebook_icon.dart';
import '../widgets/planner_dialogs.dart';
import '../widgets/planner_widgets.dart';

/// One to-do list and calendar across every course: Today, All tasks and Calendar.
class PlannerScreen extends StatefulWidget {
  final PlannerStore? store;
  final int initialTab;
  final String? initialCourse; // open filtered to one notebook
  const PlannerScreen({super.key, this.store, this.initialTab = 0, this.initialCourse});

  @override
  State<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends State<PlannerScreen> with SingleTickerProviderStateMixin {
  late final PlannerStore store = widget.store ?? PlannerStore();
  late final TabController _tabs = TabController(length: 3, vsync: this, initialIndex: widget.initialTab);
  late String? _course = widget.initialCourse; // filter: notebook id, or null for every course
  bool _showDone = false;

  @override
  void initState() {
    super.initState();
    store.load();
    _tabs.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  List<PlannerItem> get _visible => store.items
      .where((i) => i.parentId == null || _tabs.index == 2)
      .where((i) => _course == null || i.notebookId == _course)
      .toList()
    ..sort(PlannerStore.byDate);

  Future<void> _add() => editPlannerItem(context, store, PlannerItem(notebookId: _course, dueAt: today()));

  Future<void> _capture() => showCaptureDialog(context, store);

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final w = MediaQuery.sizeOf(context).width;
    final narrow = w < 600;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          backgroundColor: v.bg,
          surfaceTintColor: Colors.transparent,
          titleSpacing: 0,
          title: Text('Planner', style: vText(22, 28, color: v.textTitle)),
          actions: [
            if (!narrow) ...[
              OutlinedButton.icon(
                onPressed: _capture,
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: const Text('Capture'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: v.primaryTonal, foregroundColor: v.onPrimaryTonal),
                onPressed: _add,
                icon: const Icon(Icons.add, size: 20),
                label: const Text('Add'),
              ),
            ],
            IconButton(
              tooltip: 'Calendar links',
              icon: const Icon(Icons.link_rounded),
              onPressed: () => showFeedsDialog(context, store),
            ),
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh_rounded), onPressed: store.load),
            const SizedBox(width: 8),
          ],
          bottom: TabBar(
            controller: _tabs,
            isScrollable: !narrow,
            tabAlignment: narrow ? TabAlignment.fill : TabAlignment.start,
            dividerColor: v.divider,
            labelStyle: vText(15, 20, weight: FontWeight.w500),
            tabs: const [Tab(text: 'Today'), Tab(text: 'All tasks'), Tab(text: 'Calendar')],
          ),
        ),
        floatingActionButton: narrow
            ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                FloatingActionButton.small(
                  heroTag: 'capture',
                  tooltip: 'Capture from text, a PDF or a screenshot',
                  backgroundColor: v.panel,
                  onPressed: _capture,
                  child: const Icon(Icons.auto_awesome_outlined),
                ),
                const SizedBox(height: 12),
                FloatingActionButton(
                  heroTag: 'add',
                  tooltip: 'Add',
                  backgroundColor: v.primaryTonal,
                  foregroundColor: v.onPrimaryTonal,
                  onPressed: _add,
                  child: const Icon(Icons.add),
                ),
              ])
            : null,
        body: Column(children: [
          _CourseFilter(
            store: store,
            selected: _course,
            onSelected: (id) => setState(() => _course = id),
            trailing: _tabs.index == 1
                ? FilterChip(
                    label: const Text('Show done'),
                    selected: _showDone,
                    onSelected: (b) => setState(() => _showDone = b),
                  )
                : null,
          ),
          if (store.error != null) ErrorBox(message: store.error!, onRetry: store.load),
          if (store.loading && store.items.isEmpty) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: TabBarView(controller: _tabs, children: [
              _TodayTab(store: store, items: _visible, onAdd: _add, onCapture: _capture),
              _AllTab(store: store, items: _visible.where((i) => _showDone || !i.done).toList()),
              PlannerCalendar(store: store, items: _visible),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _CourseFilter extends StatelessWidget {
  final PlannerStore store;
  final String? selected;
  final ValueChanged<String?> onSelected;
  final Widget? trailing;
  const _CourseFilter({required this.store, required this.selected, required this.onSelected, this.trailing});

  @override
  Widget build(BuildContext context) {
    if (store.courses.isEmpty && trailing == null) return const SizedBox(height: 8);
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          ChoiceChip(label: const Text('All courses'), selected: selected == null, onSelected: (_) => onSelected(null)),
          for (final c in store.courses) ...[
            const SizedBox(width: 8),
            ChoiceChip(
              avatar: NotebookIcon(c, size: 14),
              label: Text(c.title, overflow: TextOverflow.ellipsis),
              selected: selected == c.id,
              onSelected: (_) => onSelected(selected == c.id ? null : c.id),
            ),
          ],
          if (trailing != null) ...[const SizedBox(width: 16), trailing!],
        ],
      ),
    );
  }
}

/// Overdue, today, the next 7 days and exam countdowns.
class _TodayTab extends StatelessWidget {
  final PlannerStore store;
  final List<PlannerItem> items;
  final VoidCallback onAdd, onCapture;
  const _TodayTab({required this.store, required this.items, required this.onAdd, required this.onCapture});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final t = today();
    final open = items.where((i) => !i.done).toList();
    final overdue = open.where((i) => isOverdue(i)).toList();
    final now = items.where((i) => occursOn(i, t) && !isOverdue(i)).toList();
    final week = open
        .where((i) => i.dueAt != null && dayOf(i.dueAt!).isAfter(t) && dayOf(i.dueAt!).isBefore(t.add(const Duration(days: 8))))
        .toList();
    final exams = open
        .where((i) => i.kind == 'exam' && i.dueAt != null && !dayOf(i.dueAt!).isBefore(t))
        .take(4)
        .toList();
    final undated = open.where((i) => i.dueAt == null && i.isDeadline).toList();

    if (items.isEmpty && !store.loading) {
      return PlannerEmpty(onAdd: onAdd, onCapture: onCapture);
    }
    return PlannerList(children: [
      if (exams.isNotEmpty) ...[
        const SectionHeader('Exams coming up'),
        Wrap(spacing: 12, runSpacing: 12, children: [
          for (final e in exams) ExamCountdown(store: store, item: e),
        ]),
        const SizedBox(height: 8),
      ],
      if (overdue.isNotEmpty) ...[
        SectionHeader('Overdue', color: v.error, count: overdue.length),
        for (final i in overdue) PlannerTile(store: store, item: i, showDate: true),
      ],
      SectionHeader('Today · ${DateFormat('EEEE d MMMM').format(t)}', count: now.length),
      if (now.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: Text('Nothing due today.', style: vText(14, 20, color: v.textMuted)),
        ),
      for (final i in now) PlannerTile(store: store, item: i),
      if (week.isNotEmpty) ...[
        SectionHeader('Next 7 days', count: week.length),
        for (final i in week) PlannerTile(store: store, item: i, showDate: true),
      ],
      if (undated.isNotEmpty) ...[
        SectionHeader('No date', count: undated.length),
        for (final i in undated) PlannerTile(store: store, item: i),
      ],
    ]);
  }
}

/// Everything, grouped by day.
class _AllTab extends StatelessWidget {
  final PlannerStore store;
  final List<PlannerItem> items;
  const _AllTab({required this.store, required this.items});

  @override
  Widget build(BuildContext context) {
    final groups = <DateTime?, List<PlannerItem>>{};
    for (final i in items) {
      groups.putIfAbsent(i.dueAt == null ? null : dayOf(i.dueAt!), () => []).add(i);
    }
    final keys = groups.keys.whereType<DateTime>().toList()..sort();
    if (items.isEmpty) {
      return Center(child: Text('No items yet.', style: vText(15, 20, color: context.v.textMuted)));
    }
    return PlannerList(children: [
      for (final d in keys) ...[
        SectionHeader(dayLabel(d), count: groups[d]!.length, color: isPastDay(d) ? context.v.textMuted : null),
        for (final i in groups[d]!) PlannerTile(store: store, item: i),
      ],
      if (groups[null] != null) ...[
        SectionHeader('No date', count: groups[null]!.length),
        for (final i in groups[null]!) PlannerTile(store: store, item: i),
      ],
    ]);
  }
}
