import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/api.dart';
import 'package:verlium/screens/library_screen.dart';
import 'package:verlium/screens/pdf_screen.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/state/study.dart';
import 'package:verlium/theme.dart';

class _Picker extends FilePickerPlatform {
  final files = <(String, String, Uint8List)>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    files.add((fileName, mimeType, bytes));
    return Uri.file(fileName);
  }
}

class _Library {
  final saved = <Json>[];
  final pages = <String>[];
  final exports = <String>[];
  bool offline = false, loseSaveReply = false, invalidPage = false;
  late Uint8List preview;
  final snapshot = {
    'format': 'verlium-3',
    'notebook': {'id': 'geo', 'title': 'Geography'},
    'notes': [],
    'sources': [],
    'chat_messages': [],
    'studio_outputs': [
      {
        'id': 'quiz',
        'title': 'Ice quiz',
        'type': 'quiz',
        'content': {
          'questions': [
            {
              'question': 'What does a glacier leave behind?',
              'hint': 'Look for ridges.',
              'options': [
                {'text': 'A moraine', 'correct': true, 'rationale': 'Ice carries rock.'},
                {'text': 'A dune', 'correct': false, 'rationale': 'Wind moves sand.'},
              ],
            },
          ],
        },
      },
    ],
  };

  Future<http.Response> handle(http.Request request) async {
    if (offline) return http.Response('{"detail":"Offline"}', 503);
    if (request.url.path == '/api/study/snapshot/geo') return http.Response(jsonEncode(snapshot), 200);
    if (request.url.path == '/api/study/pdf/doc') {
      if (!request.url.queryParameters.containsKey('page')) {
        return http.Response(exports.removeAt(0), 200, headers: {'content-type': 'application/pdf'});
      }
      pages.add(request.url.queryParameters['page']!);
      if (invalidPage) {
        invalidPage = false;
        return http.Response('<html>Sign in</html>', 200);
      }
      return http.Response.bytes(preview, 200, headers: {'x-page-count': '2', 'content-type': 'image/png'});
    }
    if (request.method == 'POST' && request.url.path == '/api/study/records') {
      saved.add(jsonDecode(request.body));
      if (loseSaveReply) {
        loseSaveReply = false;
        throw http.ClientException('Connection closed');
      }
      return http.Response('{}', 200);
    }
    return http.Response('[]', 200);
  }
}

