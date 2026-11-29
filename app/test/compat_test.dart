import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/state/compat.dart';

void main() {
  test('versions compare by their first three numbers; dev counts as newest', () {
    expect(compareVersions('1.3.0', '1.3.1'), lessThan(0));
    expect(compareVersions('1.3.1.build4', '1.3.1'), 0);
    expect(compareVersions('1.10.0', '1.9.9'), greaterThan(0));
    expect(compareVersions('dev', '9.9.9'), greaterThan(0));
  });

  test('ranges: first match wins, "to" is inclusive, no match is incompatible', () {
    const rules = [
      VersionRange('1.4.2', '1.4.2', CompatLevel.readOnly),
      VersionRange('1.3.5', '1.3.9', CompatLevel.readOnly),
      VersionRange('1.4.0', null),
    ];
    expect(levelFor('1.3.4', rules), CompatLevel.incompatible);
    expect(levelFor('1.3.9.build2', rules), CompatLevel.readOnly);
    expect(levelFor('1.4.1', rules), CompatLevel.ok);
    expect(levelFor('1.4.2', rules), CompatLevel.readOnly);
    expect(levelFor('dev', rules), CompatLevel.ok);
    expect(describeRanges(rules), '1.4.2, 1.3.5 to 1.3.9, 1.4.0 or newer');
    expect(describeRanges(rules, CompatLevel.ok), '1.4.0 or newer');
  });

  Map<String, dynamic> h(String version, [List<Map<String, dynamic>>? apps]) => {
        'version': version,
        if (apps != null) 'compat': {'apps': apps},
      };

  test('the server can refuse or limit this app', () {
    expect(evaluateCompat(h('1.3.1', [{'from': '1.3.0', 'to': null, 'level': 'full'}]), app: '1.3.1').level,
        CompatLevel.ok);
    final old = evaluateCompat(h('1.4.0', [{'from': '1.3.5', 'to': null, 'level': 'full'}]), app: '1.3.1');
    expect(old.level, CompatLevel.incompatible);
    expect(old.updateApp, isTrue);
    final ro = evaluateCompat(
        h('1.4.0', [
          {'from': '1.3.0', 'to': '1.3.9', 'level': 'read_only'},
          {'from': '1.4.0', 'to': null, 'level': 'full'},
        ]),
        app: '1.3.1');
    expect(ro.level, CompatLevel.readOnly);
    expect(ro.message, contains('1.4.0 or newer'));
  });

  test('this app can refuse or limit an old server', () {
    const servers = [VersionRange('1.3.0', '1.3.0', CompatLevel.readOnly), VersionRange('1.3.1', null)];
    expect(evaluateCompat(h('1.2.0'), app: '1.3.2', servers: servers).level, CompatLevel.incompatible);
    final r = evaluateCompat(h('1.3.0.build2'), app: '1.3.2', servers: servers);
    expect(r.level, CompatLevel.readOnly);
    expect(r.updateApp, isFalse);
  });

  test('servers before 1.3.1 report no compat and still work', () {
    expect(evaluateCompat(h('1.3.0'), app: '1.3.1').level, CompatLevel.ok);
  });

  test('blocked requests', () {
    final c = Compat.I;
    c.result = const CompatResult(CompatLevel.readOnly, message: 'ro');
    expect(c.blocked('GET', '/notebooks'), isNull);
    expect(c.blocked('POST', '/notebooks'), 'ro');
    expect(c.blocked('POST', '/system/update'), isNull);
    c.result = const CompatResult(CompatLevel.incompatible, message: 'no');
    expect(c.blocked('GET', '/notebooks'), 'no');
    c.result = CompatResult.ok;
  });
}
