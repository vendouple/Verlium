import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verlium/api/models.dart';
import 'package:verlium/state/companion.dart';
import 'package:verlium/state/planner_store.dart';

class _Planner extends PlannerStore {
  void changed() => notifyListeners();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = DeviceCompanion.channel;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Planner planner;
  late List<String> alerts;
  late List<MethodCall> calls;
  late List<(String, String?, Uint8List?)> captures;
  late Map<String, Object?> replies;
  Completer<void>? dialog;

  Future<ByteData?> deliver([Object? arguments]) => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall('capture', arguments)),
    null,
  );

  DeviceCompanion device(TargetPlatform platform) {
    final bridge = DeviceCompanion(
      platform: platform,
      planner: planner,
      alert: alerts.add,
      capture: (text, filename, bytes) async {
        captures.add((text, filename, bytes));
        await dialog?.future;
      },
    );
    addTearDown(bridge.stop);
    return bridge;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    planner = _Planner();
    alerts = [];
    calls = [];
    captures = [];
    replies = {};
    dialog = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final reply = replies[call.method];
      if (reply is PlatformException) throw reply;
      return reply;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      planner.dispose();
    });
  });

  test('Android acknowledges shares after the dialog closes and detaches on sign-out', () async {
    final bridge = device(TargetPlatform.android);
    await bridge.start();
    expect(calls.first.method, 'ready');
    dialog = Completer<void>();
    var closed = false;
    final request = deliver({
      'text': 'Lesson 3',
      'filename': 'shared.pdf',
      'bytes': Uint8List.fromList([1, 2]),
    }).whenComplete(() => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(captures.single.$1, 'Lesson 3');
    expect(captures.single.$2, 'shared.pdf');
    expect(captures.single.$3, [1, 2]);
    expect(closed, isFalse);
    dialog!.complete();
    await request;
    expect(closed, isTrue);
    await deliver({'error': 'Cannot read this file.'});
    expect(alerts.single, 'Cannot read this file.');
    await bridge.stop();
    expect(calls.last.method, 'disconnect');
    expect(await deliver({'text': 'private'}), isNull);
    expect(captures, hasLength(1));
  });

  test('Android widget reflects open tasks and ignores stale or unchanged updates', () async {
    planner.items = [PlannerItem(), PlannerItem(status: 'done'), PlannerItem(kind: 'class')];
    await device(TargetPlatform.android).start();
    planner.changed();
    planner.loading = true;
    planner.items.add(PlannerItem(kind: 'assignment'));
    planner.changed();
    planner.loading = false;
    planner.changed();
    planner.error = 'No network';
    planner.items.clear();
    planner.changed();
    expect(calls.where((c) => c.method == 'widget').map((c) => c.arguments), ['1 open task', '2 open tasks']);
  });

  test('A revoked notification permission does not prompt on startup or leave a stale switch', () async {
    SharedPreferences.setMockInitialValues({'shortcut': true});
    replies['captureShortcut'] = false;
    await device(TargetPlatform.android).start();
    final request = calls.singleWhere((c) => c.method == 'captureShortcut');
    expect(request.arguments, {'enabled': true, 'ask': false});
    expect(alerts, [DeviceCompanion.shortcutWarning]);
    expect((await SharedPreferences.getInstance()).getBool('shortcut'), isFalse);
  });

  test('A busy Windows shortcut still permits the tray menu and suppresses duplicate dialogs', () async {
    SharedPreferences.setMockInitialValues({'tray': true});
    replies['tray'] = false;
    final bridge = device(TargetPlatform.windows);
    await bridge.start();
    expect(calls.single.arguments, isTrue);
    expect(alerts, [DeviceCompanion.hotkeyWarning]);
    dialog = Completer<void>();
    final first = deliver();
    await deliver();
    expect(captures, hasLength(1));
    dialog!.complete();
    await first;
    await bridge.stop();
    expect(calls.last.method, 'tray');
    expect(calls.last.arguments, isFalse);
    expect((await SharedPreferences.getInstance()).getBool('tray'), isTrue);
  });

  test('Windows reminders are emitted once per scheduled time', () async {
    final item = PlannerItem(id: 'r', title: 'Essay', remindAt: DateTime.utc(2026, 1, 1, 8));
    planner.reminders = [item];
    await device(TargetPlatform.windows).start();
    planner.changed();
    item.remindAt = item.remindAt!.add(const Duration(minutes: 15));
    planner.changed();
    expect(calls.where((c) => c.method == 'notify').map((c) => c.arguments), ['Essay', 'Essay']);
  });

  test('The planner stays usable when native startup fails', () async {
    replies['tray'] = PlatformException(code: 'tray', message: 'Tray unavailable');
    await device(TargetPlatform.windows).start();
    expect(alerts, ['Tray unavailable']);
    planner.changed();
    expect(calls, hasLength(1));
  });
}
