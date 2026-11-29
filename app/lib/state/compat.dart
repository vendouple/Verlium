import 'package:flutter/foundation.dart';

import '../api/api.dart';
import 'updates.dart';

/// Which server versions this app works with (added in 1.3.1): ranges checked in order, the first that contains
/// the server's version decides. "full": everything works; "readOnly": the app only reads; no match: the app
/// refuses to use the server. `to: null` means no upper limit; both ends are inclusive and compare the first three
/// numbers. Put a narrow rule (one bad server version) above a broad one.
/// The server keeps the other direction (which apps it serves) in server/verlium/compat.py and reports it in
/// /health; the worse of the two wins.
const supportedServers = <VersionRange>[
  VersionRange('1.3.0', null), // 1.3.0 servers don't report compatibility but work with this app
];

enum CompatLevel { ok, readOnly, incompatible }

class VersionRange {
  final String from;
  final String? to;
  final CompatLevel level;
  const VersionRange(this.from, this.to, [this.level = CompatLevel.ok]);

  /// From the server's /health: {"from": "1.3.0", "to": null, "level": "full" | "read_only"}.
  factory VersionRange.fromJson(Map<String, dynamic> j) => VersionRange(j['from']?.toString() ?? '0.0.0',
      j['to']?.toString(), j['level'] == 'read_only' ? CompatLevel.readOnly : CompatLevel.ok);

  bool contains(String version) =>
      compareVersions(version, from) >= 0 && (to == null || compareVersions(version, to) <= 0);

  @override
  String toString() => to == null ? '$from or newer' : (to == from ? from : '$from to $to');
}

/// The level for [version] under [rules]: the first range containing it, else incompatible. Unparseable versions
/// ("dev" builds) are always fine.
CompatLevel levelFor(String? version, List<VersionRange> rules) {
  if (parseVersion(version) == null) return CompatLevel.ok;
  for (final r in rules) {
    if (r.contains(version!)) return r.level;
  }
  return CompatLevel.incompatible;
}

String describeRanges(List<VersionRange> rules, [CompatLevel? level]) {
  final s = rules.where((r) => level == null || r.level == level).join(', ');
  return s.isEmpty ? 'none' : s;
}

/// "1.3.1" → [1, 3, 1] (a pre-1.4 suffix like ".build4" is ignored); null for "dev" or anything else (treated as the newest).
List<int>? parseVersion(String? v) {
  final m = RegExp(r'^\s*v?(\d+)\.(\d+)\.(\d+)').firstMatch(v ?? '');
  return m == null ? null : [int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)];
}

/// <0 when a is older than b. Unparseable versions ("dev") count as the newest.
int compareVersions(String? a, String? b) {
  final x = parseVersion(a), y = parseVersion(b);
  if (x == null || y == null) return (x == null ? 1 : 0) - (y == null ? 1 : 0);
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i] - y[i];
  }
  return 0;
}

class CompatResult {
  final CompatLevel level;
  final String? title, message;

  /// Which side needs updating: true = this app, false = the server.
  final bool updateApp;
  const CompatResult(this.level, {this.title, this.message, this.updateApp = false});
  static const ok = CompatResult(CompatLevel.ok);
}

/// Decides how well this app and the server described by a /health response work together.
CompatResult evaluateCompat(Map<String, dynamic> health,
    {String app = appVersion, List<VersionRange> servers = supportedServers}) {
  final server = health['version']?.toString();
  final compat = health['compat'];

  // The server's view of this app (servers before 1.3.1 don't say).
  final apps = compat is Map && compat['apps'] is List
      ? [for (final r in (compat['apps'] as List).whereType<Map>()) VersionRange.fromJson(r.cast<String, dynamic>())]
      : null;
  if (apps != null) {
    switch (levelFor(app, apps)) {
      case CompatLevel.incompatible:
        return CompatResult(CompatLevel.incompatible,
            title: 'Update Verlium to connect',
            message: 'The server ($server) works with app ${describeRanges(apps)}; you have $appVersion.',
            updateApp: true);
      case CompatLevel.readOnly:
        return CompatResult(CompatLevel.readOnly,
            title: 'Read-only until you update the app',
            message: 'The server ($server) only lets app $appVersion read. Full support: '
                '${describeRanges(apps, CompatLevel.ok)}.',
            updateApp: true);
      case CompatLevel.ok:
    }
  }

  // This app's view of the server.
  if (server != null) {
    switch (levelFor(server, servers)) {
      case CompatLevel.incompatible:
        return CompatResult(CompatLevel.incompatible,
            title: 'Update the server to connect',
            message: 'Verlium $appVersion works with server ${describeRanges(servers)}; the server is on $server.');
      case CompatLevel.readOnly:
        return CompatResult(CompatLevel.readOnly,
            title: 'Read-only until the server is updated',
            message: 'Verlium $appVersion only reads from server $server. Full support: '
                '${describeRanges(servers, CompatLevel.ok)}.');
      case CompatLevel.ok:
    }
  }
  return CompatResult.ok;
}

/// The current server's compatibility with this app, refreshed on every /health call.
class Compat extends ChangeNotifier {
  Compat._();
  static final Compat I = Compat._();

  CompatResult result = CompatResult.ok;
  CompatLevel get level => result.level;

  void apply(Map<String, dynamic> health) {
    if (health['compat'] is! Map) {
      // Servers before 1.3.1 don't report which apps they serve; only this app's own limits apply.
      debugPrint('Verlium: server ${health['version']} predates the 1.3.1 compatibility check');
    }
    final r = evaluateCompat(health);
    if (r.level == result.level && r.message == result.message) return;
    result = r;
    notifyListeners();
  }

  Future<void> check() async {
    if (!Api.I.configured) return;
    try {
      await Api.I.health(); // calls apply()
    } catch (_) {} // unreachable: the activity feed reports that
  }

  /// The error for a request this app shouldn't send, or null. Updating the server stays possible so a
  /// too-old server can still be fixed from the app.
  String? blocked(String method, String path) {
    if (path == '/system/update') return null;
    final write = method != 'GET';
    if (level == CompatLevel.incompatible || (level == CompatLevel.readOnly && write)) {
      return result.message ?? 'This app and the server don\'t work together.';
    }
    return null;
  }
}
