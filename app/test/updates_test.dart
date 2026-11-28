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
    expect(AppRelease.fromJson({'tag_name': 'something-else'}), isNull);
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
