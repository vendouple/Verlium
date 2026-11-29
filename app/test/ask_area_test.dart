// 1.3.1: the "ask about this part" box (move, resize, scroll while dragging) and Select all in the right-click menu.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/notebook_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/chat_panel.dart';
import 'package:verlium/widgets/rich_content.dart';

void main() {
  testWidgets('the box can be drawn, resized and confirmed', (t) async {
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Rect? done;
    var called = false;
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(
        body: ListView(children: [
          SizedBox(
            height: 1500,
            child: SnipOverlay(onDone: (r) {
              called = true;
              done = r;
            }),
          ),
        ]),
      ),
    ));
    expect(find.text('Drag over the part you want to ask about'), findsOneWidget);

    // Draw 100,100 → 300,200.
    await t.dragFrom(const Offset(100, 100), const Offset(200, 100));
    await t.pumpAndSettle();
    expect(find.text('Ask about this'), findsOneWidget);
    expect(called, isFalse); // nothing is asked until you confirm

    // Drag the bottom-right corner further out.
    await t.dragFrom(const Offset(300, 200), const Offset(50, 40));
    await t.pumpAndSettle();
    // Move the whole box by its middle.
    await t.dragFrom(const Offset(200, 160), const Offset(60, 0)); // past the pan slop
    await t.pumpAndSettle();

    await t.tap(find.text('Ask about this'));
    expect(called, isTrue);
    expect(done!.left, closeTo(160, 1));
    expect(done!.top, closeTo(100, 1));
    expect(done!.right, closeTo(410, 1));
    expect(done!.bottom, closeTo(240, 1));
  });

  testWidgets('dragging near the bottom of the chat scrolls it', (t) async {
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final scroll = ScrollController();
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(
        body: ListView(controller: scroll, children: [
          SizedBox(height: 2000, child: SnipOverlay(onDone: (_) {})),
        ]),
      ),
    ));
    final g = await t.startGesture(const Offset(100, 200));
    await g.moveTo(const Offset(150, 400));
    await g.moveTo(const Offset(150, 590)); // inside the bottom edge zone
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(50));
    await g.up();
    await t.pumpAndSettle();
    expect(find.text('Ask about this'), findsOneWidget);
  });

  testWidgets('right-click Select all takes just that answer and offers Ask about this', (t) async {
    t.view.physicalSize = const Size(1100, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final store = NotebookStore('nb1')
      ..loading = false
      ..notebook = Notebook.fromJson({'id': 'nb1', 'title': 'LA', 'summary': ''})
      ..sources = [
        Source.fromJson({'id': 's1', 'notebook_id': 'nb1', 'kind': 'pdf', 'title': 'Book', 'status': 'ready'}),
      ]
      ..messages.addAll([
        ChatMessage(id: 'u1', role: 'user', content: 'Solve it'),
        ChatMessage(id: 'a1', role: 'assistant', content: 'First answer paragraph.'),
        ChatMessage(id: 'u2', role: 'user', content: 'And this one'),
        ChatMessage(id: 'a2', role: 'assistant', content: 'Second answer paragraph.'),
      ]);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(body: ChatPanel(store: store)),
    ));
    await t.pumpAndSettle();

    await t.tap(find.byType(RichContent).last, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Select all'), findsOneWidget);
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    expect(find.byType(AskChip), findsOneWidget);
  });
}
