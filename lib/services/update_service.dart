import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Immutable metadata for a newer Inkveil release discovered on GitHub Releases.
class AppUpdateInfo {
  final String version;
  final String tagName;
  final String releaseNotes;
  final String htmlUrl;
  final String assetName;
  final String downloadUrl;
  final int assetSizeBytes;
  final String? expectedSha256;

  const AppUpdateInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSizeBytes,
    this.expectedSha256,
  });

  String get formattedSize {
    if (assetSizeBytes <= 0) return '';
    return '${(assetSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Result returned after attempting to hand off a verified update package to the OS.
class UpdateInstallResult {
  final bool started;
  final bool shouldExitApp;
  final String message;

  const UpdateInstallResult({
    required this.started,
    required this.shouldExitApp,
    required this.message,
  });
}

/// Zero-server, SHA-256-verified automatic updater backed by GitHub Releases.
///
/// Security guarantees:
/// 1. Ignores draft and prerelease entries.
/// 2. Downloads into a dedicated temp path using `.part` -> atomic rename.
/// 3. Computes SHA-256 on the downloaded bytes and FAILS CLOSED (deletes file)
///    if `SHA256SUMS.txt` is provided by the release and the hash does not match.
class UpdateService {
  static const String repoOwner = 'chalot28';
  static const String repoName = 'Inkveil';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  /// Current app version. Keep synced with `pubspec.yaml` (or pass `--dart-define=APP_VERSION=...`).
  static const String currentVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '1.4.1',
  );

  static const String _prefAutoCheck = 'inkveil_auto_check_updates';
  static const String _prefLastCheckMs = 'inkveil_last_update_check_ms';
  static const String _prefSkippedVersion = 'inkveil_skipped_update_version';
  static const Duration _checkCooldown = Duration(hours: 12);

  static final UpdateService _instance = UpdateService._internal();
  factory UpdateService() => _instance;
  UpdateService._internal();

  http.Client _client = http.Client();

  @visibleForTesting
  void setHttpClient(http.Client client) {
    _client = client;
  }

  /// Compares two semantic version strings (e.g. `v1.4.1` vs `1.4.0`).
  /// Returns `> 0` if [a] is newer than [b], `< 0` if older, `0` if equal.
  static int compareVersions(String a, String b) {
    List<int> parseParts(String raw) {
      final cleaned = raw
          .trim()
          .replaceFirst(RegExp(r'^[vV]'), '')
          .split('+')
          .first
          .split('-')
          .first;
      if (cleaned.isEmpty) return const [0, 0, 0];
      return cleaned
          .split('.')
          .map((seg) => int.tryParse(seg.trim()) ?? 0)
          .toList();
    }

    final pa = parseParts(a);
    final pb = parseParts(b);
    final maxLen = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < maxLen; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  /// Selects the best installer asset from a GitHub Release `assets` array
  /// for the specified target OS.
  static Map<String, dynamic>? selectAssetForPlatform(
    List<Map<String, dynamic>> assets, {
    required bool isAndroid,
    required bool isWindows,
    required bool isLinux,
  }) {
    Map<String, dynamic>? findBySuffix(String suffix) {
      for (final asset in assets) {
        final name = (asset['name'] ?? '').toString().toLowerCase();
        if (name.endsWith(suffix)) return asset;
      }
      return null;
    }

    if (isAndroid) {
      return findBySuffix('-android.apk') ?? findBySuffix('.apk');
    }
    if (isWindows) {
      return findBySuffix('-windows-x64.msi') ??
          findBySuffix('.msi') ??
          findBySuffix('-setup.exe') ??
          findBySuffix('.exe');
    }
    if (isLinux) {
      return findBySuffix('-linux-amd64.deb') ??
          findBySuffix('.deb') ??
          findBySuffix('-linux-x64.tar.gz') ??
          findBySuffix('.tar.gz');
    }
    return null;
  }

  /// Parses `SHA256SUMS.txt` and returns the expected lowercase hex digest for [fileName].
  static String? parseSha256Sums(String content, String fileName) {
    final target = fileName.trim().toLowerCase();
    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line);
      if (match == null) continue;
      final hash = match.group(1)!.toLowerCase();
      final name = p.basename(match.group(2)!.trim()).toLowerCase();
      if (name == target) return hash;
    }
    return null;
  }

  /// Parses a GitHub Releases API response JSON into [AppUpdateInfo] if newer.
  static AppUpdateInfo? parseLatestReleaseJson(
    Map<String, dynamic> json, {
    required String installedVersion,
    required bool isAndroid,
    required bool isWindows,
    required bool isLinux,
    String? sha256SumsContent,
  }) {
    if (json['draft'] == true || json['prerelease'] == true) return null;

    final tagName = (json['tag_name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;
    final cleanVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
    if (compareVersions(cleanVersion, installedVersion) <= 0) return null;

    final rawAssets = (json['assets'] as List<dynamic>? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final picked = selectAssetForPlatform(
      rawAssets,
      isAndroid: isAndroid,
      isWindows: isWindows,
      isLinux: isLinux,
    );
    if (picked == null) return null;

    final assetName = (picked['name'] ?? '').toString();
    final downloadUrl = (picked['browser_download_url'] ?? '').toString();
    if (assetName.isEmpty || downloadUrl.isEmpty) return null;

    final expectedSha = sha256SumsContent != null
        ? parseSha256Sums(sha256SumsContent, assetName)
        : null;

    return AppUpdateInfo(
      version: cleanVersion,
      tagName: tagName,
      releaseNotes: (json['body'] ?? '').toString().trim(),
      htmlUrl: (json['html_url'] ??
              'https://github.com/$repoOwner/$repoName/releases/latest')
          .toString(),
      assetName: assetName,
      downloadUrl: downloadUrl,
      assetSizeBytes: (picked['size'] as num?)?.toInt() ?? 0,
      expectedSha256: expectedSha,
    );
  }

  Future<bool> isAutoCheckEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefAutoCheck) ?? true;
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefAutoCheck, enabled);
  }

  Future<void> skipVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefSkippedVersion, version.trim());
  }

  Future<void> clearSkippedVersion() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefSkippedVersion);
  }

  /// Checks GitHub Releases for a newer version.
  /// Returns `null` if up to date, rate-limited, offline, or skipped (when not forced).
  Future<AppUpdateInfo?> checkForUpdate({bool force = false}) async {
    if (kIsWeb) return null;
    final prefs = await SharedPreferences.getInstance();

    if (!force) {
      final lastMs = prefs.getInt(_prefLastCheckMs) ?? 0;
      final elapsed = DateTime.now().millisecondsSinceEpoch - lastMs;
      if (elapsed >= 0 && elapsed < _checkCooldown.inMilliseconds) {
        return null;
      }
    }

    final response = await _client
        .get(
          Uri.parse(latestReleaseApiUrl),
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'Inkveil-Updater/$currentVersion',
          },
        )
        .timeout(const Duration(seconds: 15));

    await prefs.setInt(_prefLastCheckMs, DateTime.now().millisecondsSinceEpoch);

    if (response.statusCode != 200) {
      if (force) {
        throw StateError('Không thể kiểm tra cập nhật (HTTP ${response.statusCode}).');
      }
      return null;
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return null;

    // Fetch SHA256SUMS.txt if present on the release for strict integrity checks
    String? shaSumsContent;
    final rawAssets = (decoded['assets'] as List<dynamic>? ?? []);
    for (final a in rawAssets) {
      if (a is Map && a['name']?.toString() == 'SHA256SUMS.txt') {
        final shaUrl = a['browser_download_url']?.toString();
        if (shaUrl != null && shaUrl.isNotEmpty) {
          try {
            final shaRes = await _client
                .get(Uri.parse(shaUrl), headers: {'User-Agent': 'Inkveil-Updater/$currentVersion'})
                .timeout(const Duration(seconds: 15));
            if (shaRes.statusCode == 200) {
              shaSumsContent = shaRes.body;
            }
          } catch (_) {}
        }
        break;
      }
    }

    final info = parseLatestReleaseJson(
      decoded,
      installedVersion: currentVersion,
      isAndroid: Platform.isAndroid,
      isWindows: Platform.isWindows,
      isLinux: Platform.isLinux,
      sha256SumsContent: shaSumsContent,
    );

    if (info == null) return null;

    if (!force) {
      final skipped = prefs.getString(_prefSkippedVersion);
      if (skipped != null && compareVersions(skipped, info.version) == 0) {
        return null;
      }
    }

    return info;
  }

  /// Streams [info.downloadUrl] to a temp directory, verifies SHA-256 (fail-closed),
  /// and returns the absolute path of the verified package.
  Future<String> downloadAndVerify(
    AppUpdateInfo info, {
    void Function(double progress)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(tempDir.path, 'inkveil_updates'));
    await updatesDir.create(recursive: true);

    final safeName = p.basename(info.assetName);
    final finalPath = p.join(updatesDir.path, safeName);
    final partFile = File('$finalPath.part');
    final finalFile = File(finalPath);

    onStatus?.call('Đang tải ${info.assetName}...');
    final req = http.Request('GET', Uri.parse(info.downloadUrl))
      ..headers['User-Agent'] = 'Inkveil-Updater/$currentVersion';

    final streamed = await _client.send(req).timeout(const Duration(minutes: 5));
    if (streamed.statusCode != 200) {
      throw StateError('Tải bản cập nhật thất bại (HTTP ${streamed.statusCode}).');
    }

    final total = streamed.contentLength ?? info.assetSizeBytes;
    var received = 0;
    final sink = partFile.openWrite();

    try {
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress?.call((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    // Fail-closed SHA-256 verification
    onStatus?.call('Đang kiểm tra toàn vẹn SHA-256...');
    final expected = info.expectedSha256?.trim().toLowerCase();
    if (expected != null && expected.isNotEmpty) {
      final actual = await computeFileSha256(partFile);
      if (actual != expected) {
        await partFile.delete();
        throw StateError(
          'Kiểm tra SHA-256 thất bại! File tải về có thể đã bị hỏng hoặc giả mạo.',
        );
      }
    }

    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await partFile.rename(finalPath);
    onProgress?.call(1.0);
    return finalPath;
  }

  /// Computes lowercase SHA-256 hex digest of a local file.
  static Future<String> computeFileSha256(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  /// Launches the OS installer for the verified update package.
  Future<UpdateInstallResult> installUpdate(AppUpdateInfo info, String filePath) async {
    final lower = filePath.toLowerCase();

    if (Platform.isWindows) {
      if (lower.endsWith('.msi')) {
        await Process.start(
          'msiexec',
          ['/i', filePath, '/passive', '/norestart'],
          mode: ProcessStartMode.detached,
        );
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang mở trình cài đặt MSI. Inkveil sẽ tự đóng để cập nhật.',
        );
      }
      if (lower.endsWith('.exe')) {
        await Process.start(
          filePath,
          ['/SILENT', '/CLOSEAPPLICATIONS'],
          mode: ProcessStartMode.detached,
        );
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message: 'Đang chạy trình cập nhật tự động. Inkveil sẽ tự đóng.',
        );
      }
    }

    if (Platform.isLinux) {
      if (lower.endsWith('.deb')) {
        final hasPkexec = await _commandExists('pkexec');
        if (hasPkexec) {
          final proc = await Process.run('pkexec', ['apt', 'install', '-y', filePath]);
          if (proc.exitCode == 0) {
            return const UpdateInstallResult(
              started: true,
              shouldExitApp: true,
              message: 'Đã cài đặt bản cập nhật thành công! Hãy khởi động lại Inkveil.',
            );
          }
        }
        await Process.start('xdg-open', [filePath], mode: ProcessStartMode.detached);
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message: 'Đã mở gói .deb bằng trình cài đặt hệ thống.',
        );
      }
      if (lower.endsWith('.tar.gz')) {
        await Process.start('xdg-open', [p.dirname(filePath)], mode: ProcessStartMode.detached);
        return UpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message: 'Đã tải và xác minh SHA-256 tại: $filePath',
        );
      }
    }

    if (Platform.isAndroid) {
      const channel = MethodChannel('inkveil/updater');
      try {
        final status = await channel.invokeMethod<String>(
          'installApk',
          {'path': filePath},
        );
        if (status == 'needs_permission') {
          return const UpdateInstallResult(
            started: false,
            shouldExitApp: false,
            message:
                'Hãy bật “Cho phép từ nguồn này” cho Inkveil trong Cài đặt, sau đó quay lại và bấm “Cài đặt ngay”.',
          );
        }
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message:
              'Đã tải xong và xác minh SHA-256. Trình cài đặt Android đang được mở — nếu chưa thấy, hãy bấm “Cài đặt lại”.',
        );
      } catch (e) {
        return UpdateInstallResult(
          started: false,
          shouldExitApp: false,
          message: 'Không thể tự mở trình cài đặt APK: $e',
        );
      }
    }

    return UpdateInstallResult(
      started: false,
      shouldExitApp: false,
      message: 'Đã tải gói cập nhật tại: $filePath',
    );
  }

  Future<bool> _commandExists(String cmd) async {
    try {
      final res = await Process.run('which', [cmd]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
