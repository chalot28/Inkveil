import 'dart:async';
import 'package:crypto/crypto.dart' as crypto;
import 'dart:convert';

/// Reasons why [SmartSyncScheduler] decided to sync (or skip syncing).
enum SyncTriggerReason {
  skipUnchanged,
  skipBelowThreshold,
  skipCooldown,
  thresholdReached,
  idleAfterEdit,
  maxDirtyAge,
  exitFlush,
  manualSave,
}

/// Pure, testable policy evaluator for smart adaptive cloud sync.
///
/// Prevents spamming the Cloudflare Worker / Turso on every keystroke while
/// still guaranteeing edits are automatically compressed & synced based on
/// real editing behavior:
/// 1. Deduplicates by SHA-256 hash (typing "a" then deleting "a" => 0 requests).
/// 2. Syncs immediately when edit delta >= [deltaThresholdChars] (if cooldown passed).
/// 3. Syncs automatically when the user pauses for [idleDuration].
/// 4. Guarantees a checkpoint sync at least every [maxDirtyAge] during long sessions
///    (e.g., continuous meeting note-taking / live dictation).
/// 5. Always flushes on note exit (`flushOnExit`) or manual save (`manualSave`).
class SmartSyncPolicy {
  final int deltaThresholdChars;
  final int minIdleDeltaChars;
  final Duration cooldown;
  final Duration idleDuration;
  final Duration maxDirtyAge;

  const SmartSyncPolicy({
    this.deltaThresholdChars = 250,
    this.minIdleDeltaChars = 12,
    this.cooldown = const Duration(seconds: 30),
    this.idleDuration = const Duration(seconds: 12),
    this.maxDirtyAge = const Duration(minutes: 2),
  });

  static String computeFingerprint(String title, String content) {
    final bytes = utf8.encode('$title\u0000$content');
    return crypto.sha256.convert(bytes).toString();
  }

  /// Calculates edit distance proxy (fast, O(n) prefix/suffix delta).
  static int estimateCharDelta(String a, String b) {
    if (a == b) return 0;
    final lenDiff = (a.length - b.length).abs();
    final minLen = a.length < b.length ? a.length : b.length;

    var prefix = 0;
    while (prefix < minLen && a.codeUnitAt(prefix) == b.codeUnitAt(prefix)) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < (minLen - prefix) &&
        a.codeUnitAt(a.length - 1 - suffix) ==
            b.codeUnitAt(b.length - 1 - suffix)) {
      suffix++;
    }

    final changedSpan = (a.length - prefix - suffix) > (b.length - prefix - suffix)
        ? (a.length - prefix - suffix)
        : (b.length - prefix - suffix);
    return changedSpan > lenDiff ? changedSpan : lenDiff;
  }

  SyncTriggerReason evaluate({
    required String currentHash,
    required String? lastSyncedHash,
    required int charDelta,
    required bool titleChanged,
    required DateTime now,
    required DateTime? firstDirtyAt,
    required DateTime? lastSyncedAt,
    required bool isIdle,
    required bool isExit,
    required bool isManual,
  }) {
    if (lastSyncedHash != null && currentHash == lastSyncedHash) {
      return SyncTriggerReason.skipUnchanged;
    }
    if (isManual) return SyncTriggerReason.manualSave;
    if (isExit) return SyncTriggerReason.exitFlush;

    final cooldownElapsed = lastSyncedAt == null ||
        now.difference(lastSyncedAt) >= cooldown;
    final dirtyAgeExceeded = firstDirtyAt != null &&
        now.difference(firstDirtyAt) >= maxDirtyAge;

    if (dirtyAgeExceeded && cooldownElapsed) {
      return SyncTriggerReason.maxDirtyAge;
    }

    if (charDelta >= deltaThresholdChars || (titleChanged && charDelta >= 3)) {
      return cooldownElapsed
          ? SyncTriggerReason.thresholdReached
          : SyncTriggerReason.skipCooldown;
    }

    if (isIdle && (charDelta >= minIdleDeltaChars || titleChanged)) {
      return cooldownElapsed
          ? SyncTriggerReason.idleAfterEdit
          : SyncTriggerReason.skipCooldown;
    }

    return SyncTriggerReason.skipBelowThreshold;
  }

  static bool shouldSync(SyncTriggerReason reason) {
    return reason == SyncTriggerReason.thresholdReached ||
        reason == SyncTriggerReason.idleAfterEdit ||
        reason == SyncTriggerReason.maxDirtyAge ||
        reason == SyncTriggerReason.exitFlush ||
        reason == SyncTriggerReason.manualSave;
  }
}

/// Stateful per-editor coordinator implementing [SmartSyncPolicy].
class SmartSyncScheduler {
  final SmartSyncPolicy policy;
  final Future<bool> Function(SyncTriggerReason reason) onSync;

  Timer? _idleTimer;
  Timer? _maxAgeTimer;
  String? _lastSyncedHash;
  String _lastSyncedTitle = '';
  String _lastSyncedContent = '';
  DateTime? _firstDirtyAt;
  DateTime? _lastSyncedAt;
  bool _isSyncing = false;

  SmartSyncScheduler({
    this.policy = const SmartSyncPolicy(),
    required this.onSync,
  });

