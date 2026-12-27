import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/screens/notebook_screen.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/chat_extras.dart';
import 'package:verlium/widgets/chat_panel.dart';
import 'package:verlium/widgets/sources_panel.dart';
import 'package:verlium/widgets/studio_panel.dart';
import 'package:verlium/widgets/sub_chat.dart';

const _line = 'The turning point';
final _paragraph = List.filled(5, 'A tariff makes imports more expensive for local buyers.').join(' ');
final _answer = [...List.filled(5, _paragraph), _line, ...List.filled(6, _paragraph)].join('\n\n');

// Load the real notebook layout including both sidebars and its saved thread.
Future<http.Response> _notebook(http.Request request) async {
  final Object data = switch (request.url.path) {
    '/api/notebooks/n' => {'id': 'n', 'title': 'Economics'},
    '/api/notebooks/n/sources' => [
      {'id': 's', 'notebook_id': 'n', 'kind': 'pdf', 'title': 'Trade', 'status': 'ready'},
    ],
    '/api/notebooks/n/threads' => [
      {'id': 't', 'title': 'Tariffs'},
    ],
    '/api/threads/t/messages' => [
      {'id': 'q', 'role': 'user', 'content': 'How did the policy change?'},
      {'id': 'a', 'role': 'assistant', 'content': _answer},
    ],
    '/api/settings/index-models' => {},
    _ => [],
  };
  return http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
}

final _marker = find.text(_line, findRichText: true);
final _pane = find.byType(SubChatView);
final _draft = find.descendant(of: _pane, matching: find.byType(TextField));

Future<ScrollPosition> _openNotebook(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: const NotebookScreen(notebookId: 'n'),
    ),
  );
  await t.pumpAndSettle();
  if (width >= 1051) {
    expect(t.widget<SourcesPanel>(find.byType(SourcesPanel)).collapsed, isFalse);
    expect(t.widget<StudioPanel>(find.byType(StudioPanel)).collapsed, isFalse);
  }
  await t.enterText(
    find.descendant(of: find.byType(ChatPanel), matching: find.byType(TextField)),
    'Main draft',
  );
  await Scrollable.ensureVisible(t.element(_marker), alignment: .5);
  await t.pumpAndSettle();
  return Scrollable.of(t.element(_marker)).position;
}

Future<void> _selectPassage(WidgetTester t) async {
  final line = t.getTopLeft(_marker);
  final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
  final start = line + const Offset(5, -170);
  await mouse.down(start);
  for (var i = 1; i <= 10; i++) {
    await mouse.moveTo(start + Offset(9.5 * i, 18.0 * i));
    await t.pump(const Duration(milliseconds: 16));
  }
  await mouse.up();
  await t.pumpAndSettle();
  await t.tap(find.byType(AskChip));
  await t.pumpAndSettle();
  final quote = t.widget<SubChatView>(_pane).sub.quote;
  expect(quote.length, greaterThan(100));
  expect(quote, contains('buyers.\nThe'));
}

void main() {
  setUpAll(() {
    http.runWithClient(() => Api.I.baseUrl = 'https://notebook.test', () => MockClient(_notebook));
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final width in [1280.0, 1600.0]) {
    testWidgets('Reading a long selection with both notebook sidebars at $width', (t) async {
      final position = await _openNotebook(t, width);
      final before = position.pixels;
      final y = t.getTopLeft(_marker).dy;
      await _selectPassage(t);
      expect(t.widget<SubChatView>(_pane).expanded, width == 1280);
      expect(t.getTopLeft(_marker).dy, closeTo(y, 2));
      await t.enterText(_draft, 'What changed for buyers?');
      await t.tap(find.byTooltip('Close (Esc)'));
      await t.pumpAndSettle();
      expect(position.pixels, closeTo(before, 1));
      expect(t.getTopLeft(_marker).dy, closeTo(y, 2));
      expect(find.text('Main draft'), findsOneWidget);
      expect(_pane, findsNothing);
      await _selectPassage(t);
      expect(t.widget<TextField>(_draft).controller!.text, 'What changed for buyers?');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Expanding a discussion keeps both drafts and the selected passage', (t) async {
    final position = await _openNotebook(t, 1600);
    final before = position.pixels;
    await _selectPassage(t);
    await t.enterText(_draft, 'Keep this follow-up');
    final controller = t.widget<TextField>(_draft).controller!;
    controller.selection = const TextSelection.collapsed(offset: 4);
    for (final label in ['Fill the chat column', 'Show beside the chat']) {
      await t.tap(find.byTooltip(label));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_draft).controller, same(controller));
      expect(controller.text, 'Keep this follow-up');
      expect(controller.selection.extentOffset, 4);
    }
    for (final width in [1280.0, 1600.0]) {
      t.view.physicalSize = Size(width, 850);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_draft).controller, same(controller));
      expect(t.widget<SubChatView>(_pane).expanded, width == 1280);
    }
    await t.tap(_draft);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(_pane, findsNothing);
    expect(position.pixels, closeTo(before, 1));
    expect(find.text('Main draft'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Closing a discussion respects deliberate scrolling in the main chat', (t) async {
    final position = await _openNotebook(t, 1600);
    await _selectPassage(t);
    await t.dragFrom(t.getCenter(_marker), const Offset(0, 2600));
    await t.pumpAndSettle();
    expect(position.pixels, 0);
    await t.tap(find.byTooltip('Close (Esc)'));
    await t.pumpAndSettle();
    expect(position.pixels, 0);
  });

  testWidgets('Phone back and reopen keep the main position and both drafts', (t) async {
    final position = await _openNotebook(t, 390);
    final before = position.pixels;
    Future<void> open() async {
      await t.longPressAt(t.getTopLeft(_marker) + const Offset(20, 12));
      await t.pumpAndSettle();
      await t.tap(find.text('Ask about this'));
      await t.pumpAndSettle();
    }

    await open();
    await t.enterText(_draft, 'Why did this change?');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_pane, findsNothing);
    expect(position.pixels, closeTo(before, 1));
    expect(find.text('Main draft'), findsOneWidget);
    await open();
    expect(t.widget<TextField>(_draft).controller!.text, 'Why did this change?');
    expect(t.takeException(), isNull);
  });
}
