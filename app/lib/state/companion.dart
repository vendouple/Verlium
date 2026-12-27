import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'planner_store.dart';

/// The native capture channel is attached only while a signed-in Home is mounted.
class DeviceCompanion {
  static const channel = MethodChannel('verlium/companion');
  static const hotkeyWarning =
      'Ctrl+Alt+V is unavailable. Right-click the Verlium tray icon for Quick capture.';
  static const shortcutWarning = 'Enable notifications in Android settings to use Quick capture.';

  final PlannerStore planner;
  final Future<void> Function(String text, String? filename, Uint8List? bytes) capture;
  final ValueChanged<String> alert;
  final TargetPlatform platform;
  final _shown = <String>{};
  bool _active = false, _ready = false, _capturing = false;
  String? _summary;

  DeviceCompanion({
    required this.planner,
    required this.capture,
    required this.alert,
    TargetPlatform? platform,
  }) : platform = platform ?? defaultTargetPlatform;

  static Future<bool> setTray(bool enabled) async {
    final registered = await channel.invokeMethod<bool>('tray', enabled);
    return !enabled || registered != false;
  }

  static Future<bool> setShortcut(bool enabled, {required bool ask}) async =>
      await channel.invokeMethod<bool>('captureShortcut', {'enabled': enabled, 'ask': ask}) ?? false;

  Future<void> start() async {
    if (_active || (platform != TargetPlatform.android && platform != TargetPlatform.windows)) return;
    _active = true;
    channel.setMethodCallHandler(_handle);
    planner.addListener(_changed);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_active) return;
      if (platform == TargetPlatform.windows) {
        final registered = await setTray(prefs.getBool('tray') ?? false);
        if (_active && !registered) alert(hotkeyWarning);
      } else {
        await channel.invokeMethod<void>('ready');
        if (_active && prefs.getBool('shortcut') == true) {
          final restored = await setShortcut(true, ask: false);
          if (!restored && _active) {
            await prefs.setBool('shortcut', false);
            if (_active) alert(shortcutWarning);
          }
        }
      }
      if (_active) {
        _ready = true;
        _changed();
      }
    } on MissingPluginException {
      // An older runner can still use the planner without the device features.
    } on PlatformException catch (e) {
      if (_active) alert(e.message ?? 'Could not start device shortcuts.');
    }
  }

  Future<void> _handle(MethodCall call) async {
    if (!_active || call.method != 'capture' || _capturing) return;
    final data = call.arguments as Map?;
    if (data?['error'] is String) {
      alert(data!['error']);
      return;
    }
    _capturing = true;
    try {
      await capture(data?['text'] ?? '', data?['filename'], data?['bytes']);
    } finally {
      _capturing = false;
    }
  }

  void _changed() {
    if (!_ready || planner.loading) return;
    if (platform == TargetPlatform.android) {
      if (planner.error != null) return;
      final count = planner.items.where((item) => item.isDeadline && !item.done).length;
      final summary = count == 1 ? '1 open task' : '$count open tasks';
      if (summary == _summary) return;
      _summary = summary;
      unawaited(
        channel.invokeMethod<void>('widget', summary).catchError((_) {
          if (_summary == summary) _summary = null;
        }),
      );
    } else {
      for (final item in planner.reminders) {
        final key = '${item.id}:${item.remindAt}';
        if (_shown.add(key)) {
          unawaited(
            channel.invokeMethod<void>('notify', item.title).catchError((_) {
              _shown.remove(key);
            }),
          );
        }
      }
    }
  }

  Future<void> stop() async {
    if (!_active) return;
    _ready = _active = false;
    planner.removeListener(_changed);
    channel.setMethodCallHandler(null);
    try {
      if (platform == TargetPlatform.android) {
        await channel.invokeMethod<void>('disconnect');
      } else {
        await setTray(false);
      }
    } on MissingPluginException {
      // No native state to clear.
    } on PlatformException {
      // The host may already be shutting down.
    }
  }
}
