// Debug-only entry point for tool/android_smoke.sh on a fresh emulator.
// The real activity, method channel, dialogs and notification service run without a server.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/companion.dart';
import 'package:verlium/state/planner_store.dart';
import 'package:verlium/theme.dart';
import 'package:verlium/widgets/planner_dialogs.dart';

void main() async {
  if (!kDebugMode || !Platform.isAndroid) throw UnsupportedError('For a debug emulator only');
  WidgetsFlutterBinding.ensureInitialized();
  final navigator = GlobalKey<NavigatorState>();
  runApp(MaterialApp(navigatorKey: navigator, theme: buildTheme(Brightness.light), home: const Scaffold()));
  await WidgetsBinding.instance.endOfFrame;
  try {
    await verify(navigator.currentState!).timeout(const Duration(seconds: 90));
    debugPrint('VERLIUM_CHECK passed');
  } catch (e) {
    debugPrint('VERLIUM_CHECK failed: $e');
  }
}

Future<void> verify(NavigatorState navigator) async {
  final planner = PlannerStore()..items = [PlannerItem(title: 'Example')];
  final completed = Completer<void>();
  final expected = ['first', 'second', ''];
  var index = 0;
  void fail(String reason) {
    if (!completed.isCompleted) completed.completeError(StateError(reason));
  }

  final device = DeviceCompanion(
    planner: planner,
    alert: fail,
    capture: (text, filename, bytes) async {
      if (index >= expected.length || text != expected[index]) return fail('Out-of-order intent');
      final closed = showCaptureDialog(navigator.overlay!.context, planner, initial: text);
      await WidgetsBinding.instance.endOfFrame;
      debugPrint('VERLIUM_CHECK opened ${index + 1}');
      await closed;
      index++;
      if (index == 1 && !await DeviceCompanion.setShortcut(true, ask: false)) {
        return fail('Notification missing after permission grant');
      }
      if (index == expected.length && !completed.isCompleted) completed.complete();
    },
  );
  if (await DeviceCompanion.setShortcut(true, ask: false)) {
    throw StateError('Notification enabled before permission grant');
  }
  try {
    await device.start();
    await completed.future;
  } finally {
    await device.stop();
    planner.dispose();
  }
}