  bool get isSyncing => _isSyncing;
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Seeds the baseline snapshot when an existing note is opened (so opening
  /// without editing never triggers a redundant sync).
  void markSynced({
    required String title,
    required String content,
    DateTime? at,
  }) {
    _lastSyncedTitle = title;
    _lastSyncedContent = content;
    _lastSyncedHash = SmartSyncPolicy.computeFingerprint(title, content);
    _lastSyncedAt = at ?? DateTime.now();
    _firstDirtyAt = null;
    _idleTimer?.cancel();
    _maxAgeTimer?.cancel();
  }

  /// Called after every local SQLite auto-save to decide whether to schedule
  /// or immediately trigger a compressed cloud sync.
  Future<SyncTriggerReason> notifyLocalSaved({
    required String title,
    required String content,
  }) async {
    final now = DateTime.now();
    final hash = SmartSyncPolicy.computeFingerprint(title, content);
    if (_lastSyncedHash != null && hash == _lastSyncedHash) {
      _firstDirtyAt = null;
      _idleTimer?.cancel();
      _maxAgeTimer?.cancel();
      return SyncTriggerReason.skipUnchanged;
    }

    _firstDirtyAt ??= now;
    final charDelta = SmartSyncPolicy.estimateCharDelta(
          _lastSyncedContent,
          content,
        ) +
        SmartSyncPolicy.estimateCharDelta(_lastSyncedTitle, title);
    final titleChanged = title != _lastSyncedTitle;

    // Schedule/reset idle commit timer
    _idleTimer?.cancel();
    _idleTimer = Timer(policy.idleDuration, () {
      _runIfNeeded(title: title, content: content, isIdle: true);
    });

    // Ensure max-dirty-age checkpoint timer is armed during continuous edits
    _maxAgeTimer ??= Timer(policy.maxDirtyAge, () {
      _maxAgeTimer = null;
      _runIfNeeded(title: title, content: content, isIdle: false);
    });

    final reason = policy.evaluate(
      currentHash: hash,
      lastSyncedHash: _lastSyncedHash,
      charDelta: charDelta,
      titleChanged: titleChanged,
      now: now,
      firstDirtyAt: _firstDirtyAt,
      lastSyncedAt: _lastSyncedAt,
      isIdle: false,
      isExit: false,
      isManual: false,
    );

    if (SmartSyncPolicy.shouldSync(reason)) {
      await _executeSync(title: title, content: content, reason: reason);
    }
    return reason;
  }

  /// Immediately syncs if there are unsynced changes (used on manual save or exit).
  Future<bool> flushNow({
    required String title,
    required String content,
    required bool isExit,
  }) async {
    _idleTimer?.cancel();
    _maxAgeTimer?.cancel();
    _maxAgeTimer = null;

    final hash = SmartSyncPolicy.computeFingerprint(title, content);
    final reason = policy.evaluate(
      currentHash: hash,
      lastSyncedHash: _lastSyncedHash,
      charDelta: SmartSyncPolicy.estimateCharDelta(_lastSyncedContent, content),
      titleChanged: title != _lastSyncedTitle,
      now: DateTime.now(),
      firstDirtyAt: _firstDirtyAt,
      lastSyncedAt: _lastSyncedAt,
      isIdle: false,
      isExit: isExit,
      isManual: !isExit,
    );

    if (!SmartSyncPolicy.shouldSync(reason)) return false;
    return await _executeSync(title: title, content: content, reason: reason);
  }

  Future<void> _runIfNeeded({
    required String title,
    required String content,
    required bool isIdle,
  }) async {
    final hash = SmartSyncPolicy.computeFingerprint(title, content);
    final reason = policy.evaluate(
      currentHash: hash,
      lastSyncedHash: _lastSyncedHash,
      charDelta: SmartSyncPolicy.estimateCharDelta(_lastSyncedContent, content),
      titleChanged: title != _lastSyncedTitle,
      now: DateTime.now(),
      firstDirtyAt: _firstDirtyAt,
      lastSyncedAt: _lastSyncedAt,
      isIdle: isIdle,
      isExit: false,
      isManual: false,
    );

    if (SmartSyncPolicy.shouldSync(reason)) {
      await _executeSync(title: title, content: content, reason: reason);
    } else if (reason == SyncTriggerReason.skipCooldown && _lastSyncedAt != null) {
      // Retry right after cooldown expires so edits aren't stranded
      final wait = policy.cooldown - DateTime.now().difference(_lastSyncedAt!);
      if (wait > Duration.zero) {
        _idleTimer?.cancel();
        _idleTimer = Timer(wait + const Duration(milliseconds: 250), () {
          _runIfNeeded(title: title, content: content, isIdle: true);
        });
      }
    }
  }

  Future<bool> _executeSync({
    required String title,
    required String content,
    required SyncTriggerReason reason,
  }) async {
    if (_isSyncing) return false;
    _isSyncing = true;
    try {
      final ok = await onSync(reason);
      if (ok) {
        markSynced(title: title, content: content);
      }
      return ok;
    } finally {
      _isSyncing = false;
    }
  }

  void dispose() {
    _idleTimer?.cancel();
    _maxAgeTimer?.cancel();
    _maxAgeTimer = null;
  }
}
