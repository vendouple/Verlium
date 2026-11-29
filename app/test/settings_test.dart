import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/main.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/notebook_icon.dart';
import 'package:verlium/widgets/server_settings.dart';
import 'package:verlium/widgets/settings_menu.dart';

Widget _app(Widget child) => MaterialApp(
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.dark,
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('settings menu has one theme dropdown and server entries', (tester) async {
    themeMode.value = ThemeMode.dark;
    await tester.pumpWidget(_app(const SettingsButton()));
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('Server & updates'), findsOneWidget);
    expect(find.text("What's new"), findsOneWidget);
    expect(find.text('Light'), findsNothing); // inside the dropdown, not three menu rows

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Light').last);
    await tester.pumpAndSettle();
    expect(themeMode.value, ThemeMode.light);
    themeMode.value = ThemeMode.dark;
  });

  testWidgets('snackbars are dark in dark mode', (tester) async {
    await tester.pumpWidget(_app(Builder(
      builder: (context) => TextButton(
        onPressed: () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('hi'))),
        child: const Text('go'),
      ),
    )));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    final material = tester.widget<Material>(
        find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
    expect(material.color!.computeLuminance(), lessThan(0.2));
  });

  testWidgets('notebook icon shows the emoji when there is no picture', (tester) async {
    final nb = Notebook.fromJson({'id': 'n', 'title': 'Maths', 'emoji': '🧮'});
    expect(nb.iconRev, 0);
    await tester.pumpWidget(_app(NotebookIcon(nb, size: 30)));
    expect(find.text('🧮'), findsOneWidget);
  });

  for (final width in [380.0, 1200.0]) {
    testWidgets('server dialog and icon picker lay out at $width px', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final nb = Notebook.fromJson({'id': 'n', 'title': 'Maths', 'emoji': '🧮'});
      await tester.pumpWidget(_app(Builder(
        builder: (context) => Column(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () => showServerSettings(context), child: const Text('server')),
          TextButton(onPressed: () => pickNotebookIcon(context, nb), child: const Text('icon')),
        ]),
      )));
      await tester.tap(find.text('server'));
      await tester.pumpAndSettle();
      expect(find.text('Server & updates'), findsOneWidget);
      expect(find.text('Check for server updates'), findsOneWidget);
      expect(find.text('Changelog'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('icon'));
      await tester.pumpAndSettle();
      expect(find.text('Upload a picture'), findsOneWidget);
      expect(find.text('🚀'), findsOneWidget);
    });
  }
}
