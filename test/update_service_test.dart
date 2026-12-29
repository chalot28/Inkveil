import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/update_service.dart';

void main() {
  group('UpdateService.compareVersions', () {
    test('compares semver strings accurately with or without v prefix', () {
      expect(UpdateService.compareVersions('v1.4.1', '1.4.0'), greaterThan(0));
      expect(UpdateService.compareVersions('1.5.0', 'v1.4.9'), greaterThan(0));
      expect(UpdateService.compareVersions('2.0.0', '1.99.99'), greaterThan(0));
      expect(UpdateService.compareVersions('v1.4.0', '1.4.0'), equals(0));
      expect(UpdateService.compareVersions('1.4', '1.4.0'), equals(0));
      expect(UpdateService.compareVersions('1.3.9', 'v1.4.0'), lessThan(0));
      expect(UpdateService.compareVersions('1.4.0+12', '1.4.0'), equals(0));
    });
  });

  group('UpdateService.selectAssetForPlatform', () {
    final assets = [
      {'name': 'Inkveil-v1.5.0-android.aab', 'browser_download_url': 'https://x/a.aab'},
      {'name': 'Inkveil-v1.5.0-android.apk', 'browser_download_url': 'https://x/a.apk'},
      {'name': 'Inkveil-v1.5.0-windows-x64-portable.zip', 'browser_download_url': 'https://x/w.zip'},
      {'name': 'Inkveil-v1.5.0-windows-x64-setup.exe', 'browser_download_url': 'https://x/w.exe'},
      {'name': 'Inkveil-v1.5.0-windows-x64.msi', 'browser_download_url': 'https://x/w.msi'},
      {'name': 'Inkveil-v1.5.0-linux-x64.tar.gz', 'browser_download_url': 'https://x/l.tar.gz'},
      {'name': 'Inkveil-v1.5.0-linux-amd64.deb', 'browser_download_url': 'https://x/l.deb'},
    ];

    test('selects APK on Android, MSI on Windows, DEB on Linux', () {
      expect(
        UpdateService.selectAssetForPlatform(assets, isAndroid: true, isWindows: false, isLinux: false)?['name'],
        'Inkveil-v1.5.0-android.apk',
      );
      expect(
        UpdateService.selectAssetForPlatform(assets, isAndroid: false, isWindows: true, isLinux: false)?['name'],
        'Inkveil-v1.5.0-windows-x64.msi',
      );
      expect(
        UpdateService.selectAssetForPlatform(assets, isAndroid: false, isWindows: false, isLinux: true)?['name'],
        'Inkveil-v1.5.0-linux-amd64.deb',
      );
    });
  });

  group('UpdateService.parseSha256Sums', () {
    test('extracts exact lowercase hash ignoring unrelated entries', () {
      final hashA = 'a' * 64;
      final hashB = 'B' * 64;
      final sums = '''
$hashA  Inkveil-v1.5.0-android.apk
$hashB *Inkveil-v1.5.0-linux-amd64.deb
''';
      expect(UpdateService.parseSha256Sums(sums, 'Inkveil-v1.5.0-android.apk'), hashA);
      expect(UpdateService.parseSha256Sums(sums, 'Inkveil-v1.5.0-linux-amd64.deb'), hashB.toLowerCase());
      expect(UpdateService.parseSha256Sums(sums, 'missing.exe'), isNull);
    });

    test('parses grep-prefixed SHA256SUMS.txt lines safely', () {
      final hashAndroid = 'd' * 64;
      final hashLinux = 'e' * 64;
      final sums = '''
artifacts/release-android/android.sha256:$hashAndroid  Inkveil-v1.4.3.0-android.apk
artifacts/release-linux/linux.sha256:$hashLinux  Inkveil-v1.4.3.0-linux-amd64.deb
''';
      expect(
        UpdateService.parseSha256Sums(sums, 'Inkveil-v1.4.3.0-android.apk'),
        hashAndroid,
      );
      expect(
        UpdateService.parseSha256Sums(sums, 'Inkveil-v1.4.3.0-linux-amd64.deb'),
        hashLinux,
      );
    });

    test('prefers ABI-specific APK when available on Android', () {
      final abiAssets = [
        {'name': 'Inkveil-v1.5.0-android.apk', 'browser_download_url': 'https://x/universal.apk'},
        {'name': 'Inkveil-v1.5.0-android-arm64-v8a.apk', 'browser_download_url': 'https://x/arm64.apk'},
        {'name': 'Inkveil-v1.5.0-android-armeabi-v7a.apk', 'browser_download_url': 'https://x/armv7.apk'},
      ];
      expect(
        UpdateService.selectAssetForPlatform(
          abiAssets,
          isAndroid: true,
          isWindows: false,
          isLinux: false,
          preferredAbi: 'arm64-v8a',
        )?['name'],
        'Inkveil-v1.5.0-android-arm64-v8a.apk',
      );
    });
  });

  group('UpdateService.parseLatestReleaseJson', () {
    test('ignores drafts, prereleases, and older versions', () {
      final base = {
        'tag_name': 'v1.5.0',
        'draft': false,
        'prerelease': false,
        'body': 'New release',
        'html_url': 'https://github.com/chalot28/Inkveil/releases/tag/v1.5.0',
        'assets': [
          {
            'name': 'Inkveil-v1.5.0-linux-amd64.deb',
            'browser_download_url': 'https://example.com/inkveil.deb',
            'size': 76000000,
          },
        ],
      };

      expect(
        UpdateService.parseLatestReleaseJson(
          {...base, 'draft': true},
          installedVersion: '1.4.0',
          isAndroid: false,
          isWindows: false,
          isLinux: true,
        ),
        isNull,
      );
      expect(
        UpdateService.parseLatestReleaseJson(
          {...base, 'prerelease': true},
          installedVersion: '1.4.0',
          isAndroid: false,
          isWindows: false,
          isLinux: true,
        ),
        isNull,
      );
      expect(
        UpdateService.parseLatestReleaseJson(
          base,
          installedVersion: '1.5.0',
          isAndroid: false,
          isWindows: false,
          isLinux: true,
        ),
        isNull,
      );

      final info = UpdateService.parseLatestReleaseJson(
        base,
        installedVersion: '1.4.0',
        isAndroid: false,
        isWindows: false,
        isLinux: true,
        sha256SumsContent: '${'c' * 64}  Inkveil-v1.5.0-linux-amd64.deb\n',
      );
      expect(info, isNotNull);
      expect(info!.version, '1.5.0');
      expect(info.expectedSha256, 'c' * 64);
      expect(info.formattedSize, '72.5 MB');
    });
  });

  group('UpdateService.computeFileSha256', () {
    test('computes accurate SHA-256 of a local file', () async {
      final dir = await Directory.systemTemp.createTemp('inkveil_upd_test_');
      addTearDown(() => dir.delete(recursive: true));
      final f = File('${dir.path}/sample.bin');
      final bytes = utf8.encode('Inkveil verified update payload');
      await f.writeAsBytes(bytes);
      final expected = crypto.sha256.convert(bytes).toString();
      expect(await UpdateService.computeFileSha256(f), equals(expected));
    });
  });
}
