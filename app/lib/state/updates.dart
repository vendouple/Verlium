import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../api/api.dart';

const _repo = 'vendouple/Verlium';

/// Set by CI (`--dart-define=APP_BUILD=<run number>`). Local builds are 0 and never prompt.
const appBuild = int.fromEnvironment('APP_BUILD');
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

class AppRelease {
  final int build;
  final String version, title, notes, pageUrl;
  final String? apkUrl, setupUrl;
  AppRelease(this.build, this.version, this.title, this.notes, this.pageUrl, this.apkUrl, this.setupUrl);

  /// Tags look like v1.0.0-build.42.
  static AppRelease? fromJson(Map<String, dynamic> j) {
    final m = RegExp(r'^v([\d.]+)-build\.(\d+)$').firstMatch(j['tag_name']?.toString() ?? '');
    if (m == null) return null;
    String? asset(String name) => (j['assets'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((a) => a['name'] == name)
        .map((a) => a['browser_download_url'] as String)
        .firstOrNull;
    return AppRelease(int.parse(m.group(2)!), m.group(1)!, j['name'] ?? j['tag_name'], j['body'] ?? '',
        j['html_url'] ?? 'https://github.com/$_repo/releases', asset('verlium-android.apk'),
        asset('verlium-windows-setup.exe'));
  }
}

/// What the server reports about itself and GitHub's main branch.
class ServerUpdate {
  final String? current, latest, latestMessage;
  final int behind;
  final bool serverChanged, updatable;
  final String? note;
  ServerUpdate.fromJson(Map<String, dynamic> j)
      : current = j['current'],
        latest = j['latest'],
        latestMessage = j['latest_message'],
        behind = (j['behind'] as num?)?.toInt() ?? 0,
        serverChanged = j['server_changed'] == true,
        updatable = j['updatable'] == true,
        note = j['note'];

  bool get available => behind > 0 && serverChanged;
}

/// Checks GitHub releases for a newer app build and the server for a newer commit, and installs updates.
class Updates extends ChangeNotifier {
  Updates._();
  static final Updates I = Updates._();

  AppRelease? app; // newer than this build, if any
  ServerUpdate? server;
  bool installing = false, serverUpdating = false;
  String? error;
  DateTime? _checked;

  bool get appAvailable => app != null && app!.build > appBuild && appBuild > 0;

  Future<void> check({bool force = false}) async {
    if (!force && _checked != null && DateTime.now().difference(_checked!) < const Duration(hours: 6)) return;
    _checked = DateTime.now();
    await Future.wait([_checkApp(), checkServer()]);
  }

  Future<void> _checkApp() async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isWindows)) return;
    try {
      final r = await http.get(Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return;
      app = AppRelease.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> checkServer() async {
    if (!Api.I.configured) return;
    try {
      server = ServerUpdate.fromJson(await Api.I.get('/system/update') as Map<String, dynamic>);
      notifyListeners();
    } catch (_) {
      server = null; // older server without the endpoint
    }
  }

  /// Windows: download the installer and run it silently; it closes this app and reopens the new one.
  /// Android: open the APK download; the system installer takes it from there.
  Future<void> installApp() async {
    final rel = app;
    if (rel == null) return;
    error = null;
    if (Platform.isAndroid) {
      await launchUrl(Uri.parse(rel.apkUrl ?? rel.pageUrl), mode: LaunchMode.externalApplication);
      return;
    }
    if (!Platform.isWindows || rel.setupUrl == null) {
      await launchUrl(Uri.parse(rel.pageUrl), mode: LaunchMode.externalApplication);
      return;
    }
    installing = true;
    notifyListeners();
    try {
      final file = File('${Directory.systemTemp.path}\\verlium-setup-${rel.build}.exe');
      final r = await http.get(Uri.parse(rel.setupUrl!));
      if (r.statusCode != 200) throw Exception('Download failed (${r.statusCode})');
      await file.writeAsBytes(r.bodyBytes, flush: true);
      await Process.start(file.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/CLOSEAPPLICATIONS', '/NORESTART'],
          mode: ProcessStartMode.detached);
      exit(0);
    } catch (e) {
      error = e.toString();
      installing = false;
      notifyListeners();
    }
  }

  /// Asks the server to pull the latest code from GitHub and restart, then waits for it to come back.
  Future<void> updateServer() async {
    final before = server?.current;
    serverUpdating = true;
    error = null;
    notifyListeners();
    try {
      await Api.I.post('/system/update');
      final deadline = DateTime.now().add(const Duration(minutes: 5));
      await Future.delayed(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        try {
          final h = await Api.I.health();
          if (h['commit'] != null && h['commit'] != before) break;
        } catch (_) {} // restarting
        await Future.delayed(const Duration(seconds: 5));
      }
      await checkServer();
    } catch (e) {
      error = e.toString();
    }
    serverUpdating = false;
    notifyListeners();
  }
}
