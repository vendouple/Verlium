import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/screens/planner_screen.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/planner_widgets.dart';

/// A store with fixed data and no network.
class FakePlannerStore extends PlannerStore {
  FakePlannerStore(List<PlannerItem> list, List<Notebook> nbs) {
    items = list;
    courses = nbs;
  }

  @override
  Future<void> load() async => notifyListeners();
}

DateTime _d(int addDays, [int h = 0, int m = 0]) {
  final t = today().add(Duration(days: addDays));
  return DateTime(t.year, t.month, t.day, h, m);
}

FakePlannerStore _store() {
  final calc = Notebook.fromJson({'id': 'nb1', 'title': 'Calculus', 'emoji': '📐'});
  return FakePlannerStore([
    PlannerItem(id: 'a', title: 'Problem set 4', kind: 'assignment', notebookId: 'nb1', dueAt: _d(0, 23, 59),
        allDay: false, priority: 3, weight: '10%'),
    PlannerItem(id: 'b', title: 'Read chapter 2.5', dueAt: _d(-2)),
    PlannerItem(id: 'c', title: 'Linear algebra midterm', kind: 'exam', dueAt: _d(5, 9), allDay: false),
    PlannerItem(id: 'd', title: 'Lab report', kind: 'assignment', dueAt: _d(3)),
    PlannerItem(id: 'e', title: 'Outline', parentId: 'd', dueAt: _d(1)),
    PlannerItem(id: 'f', title: 'Winter break', kind: 'holiday', dueAt: _d(20), endAt: _d(40)),
  ], [calc]);
}

Widget _app(Widget child) => MaterialApp(theme: buildTheme(Brightness.dark), home: child);

void main() {
  test('planner dates: all-day stays a calendar day, timed values are UTC', () {
    expect(plannerDate('2026-12-01'), DateTime(2026, 12, 1));
    expect(plannerDate('2026-12-01T15:30:00Z'), DateTime.utc(2026, 12, 1, 15, 30).toLocal());
    expect(plannerApiDate(DateTime(2026, 12, 1), true), '2026-12-01');
    final local = DateTime(2026, 12, 1, 23, 59);
    expect(plannerApiDate(local, false), local.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+Z$'), 'Z'));
    expect(localNowIso(DateTime(2026, 11, 28, 14, 3)), matches(RegExp(r'^2026-11-28T14:03:00[+-]\d\d:\d\d$')));
  });

  test('item JSON round trip and overdue rules', () {
    final i = PlannerItem.fromJson({
      'id': 'x', 'title': 'T', 'kind': 'assignment', 'due_at': '2026-12-01', 'all_day': true, 'priority': 2,
    });
    final back = PlannerItem.fromJson(i.toJson());
    expect(back.dueAt, DateTime(2026, 12, 1));
    expect(back.allDay, isTrue);
    expect(isOverdue(PlannerItem(title: 'old', dueAt: _d(-1))), isTrue);
    expect(isOverdue(PlannerItem(title: 'party', kind: 'event', dueAt: _d(-1))), isFalse);
    expect(isOverdue(PlannerItem(title: 'done', dueAt: _d(-1), status: 'done')), isFalse);
    expect(occursOn(PlannerItem(title: 'break', kind: 'holiday', dueAt: _d(1), endAt: _d(3)), _d(2)), isTrue);
  });

  for (final (name, size) in [('phone', const Size(390, 844)), ('desktop', const Size(1400, 900))]) {
    testWidgets('planner renders on $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = _store();
      await tester.pumpWidget(_app(PlannerScreen(store: store)));
      await tester.pumpAndSettle();

      expect(find.text('Overdue'), findsOneWidget);
      expect(find.text('Read chapter 2.5'), findsOneWidget);
      expect(find.text('Problem set 4'), findsOneWidget);
      expect(find.text('Exams coming up'), findsOneWidget);
      expect(find.text('in 5 days'), findsOneWidget);
      expect(find.text('Outline'), findsNothing); // subtasks only show inside their parent / the calendar
      if (size.width < 600) {
        expect(find.byType(FloatingActionButton), findsNWidgets(2));
      } else {
        expect(find.text('Capture'), findsOneWidget);
      }

      await tester.tap(find.text('All tasks'));
      await tester.pumpAndSettle();
      expect(find.text('Lab report'), findsOneWidget);
      expect(find.textContaining('0/1 steps'), findsOneWidget);

      await tester.tap(find.text('Calendar'));
      await tester.pumpAndSettle();
      expect(find.text('Today'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, size) in [('phone', const Size(390, 844)), ('desktop', const Size(1400, 900))]) {
    testWidgets('editor and capture dialogs open on $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app(PlannerScreen(store: _store())));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Problem set 4'));
      await tester.pumpAndSettle();
      expect(find.text('Edit item'), findsOneWidget);
      expect(find.text('Plan this'), findsOneWidget);
      expect(find.text('Priority'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      if (size.width < 600) {
        await tester.tap(find.byTooltip('Capture from text, a PDF or a screenshot'));
      } else {
        await tester.tap(find.text('Capture'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Find dates'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('due soon strip lists upcoming work', (tester) async {
    final store = _store();
    await tester.pumpWidget(_app(Scaffold(body: SingleChildScrollView(
        child: DueSoonStrip(store: store, onOpen: () {})))));
    await tester.pumpAndSettle();
    expect(find.text('Due soon'), findsOneWidget);
    expect(find.text('Lab report'), findsOneWidget);
    expect(find.text('Winter break'), findsNothing);
  });
}
