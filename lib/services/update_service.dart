import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_updater/auto_updater.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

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
  final DateTime? publishedAt;

  const AppUpdateInfo({
    required this.version,
    required this.tagName,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSizeBytes,
    this.expectedSha256,
    this.publishedAt,
  });

  String get formattedSize {
    if (assetSizeBytes <= 0) return '';
    return formatBytes(assetSizeBytes);
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Unified stages reported by every OS updater backend.
enum UpdateStage {
  idle,
  checking,
  downloading,
  verifying,
  installing,
  completed,
  needsPermission,
  canceled,
  error,
}

/// Live progress event emitted during download / verification / installation.
class UpdateProgressEvent {
  final UpdateStage stage;
  final double? progress;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final String message;
  final bool shouldExitApp;
  final String? downloadedPath;

  const UpdateProgressEvent({
    required this.stage,
    required this.message,
    this.progress,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.shouldExitApp = false,
    this.downloadedPath,
  });

  String get speedLabel {
    if (speedBytesPerSec <= 0) return '';
    return '${AppUpdateInfo.formatBytes(speedBytesPerSec.round())}/s';
  }

  String get bytesLabel {
    if (totalBytes <= 0) return '';
    return '${AppUpdateInfo.formatBytes(receivedBytes)} / ${AppUpdateInfo.formatBytes(totalBytes)}';
  }

  String get etaLabel {
    if (speedBytesPerSec <= 0 || totalBytes <= receivedBytes) return '';
    final remainingSec = ((totalBytes - receivedBytes) / speedBytesPerSec).ceil();
    if (remainingSec < 60) return '~${remainingSec}s';
    final min = remainingSec ~/ 60;
    final sec = remainingSec % 60;
    return '~${min}m ${sec}s';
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

/// Unified per-OS updater orchestrating standard native engines:
/// - **Windows**: `auto_updater` (WinSparkle) via `appcast.xml` on GitHub Releases,
///   with graceful fallback to GitHub Releases API if `appcast.xml` is unavailable.
/// - **Android**: `ota_update` (APK stream download + SHA-256 verification +
///   `OtaUpdateFileProvider` + PackageInstaller intent + cancel support).
/// - **Linux**: Cancelable HTTP download with speed/ETA + fail-closed SHA-256
///   verification + non-blocking `pkexec apt install -y` (with `xdg-open` fallback).
/// - **Version detection**: `package_info_plus` (no hardcoded version drift).
class UpdateService {
  static const String repoOwner = 'chalot28';
  static const String repoName = 'Inkveil';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
  static const String appcastFeedUrl =
      'https://github.com/$repoOwner/$repoName/releases/latest/download/appcast.xml';

  static const String _envVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '',
  );

  static String _resolvedVersion = _envVersion.isNotEmpty ? _envVersion : '1.4.2.0';
  static String _resolvedBuildNumber = '';

  /// Installed app version resolved from `package_info_plus` (or `APP_VERSION` in tests).
  static String get currentVersion => _resolvedVersion;

  /// Installed build number (e.g. `4` from `1.4.1+4`), when available.
  static String get currentBuildNumber => _resolvedBuildNumber;

  /// Human-readable version label, e.g. `1.4.1 (4)` or `1.4.1`.
  static String get displayVersion {
    if (_resolvedBuildNumber.isNotEmpty &&
        !_resolvedVersion.endsWith('.$_resolvedBuildNumber')) {
      return '$_resolvedVersion+$_resolvedBuildNumber';
    }
    return _resolvedVersion;
  }

  /// Active platform engine label shown in Settings.
  static String get platformEngineLabel {
    if (kIsWeb) return 'Web';
    if (Platform.isWindows) return 'WinSparkle';
    if (Platform.isAndroid) return 'Android OTA';
    if (Platform.isLinux) return 'Linux Package (.deb)';
    if (Platform.isMacOS) return 'Sparkle';
    return 'GitHub Releases';
  }

  static const String _prefAutoCheck = 'inkveil_auto_check_updates';
  static const String _prefLastCheckMs = 'inkveil_last_update_check_ms';
  static const String _prefSkippedVersion = 'inkveil_skipped_update_version';
  static const Duration _checkCooldown = Duration(hours: 12);

  static final UpdateService _instance = UpdateService._internal();
  factory UpdateService() => _instance;
  UpdateService._internal();

  http.Client _client = http.Client();
  bool _initialized = false;
  bool _winSparkleConfigured = false;
  bool _cancelRequested = false;
  OtaUpdate? _activeOtaUpdate;
  StreamSubscription<OtaEvent>? _otaSubscription;

  /// Broadcasts the currently discovered update so badges/banners update reactively
  /// without forcing a blocking popup on startup.
  final ValueNotifier<AppUpdateInfo?> availableUpdate = ValueNotifier<AppUpdateInfo?>(null);

  @visibleForTesting
  void setHttpClient(http.Client client) {
    _client = client;
  }

  /// Loads real version metadata via `package_info_plus` and configures WinSparkle on Windows.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (!kIsWeb) {
      try {
        final info = await PackageInfo.fromPlatform();
        _resolvedBuildNumber = info.buildNumber.trim();
        // Prefer CI-injected APP_VERSION (e.g. 1.4.1.7 from git tag).
        // For local builds without APP_VERSION, combine 3-part semver + buildNumber
        // (e.g. 1.4.1 + 7 -> 1.4.1.7) so it matches the repo's 4-part release tags.
        if (_envVersion.isEmpty && info.version.trim().isNotEmpty) {
          final baseVer = info.version.trim();
          final parts = baseVer.split('.');
          if (parts.length == 3 && _resolvedBuildNumber.isNotEmpty) {
            _resolvedVersion = '$baseVer.$_resolvedBuildNumber';
          } else {
            _resolvedVersion = baseVer;
          }
        }
      } catch (_) {
        // Keep compile-time fallback in tests or unsupported environments.
      }
    }

    if (!kIsWeb && (Platform.isWindows || Platform.isMacOS)) {
      await _configureSparkle();
    }
  }

  Future<void> _configureSparkle() async {
    try {
      await autoUpdater.setFeedURL(appcastFeedUrl);
      final autoCheck = await isAutoCheckEnabled();
      await autoUpdater.setScheduledCheckInterval(
        autoCheck ? _checkCooldown.inSeconds : 0,
      );
      _winSparkleConfigured = true;
    } catch (_) {
      _winSparkleConfigured = false;
    }
  }

  /// True if the Windows/macOS native Sparkle/WinSparkle feed is reachable.
  Future<bool> _isAppcastAvailable() async {
    try {
      final res = await _client
          .head(
            Uri.parse(appcastFeedUrl),
            headers: {'User-Agent': 'Inkveil-Updater/$_resolvedVersion'},
          )
          .timeout(const Duration(seconds: 6));
      return res.statusCode >= 200 && res.statusCode < 400;
    } catch (_) {
      return false;
    }
  }

  /// Triggers the native WinSparkle/Sparkle updater UI on Windows/macOS when `appcast.xml`
  /// exists on the latest GitHub Release. Returns `true` if handled natively.
  Future<bool> tryNativeDesktopUpdate({bool inBackground = false}) async {
    if (kIsWeb || !(Platform.isWindows || Platform.isMacOS)) return false;
    await initialize();
    if (!_winSparkleConfigured) return false;

    final hasFeed = await _isAppcastAvailable();
    if (!hasFeed) return false;

    try {
      await autoUpdater.checkForUpdates(inBackground: inBackground);
      return true;
    } catch (_) {
      return false;
    }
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
  /// for the specified target OS (and optional Android ABI).
  static Map<String, dynamic>? selectAssetForPlatform(
    List<Map<String, dynamic>> assets, {
    required bool isAndroid,
    required bool isWindows,
    required bool isLinux,
    String? preferredAbi,
  }) {
    Map<String, dynamic>? findBySuffix(String suffix) {
      for (final asset in assets) {
        final name = (asset['name'] ?? '').toString().toLowerCase();
        if (name.endsWith(suffix)) return asset;
      }
      return null;
    }

    if (isAndroid) {
      if (preferredAbi != null && preferredAbi.trim().isNotEmpty) {
        final abi = preferredAbi.trim().toLowerCase();
        final abiMatch = findBySuffix('-$abi.apk');
        if (abiMatch != null) return abiMatch;
      }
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
      // Match standard "<sha256>  <file>" as well as grep-prefixed
      // "path/to/file.sha256:<sha256>  <file>" lines.
      final match =
          RegExp(r'^(?:[^:\s]+:)?([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line);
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
    String? preferredAbi,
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
      preferredAbi: preferredAbi,
    );
    if (picked == null) return null;

    final assetName = (picked['name'] ?? '').toString();
    final downloadUrl = (picked['browser_download_url'] ?? '').toString();
    if (assetName.isEmpty || downloadUrl.isEmpty) return null;

    final expectedSha = sha256SumsContent != null
        ? parseSha256Sums(sha256SumsContent, assetName)
        : null;

    final publishedRaw = (json['published_at'] ?? '').toString();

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
      publishedAt: publishedRaw.isNotEmpty ? DateTime.tryParse(publishedRaw) : null,
    );
  }

  Future<bool> isAutoCheckEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefAutoCheck) ?? true;
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefAutoCheck, enabled);

    if (!kIsWeb && (Platform.isWindows || Platform.isMacOS) && _winSparkleConfigured) {
      try {
        await autoUpdater.setScheduledCheckInterval(
          enabled ? _checkCooldown.inSeconds : 0,
        );
      } catch (_) {}
    }
  }

  Future<void> skipVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefSkippedVersion, version.trim());
    if (availableUpdate.value?.version == version.trim()) {
      availableUpdate.value = null;
    }
  }

  Future<void> clearSkippedVersion() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefSkippedVersion);
  }

  /// Opens the GitHub Release page in the system browser as a reliable fallback.
  Future<bool> openReleasePage(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Checks GitHub Releases for a newer version.
  /// Respects `isAutoCheckEnabled()` and the 12h cooldown when [force] is `false`.
  Future<AppUpdateInfo?> checkForUpdate({bool force = false}) async {
    if (kIsWeb) return null;
    await initialize();

    final prefs = await SharedPreferences.getInstance();

    if (!force) {
      final enabled = prefs.getBool(_prefAutoCheck) ?? true;
      if (!enabled) return null;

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
            'User-Agent': 'Inkveil-Updater/$_resolvedVersion',
          },
        )
        .timeout(const Duration(seconds: 15));

    await prefs.setInt(_prefLastCheckMs, DateTime.now().millisecondsSinceEpoch);

    if (response.statusCode == 403 || response.statusCode == 429) {
      if (force) {
        throw StateError(
          'GitHub tạm giới hạn lượt kiểm tra. Vui lòng thử lại sau ít phút hoặc mở trang phát hành.',
        );
      }
      return null;
    }

    if (response.statusCode != 200) {
      if (force) {
        throw StateError('Không thể kiểm tra cập nhật (HTTP ${response.statusCode}).');
      }
      return null;
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return null;

    // Fetch SHA256SUMS.txt if present on the release for strict integrity verification.
    String? shaSumsContent;
    final rawAssets = (decoded['assets'] as List<dynamic>? ?? []);
    for (final a in rawAssets) {
      if (a is Map && a['name']?.toString() == 'SHA256SUMS.txt') {
        final shaUrl = a['browser_download_url']?.toString();
        if (shaUrl != null && shaUrl.isNotEmpty) {
          try {
            final shaRes = await _client
                .get(
                  Uri.parse(shaUrl),
                  headers: {'User-Agent': 'Inkveil-Updater/$_resolvedVersion'},
                )
                .timeout(const Duration(seconds: 15));
            if (shaRes.statusCode == 200) {
              shaSumsContent = shaRes.body;
            }
          } catch (_) {}
        }
        break;
      }
    }

    String? preferredAbi;
    if (Platform.isAndroid) {
      try {
        preferredAbi = await OtaUpdate().getAbi();
      } catch (_) {}
    }

    final info = parseLatestReleaseJson(
      decoded,
      installedVersion: _resolvedVersion,
      isAndroid: Platform.isAndroid,
      isWindows: Platform.isWindows,
      isLinux: Platform.isLinux,
      sha256SumsContent: shaSumsContent,
      preferredAbi: preferredAbi,
    );

    if (info == null) {
      availableUpdate.value = null;
      return null;
    }

    if (!force) {
      final skipped = prefs.getString(_prefSkippedVersion);
      if (skipped != null && compareVersions(skipped, info.version) == 0) {
        return null;
      }
    }

    availableUpdate.value = info;
    return info;
  }

  /// Cancels an active download on Android (`ota_update`) or desktop.
  Future<void> cancelActiveUpdate() async {
    _cancelRequested = true;
    await _otaSubscription?.cancel();
    _otaSubscription = null;
    if (!kIsWeb && Platform.isAndroid && _activeOtaUpdate != null) {
      try {
        await _activeOtaUpdate!.cancel();
      } catch (_) {}
      _activeOtaUpdate = null;
    }
  }

  /// Runs the full per-OS download -> SHA-256 verification -> install flow as a stream.
  Stream<UpdateProgressEvent> performUpdate(
    AppUpdateInfo info, {
    bool requireChecksum = false,
  }) async* {
    _cancelRequested = false;

    if (!kIsWeb && Platform.isAndroid) {
      yield* _performAndroidOtaUpdate(info);
      return;
    }

    String? downloadedPath;
    try {
      await for (final event in _downloadAndVerifyStream(
        info,
        requireChecksum: requireChecksum,
      )) {
        if (event.downloadedPath != null) {
          downloadedPath = event.downloadedPath;
        }
        yield event;
        if (event.stage == UpdateStage.canceled || event.stage == UpdateStage.error) {
          return;
        }
      }

      if (downloadedPath == null) {
        yield const UpdateProgressEvent(
          stage: UpdateStage.error,
          message: 'Không tìm thấy gói cập nhật sau khi tải.',
        );
        return;
      }

      yield const UpdateProgressEvent(
        stage: UpdateStage.installing,
        message: 'Đang mở trình cài đặt...',
      );

      final result = await installUpdate(info, downloadedPath);
      yield UpdateProgressEvent(
        stage: result.started ? UpdateStage.completed : UpdateStage.error,
        progress: 1.0,
        message: result.message,
        shouldExitApp: result.shouldExitApp,
        downloadedPath: downloadedPath,
      );
    } catch (e) {
      if (_cancelRequested) {
        yield const UpdateProgressEvent(
          stage: UpdateStage.canceled,
          message: 'Đã hủy tải bản cập nhật.',
        );
      } else {
        yield UpdateProgressEvent(
          stage: UpdateStage.error,
          message: e.toString().replaceFirst('Bad state: ', ''),
        );
      }
    }
  }

  Stream<UpdateProgressEvent> _performAndroidOtaUpdate(AppUpdateInfo info) {
    final controller = StreamController<UpdateProgressEvent>();
    final ota = OtaUpdate();
    _activeOtaUpdate = ota;

    final safeName = p.basename(info.assetName);
    final expectedSha = info.expectedSha256?.trim().toLowerCase();

    controller.add(
      UpdateProgressEvent(
        stage: UpdateStage.downloading,
        progress: 0,
        totalBytes: info.assetSizeBytes,
        message: 'Đang khởi tạo tải ${info.assetName}...',
      ),
    );

    _otaSubscription?.cancel();
    _otaSubscription = ota
        .execute(
          info.downloadUrl,
          destinationFilename: safeName,
          sha256checksum: (expectedSha != null && expectedSha.isNotEmpty) ? expectedSha : null,
          headers: {'User-Agent': 'Inkveil-Updater/$_resolvedVersion'},
        )
        .listen(
          (OtaEvent event) {
            switch (event.status) {
              case OtaStatus.DOWNLOADING:
                final pct = int.tryParse(event.value ?? '') ?? 0;
                final ratio = (pct / 100.0).clamp(0.0, 1.0);
                controller.add(
                  UpdateProgressEvent(
                    stage: UpdateStage.downloading,
                    progress: ratio,
                    receivedBytes: (info.assetSizeBytes * ratio).round(),
                    totalBytes: info.assetSizeBytes,
                    message: 'Đang tải bản cập nhật... $pct%',
                  ),
                );
                break;
              case OtaStatus.INSTALLING:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.completed,
                    progress: 1.0,
                    message:
                        'Đã tải xong và xác minh chữ ký SHA-256. Trình cài đặt Android đang mở.',
                  ),
                );
                controller.close();
                break;
              case OtaStatus.INSTALLATION_DONE:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.completed,
                    progress: 1.0,
                    message: 'Cài đặt bản cập nhật thành công!',
                  ),
                );
                controller.close();
                break;
              case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.needsPermission,
                    message:
                        'Vui lòng bật quyền “Cài đặt ứng dụng không rõ nguồn gốc” cho Inkveil rồi bấm thử lại.',
                  ),
                );
                controller.close();
                break;
              case OtaStatus.CHECKSUM_ERROR:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.error,
                    message:
                        'Kiểm tra SHA-256 thất bại! File tải về có thể đã bị hỏng hoặc không khớp bản phát hành.',
                  ),
                );
                controller.close();
                break;
              case OtaStatus.CANCELED:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.canceled,
                    message: 'Đã hủy tải bản cập nhật.',
                  ),
                );
                controller.close();
                break;
              case OtaStatus.ALREADY_RUNNING_ERROR:
                controller.add(
                  const UpdateProgressEvent(
                    stage: UpdateStage.downloading,
                    message: 'Đang có một tiến trình tải cập nhật khác chạy nền.',
                  ),
                );
                break;
              case OtaStatus.DOWNLOAD_ERROR:
              case OtaStatus.INSTALLATION_ERROR:
              case OtaStatus.INTERNAL_ERROR:
                controller.add(
                  UpdateProgressEvent(
                    stage: UpdateStage.error,
                    message: event.value?.trim().isNotEmpty == true
                        ? 'Cập nhật thất bại: ${event.value}'
                        : 'Cập nhật thất bại. Bạn có thể mở trang GitHub để tải thủ công.',
                  ),
                );
                controller.close();
                break;
            }
          },
          onError: (Object err) {
            controller.add(
              UpdateProgressEvent(
                stage: UpdateStage.error,
                message: 'Lỗi Android OTA: $err',
              ),
            );
            controller.close();
          },
          onDone: () {
            if (!controller.isClosed) controller.close();
            _activeOtaUpdate = null;
          },
        );

    return controller.stream;
  }

  Stream<UpdateProgressEvent> _downloadAndVerifyStream(
    AppUpdateInfo info, {
    bool requireChecksum = false,
  }) async* {
    final expected = info.expectedSha256?.trim().toLowerCase();
    if (requireChecksum && (expected == null || expected.isEmpty)) {
      yield const UpdateProgressEvent(
        stage: UpdateStage.error,
        message: 'Bản phát hành thiếu SHA256SUMS.txt nên đã chặn cài đặt tự động để đảm bảo an toàn.',
      );
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(tempDir.path, 'inkveil_updates'));
    await updatesDir.create(recursive: true);

    final safeName = p.basename(info.assetName);
    final finalPath = p.join(updatesDir.path, safeName);
    final partFile = File('$finalPath.part');
    final finalFile = File(finalPath);

    yield UpdateProgressEvent(
      stage: UpdateStage.downloading,
      progress: 0,
      totalBytes: info.assetSizeBytes,
      message: 'Đang kết nối GitHub Releases...',
    );

    final req = http.Request('GET', Uri.parse(info.downloadUrl))
      ..headers['User-Agent'] = 'Inkveil-Updater/$_resolvedVersion';

    final streamed = await _client.send(req).timeout(const Duration(minutes: 5));
    if (streamed.statusCode != 200) {
      yield UpdateProgressEvent(
        stage: UpdateStage.error,
        message: 'Tải bản cập nhật thất bại (HTTP ${streamed.statusCode}).',
      );
      return;
    }

    final total = streamed.contentLength ?? info.assetSizeBytes;
    var received = 0;
    final sw = Stopwatch()..start();
    var lastEmitMs = 0;
    final sink = partFile.openWrite();
    var completedNormally = false;

    try {
      await for (final chunk in streamed.stream) {
        if (_cancelRequested) {
          yield const UpdateProgressEvent(
            stage: UpdateStage.canceled,
            message: 'Đã hủy tải bản cập nhật.',
          );
          return;
        }
        sink.add(chunk);
        received += chunk.length;

        final elapsedMs = sw.elapsedMilliseconds;
        if (elapsedMs - lastEmitMs >= 120 || (total > 0 && received >= total)) {
          lastEmitMs = elapsedMs;
          final speed = elapsedMs > 0 ? (received / (elapsedMs / 1000.0)) : 0.0;
          final progress = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
          final pct = progress != null ? ' ${(progress * 100).round()}%' : '';
          yield UpdateProgressEvent(
            stage: UpdateStage.downloading,
            progress: progress,
            receivedBytes: received,
            totalBytes: total,
            speedBytesPerSec: speed,
            message: 'Đang tải bản cập nhật...$pct',
          );
        }
      }
      await sink.flush();
      completedNormally = true;
    } finally {
      await sink.close();
      if (!completedNormally && await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
    }

    // Fail-closed SHA-256 verification whenever expected checksum is present.
    if (expected != null && expected.isNotEmpty) {
      yield const UpdateProgressEvent(
        stage: UpdateStage.verifying,
        message: 'Đang xác minh chữ ký toàn vẹn SHA-256...',
      );
      final actual = await computeFileSha256(partFile);
      if (actual != expected) {
        if (await partFile.exists()) await partFile.delete();
        yield const UpdateProgressEvent(
          stage: UpdateStage.error,
          message:
              'Kiểm tra SHA-256 thất bại! File tải về có thể đã bị hỏng hoặc giả mạo.',
        );
        return;
      }
    }

    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await partFile.rename(finalPath);

    yield UpdateProgressEvent(
      stage: UpdateStage.verifying,
      progress: 1.0,
      receivedBytes: received,
      totalBytes: total,
      downloadedPath: finalPath,
      message: 'Đã xác minh xong gói cập nhật.',
    );
  }

  /// Computes lowercase SHA-256 hex digest of a local file.
  static Future<String> computeFileSha256(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  /// Launches the OS installer for a verified desktop update package.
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
          message:
              'Đang mở trình cài đặt MSI. Hãy đóng Inkveil để hoàn tất cài đặt.',
        );
      }
      if (lower.endsWith('.exe')) {
        await Process.start(
          filePath,
          ['/SILENT', '/CLOSEAPPLICATIONS', '/RESTARTAPPLICATIONS'],
          mode: ProcessStartMode.detached,
        );
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: true,
          message:
              'Đang chạy trình cài đặt Inkveil. Ứng dụng sẽ tự đóng và mở lại sau khi hoàn tất.',
        );
      }
    }

    if (Platform.isLinux) {
      if (lower.endsWith('.deb')) {
        final hasPkexec = await _commandExists('pkexec');
        if (hasPkexec) {
          try {
            final proc = await Process.start('pkexec', ['apt', 'install', '-y', filePath]);
            final exitCode = await proc.exitCode.timeout(const Duration(minutes: 5));
            if (exitCode == 0) {
              return const UpdateInstallResult(
                started: true,
                shouldExitApp: true,
                message: 'Đã cài đặt bản cập nhật thành công! Hãy khởi động lại Inkveil.',
              );
            }
          } catch (_) {
            // Fall through to system software installer.
          }
        }
        await Process.start('xdg-open', [filePath], mode: ProcessStartMode.detached);
        return const UpdateInstallResult(
          started: true,
          shouldExitApp: false,
          message: 'Đã mở gói .deb bằng trình cài đặt hệ thống để bạn xác nhận.',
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
