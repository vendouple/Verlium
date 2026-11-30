import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../api/api.dart';
import 'compat.dart';

const _repo = 'vendouple/Verlium';

/// The app's version, X.Y.Z (set by CI from pubspec). Local builds are "dev" and never prompt for updates.
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

/// CI's run number (`--dart-define=APP_BUILD`). Never shown: it only breaks a tie between two releases of the
/// same X.Y.Z (releases before 1.4.0 could share one) and is Android's versionCode. 0 for local builds.
const appBuild = int.fromEnvironment('APP_BUILD');

/// "Verlium 1.4.0", or "Verlium dev (local build)" for builds that didn't come from CI.
String get appTitle => parseVersion(appVersion) != null ? 'Verlium $appVersion' : 'Verlium $appVersion (local build)';

/// The Dart VM names its platform in [Platform.version], e.g. `... on "android_arm64"`: a 32-bit ARM phone says
/// "android_arm".
bool get is32BitArm => !kIsWeb && Platform.isAndroid && Platform.version.contains('"android_arm"');

class AppRelease {
  final int build; // 0 when the tag has none
  final String version, title, notes, pageUrl;
  final String? apkUrl, setupUrl;
  AppRelease(this.build, this.version, this.title, this.notes, this.pageUrl, this.apkUrl, this.setupUrl);

  /// The version shown to users: always X.Y.Z, whatever older release titles said ("1.2.0.build2").
  String get label => version;

  /// Tags look like v1.4.0, or v1.4.0-build.42 (every release up to 1.4.x; 2.0.0 drops the suffix).
  static AppRelease? fromJson(Map<String, dynamic> j) {
    final m = RegExp(r'^v(\d+\.\d+\.\d+)(?:-build\.(\d+))?$').firstMatch(j['tag_name']?.toString() ?? '');
    if (m == null) return null;
    String? asset(String name) => (j['assets'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((a) => a['name'] == name)
        .map((a) => a['browser_download_url'] as String)
        .firstOrNull;
    return AppRelease(int.tryParse(m.group(2) ?? '') ?? 0, m.group(1)!, j['name'] ?? j['tag_name'], j['body'] ?? '',
        j['html_url'] ?? 'https://github.com/$_repo/releases',
        // 2.0.0: per-CPU APKs. 32-bit ARM phones take the armv7 build; everything else the 64-bit one.
        (is32BitArm ? asset('verlium-android-armv7.apk') : null) ?? asset('verlium-android.apk'),
        asset('verlium-windows-setup.exe'));
  }

  /// Newer than the installed app ([version], [build]): a higher X.Y.Z, or the same one rebuilt (both builds
  /// known). Local "dev" builds never see an update.
  bool newerThan(String version, int build) {
    if (parseVersion(version) == null || parseVersion(this.version) == null) return false;
    final c = compareVersions(this.version, version);
    return c > 0 || (c == 0 && this.build > 0 && build > 0 && this.build > build);
  }
}

/// What the server reports about itself and GitHub's main branch.
class ServerUpdate {
  final String? current, latest, latestMessage, version;
  final int behind;
  final bool serverChanged, updatable;
  final String? note;
  ServerUpdate.fromJson(Map<String, dynamic> j)
      : current = j['current'],
        latest = j['latest'],
        latestMessage = j['latest_message'],
        version = j['version'],
        behind = (j['behind'] as num?)?.toInt() ?? 0,
        serverChanged = j['server_changed'] == true,
        updatable = j['updatable'] == true,
        note = j['note'];

  bool get available => behind > 0 && serverChanged;
}

/// Checks GitHub releases for a newer app build and the server for a newer commit, and installs updates.
/// The two are separate: the app checks itself on startup (and from Settings > Check for updates); the
/// server checks GitHub on its own, and the Server dialog's button checks only the server.
class Updates extends ChangeNotifier {
  Updates._();
  static final Updates I = Updates._();

  AppRelease? app; // newer than this build, if any
  ServerUpdate? server;
  bool installing = false, serverUpdating = false;
  String? error;
  DateTime? _checked;

  bool get appAvailable => app?.newerThan(appVersion, appBuild) ?? false;

  /// Startup check: the app's release and the server's own (already auto-checked) update status.
  Future<void> check({bool force = false}) async {
    if (!force && _checked != null && DateTime.now().difference(_checked!) < const Duration(hours: 6)) return;
    _checked = DateTime.now();
    await Future.wait([checkApp(), checkServer()]);
  }

  /// App only. Returns false when GitHub couldn't be reached.
  Future<bool> checkApp() async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isWindows)) return true;
    try {
      final r = await http.get(Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return false;
      app = AppRelease.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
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
      final file = File('${Directory.systemTemp.path}\\verlium-setup-${rel.version}.exe');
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
