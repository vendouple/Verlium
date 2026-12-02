// 2.1.0: the splash shows while start-up runs, then fades into the first screen.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/logo.dart';
import 'package:verlium/widgets/splash.dart';

void main() {
  testWidgets('splash stays until start-up is done, then shows the first screen', (t) async {
    final boot = Completer<void>();
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: SplashGate(boot: boot.future, builder: (_) => const Text('Home')),
    ));
    await t.pump(const Duration(seconds: 2));
    expect(find.text('Verlium'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is VerliumMarkPainter), findsOneWidget);
    expect(find.text('Home'), findsNothing); // not built before start-up is done
    boot.complete();
    await t.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Verlium'), findsNothing);
  });

  testWidgets('a failed start-up still opens the app', (t) async {
    final boot = Completer<void>();
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: SplashGate(boot: boot.future, builder: (_) => const Text('Connect')),
    ));
    boot.completeError('no storage');
    await t.pumpAndSettle();
    expect(find.text('Connect'), findsOneWidget);
  });
}
