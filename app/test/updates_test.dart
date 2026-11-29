import 'package:flutter_test/flutter_test.dart';
import 'package:verlium/state/updates.dart';

void main() {
  test('release tags and assets parse', () {
    final r = AppRelease.fromJson({
      'tag_name': 'v1.2.0-build.42',
      'name': 'Verlium 1.2.0 (build 42)',
      'html_url': 'https://github.com/vendouple/Verlium/releases/tag/v1.2.0-build.42',
      'assets': [
        {'name': 'verlium-android.apk', 'browser_download_url': 'https://x/apk'},
        {'name': 'verlium-windows-setup.exe', 'browser_download_url': 'https://x/exe'},
      ],
    })!;
    expect(r.build, 42);
    expect(r.version, '1.2.0');
    expect(r.apkUrl, 'https://x/apk');
    expect(r.setupUrl, 'https://x/exe');
    expect(r.label, '1.2.0'); // old-style title "(build 42)" isn't shown
    expect(AppRelease.fromJson({'tag_name': 'something-else'}), isNull);
  });

  test('releases show X.Y.Z whatever the title says, with or without a build suffix', () {
    AppRelease rel(String tag, [String name = 'Verlium x']) =>
        AppRelease.fromJson({'tag_name': tag, 'name': name, 'html_url': 'x', 'assets': []})!;
    expect(rel('v1.2.0-build.57', 'Verlium 1.2.0.build3').label, '1.2.0');
    expect(rel('v1.2.0-build.57').build, 57);
    expect(rel('v2.0.0').version, '2.0.0');
    expect(rel('v2.0.0').build, 0);
    expect(AppRelease.fromJson({'tag_name': 'v1.2-build.3'}), isNull);
  });

  test('newer means a higher X.Y.Z; the build only breaks ties', () {
    AppRelease rel(String tag) => AppRelease.fromJson({'tag_name': tag, 'html_url': 'x', 'assets': []})!;
    expect(rel('v1.4.0-build.60').newerThan('1.3.1', 58), isTrue);
    expect(rel('v1.4.0-build.50').newerThan('1.3.1', 58), isTrue); // version wins over a lower run number
    expect(rel('v1.3.1-build.60').newerThan('1.4.0', 58), isFalse);
    expect(rel('v1.4.0-build.61').newerThan('1.4.0', 60), isTrue); // same version rebuilt
    expect(rel('v1.4.0-build.60').newerThan('1.4.0', 60), isFalse);
    expect(rel('v1.4.0').newerThan('1.4.0', 60), isFalse);
    expect(rel('v2.0.0').newerThan('1.4.0', 60), isTrue);
    expect(rel('v2.0.0').newerThan('dev', 0), isFalse); // local builds never prompt
  });

  test('local builds are labelled as such', () {
    expect(appTitle, 'Verlium dev (local build)');
  });

  test('server update needs both new commits and server changes', () {
    expect(ServerUpdate.fromJson({'behind': 3, 'server_changed': true}).available, isTrue);
    expect(ServerUpdate.fromJson({'behind': 3, 'server_changed': false}).available, isFalse);
    expect(ServerUpdate.fromJson({'behind': 0, 'server_changed': true}).available, isFalse);
  });

  test('local builds never prompt for app updates', () {
    expect(appBuild, 0);
    expect(Updates.I.appAvailable, isFalse);
  });
}