Future<Uint8List> _page() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(Colors.white, BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(300, 400);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

Future<void> _tap(WidgetTester t, String label) async {
  final item = find.text(label);
  await t.ensureVisible(item);
  await t.tap(item);
  await t.pumpAndSettle();
}

void main() {
  late _Library library;
  setUpAll(() {
    http.runWithClient(
      () => Api.I.baseUrl = 'https://study.test',
      () => MockClient((r) => library.handle(r)),
    );
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    library = _Library();
  });

  Future<void> openPdf(WidgetTester t) async {
    library.preview = (await t.runAsync(_page))!;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const PdfScreen(course: 'geo', source: 'doc', title: 'Field trip'),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('PDF highlight follows the whole drag on the selected page', (t) async {
    await openPdf(t);
    await t.tap(find.byTooltip('Next page'));
    await t.pumpAndSettle();
    await _tap(t, 'Highlight');
    final page = t.getRect(find.byType(Image));
    Offset point(double x, double y) => page.topLeft + Offset(page.width * x, page.height * y);
    final finger = await t.startGesture(point(.18, .30));
    await finger.moveTo(point(.32, .33));
    await t.pump();
    await finger.moveTo(point(.68, .38));
    await t.pump();
    await finger.up();
    await t.pumpAndSettle();
    expect(find.text('Highlight on page 2'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Terminal moraine');
    await _tap(t, 'Save');
    final record = library.saved.single;
    expect(record['kind'], 'annotation');
    expect(record['notebook_id'], 'geo');
    expect(record['parent_id'], 'doc');
    expect(record['payload']['content'], 'Terminal moraine');
    expect(record['payload']['page'], 2);
    expect(record['payload']['rect'], [
      for (final v in [.18, .30, .68, .38]) closeTo(v, .001),
    ]);
    expect(library.pages, ['1', '2', '2']);
  });

  testWidgets('Retry after a bad preview fetches the requested page without replacing the previous one', (
    t,
  ) async {
    await openPdf(t);
    library.invalidPage = true;
    await t.tap(find.byTooltip('Next page'));
    await t.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    await _tap(t, 'Retry');
    expect(find.text('2 / 2'), findsOneWidget);
    expect(library.pages, ['1', '2', '2']);
    expect(library.saved, isEmpty);
  });

  testWidgets(
    'Zoomed reverse drag and retries keep one annotation through a lost response and a failed reload',
    (t) async {
      await openPdf(t);
      await _tap(t, 'Highlight');
      final viewer = find.byType(InteractiveViewer);
      final size = t.getSize(viewer);
      final transform = t.widget<InteractiveViewer>(viewer).transformationController!;
      transform.value = Matrix4.diagonal3Values(2, 2, 1)
        ..setTranslationRaw(-size.width / 2, -size.height / 2, 0);
      await t.pumpAndSettle();
      final page = t.getRect(find.byType(Image));
      Offset point(double x, double y) => page.topLeft + Offset(page.width * x, page.height * y);
      final finger = await t.startGesture(point(.65, .54));
      await finger.moveTo(point(.55, .51));
      await t.pump();
      await finger.moveTo(point(.40, .45));
      await finger.up();
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'On the ridge');
      library.loseSaveReply = true;
      await _tap(t, 'Save');
      final record = library.saved.single;
      expect(record['payload']['rect'], [
        for (final v in [.40, .45, .65, .54]) closeTo(v, .001),
      ]);
      expect(library.pages, ['1']);
      library.invalidPage = true;
      await _tap(t, 'Retry');
      expect(library.saved, [record, record]);
      await _tap(t, 'Retry');
      expect(library.saved, hasLength(2));
      expect(library.pages, ['1', '1', '1']);
      expect(find.text('Retry'), findsNothing);
      expect(transform.value.getMaxScaleOnAxis(), 2);
    },
  );

  testWidgets('Only a complete PDF reaches the file picker, and Retry repeats the export', (t) async {
    final previous = FilePickerPlatform.instance;
    final picker = _Picker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previous);
    const complete = '%PDF-1.7\nExample document\n%%EOF\n';
    library.exports.addAll(['<html>Login</html>', '%PDF-1.7\nshort', complete]);
    await openPdf(t);
    await t.tap(find.byTooltip('Export annotated PDF'));
    await t.pumpAndSettle();
    expect(picker.files, isEmpty);
    await _tap(t, 'Retry');
    expect(picker.files, isEmpty);
    await _tap(t, 'Retry');
    final (file, type, bytes) = picker.files.single;
    expect(file, 'Verlium-highlights.pdf');
    expect(type, 'application/pdf');
    expect(utf8.decode(bytes), complete);
    expect(library.pages, ['1']);
    expect(library.exports, isEmpty);
  });

  testWidgets('An offline quiz records the missed answer and retry once each on reconnect', (t) async {
    final planner = PlannerStore();
    addTearDown(planner.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: SingleChildScrollView(child: LibraryPanel('geo', planner))),
      ),
    );
    await t.pumpAndSettle();
    await _tap(t, 'Download offline');
    library.offline = true;
    await _tap(t, 'Offline copies');
    await _tap(t, 'Geography');
    await _tap(t, 'Ice quiz');
    await _tap(t, 'Hint');
    expect(find.text('Look for ridges.'), findsOneWidget);
    await _tap(t, 'A dune');
    expect(find.text('Explain'), findsNothing);
    await _tap(t, 'Finish');
    await _tap(t, 'Retry 1 missed');
    await _tap(t, 'A moraine');
    await _tap(t, 'Finish');
    expect(find.text('Perfect score!'), findsOneWidget);
    expect(library.saved, isEmpty);
    expect(await Study.attempts(), hasLength(2));
    library.offline = false;
    await Study.flush();
    await Study.flush();
    expect(library.saved.map((r) => r['id']).toSet(), hasLength(2));
    expect(library.saved.map((r) => r['notebook_id']), ['geo', 'geo']);
    expect(library.saved.map((r) => r['payload']['given']), unorderedEquals(['A dune', 'A moraine']));
    expect(library.saved.map((r) => r['payload']['percent']), unorderedEquals([0, 100]));
  });
}
