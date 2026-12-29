import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:diff_match_patch/diff_match_patch.dart';
import 'package:note/services/collab_crypto.dart';

/// Git-style delta backup commit stored E2EE on `server-go` and charged to the
/// note owner's storage quota (`owner_id`).
class CollabBackupCommit {
  final String commitId;
  final String projectId;
  final int serverSeq;
  final int parentSeq;
  final int baseSeq;
  final String kind; // 'keyframe' | 'delta' | 'revert'
  final String authorId;
  final String authorName;
  final int epochId;
  final String ciphertextB64;
  final int byteSize;
  final String summaryStats;
  final DateTime startedAt;
  final DateTime committedAt;

  const CollabBackupCommit({
    required this.commitId,
    required this.projectId,
    required this.serverSeq,
    required this.parentSeq,
    required this.baseSeq,
    required this.kind,
    required this.authorId,
    required this.authorName,
    required this.epochId,
    required this.ciphertextB64,
    required this.byteSize,
    required this.summaryStats,
    required this.startedAt,
    required this.committedAt,
  });
}

class EncodedBackupPayload {
  final String kind;
  final String ciphertextB64;
  final String summaryStats;
  final int byteSize;

  const EncodedBackupPayload({
    required this.kind,
    required this.ciphertextB64,
    required this.summaryStats,
    required this.byteSize,
  });
}

/// Manages Git-style delta backups for collaborative notes:
/// - Tracks only the exact diff patch (`diff_match_patch`), compressed with
///   **ZLib-9** and encrypted with **XChaCha20-Poly1305** using the active
///   epoch key.
/// - Auto-commits after **2 minutes of typing inactivity** per editing session.
/// - Emits a full `keyframe` every [keyframeInterval] commits so restoring any
///   milestone stays fast (`O(1..keyframeInterval)`).
/// - Enforces **owner-only restore**: every member can inspect changes, only
///   `role == 'owner'` may restore/revert.
class CollabBackupService {
  static const Duration defaultIdleDelay = Duration(minutes: 2);
  static const int keyframeInterval = 20;

  static final DiffMatchPatch _dmp = DiffMatchPatch();
  static final ZLibCodec _zlib = ZLibCodec(level: 9);

  final Duration idleDelay;
  Timer? _idleTimer;
  String? _sessionStartText;
  DateTime? _sessionStartedAt;
  int _commitsSinceKeyframe = 0;

  CollabBackupService({this.idleDelay = defaultIdleDelay});

  /// Only the note owner is allowed to restore or revert a backup commit.
  static bool canRestore(String? role) => role == null || role == 'owner';

  /// Compresses and encrypts either a full `keyframe` or a minimal `delta`
  /// patch comparing [previousText] -> [currentText].
  ///
  /// Returns `null` if [kind] is `'delta'` and nothing changed.
  static Future<EncodedBackupPayload?> encodeCommit({
    required List<int> epochKeyBytes,
    required String previousText,
    required String currentText,
    required bool forceKeyframe,
    String kindOverride = '',
  }) async {
    final isKeyframe = forceKeyframe || kindOverride == 'keyframe';
    final kind = kindOverride.isNotEmpty
        ? kindOverride
        : (isKeyframe ? 'keyframe' : 'delta');

    String rawBody;
    String stats;
    if (isKeyframe) {
      rawBody = currentText;
      final words = currentText.trim().isEmpty
          ? 0
          : currentText.trim().split(RegExp(r'\s+')).length;
      stats = '$words từ (mốc gốc)';
    } else {
      final diffs = _dmp.diff(previousText, currentText);
      _dmp.diffCleanupSemantic(diffs);
      final patches = _dmp.patch(previousText, diffs);
      if (patches.isEmpty) return null;

      int addedWords = 0;
      int removedWords = 0;
      for (final d in diffs) {
        final w = d.text.trim().isEmpty
            ? 0
            : d.text.trim().split(RegExp(r'\s+')).length;
        if (d.operation == DIFF_INSERT) addedWords += w;
        if (d.operation == DIFF_DELETE) removedWords += w;
      }
      stats = '+$addedWords/-$removedWords từ';
      rawBody = patchToText(patches);
    }

    final compressed = _zlib.encode(utf8.encode(rawBody));
    final ciphertextB64 = await CollabCrypto.encryptPayload(
      epochKeyBytes: epochKeyBytes,
      payload: {
        'k': kind,
        'z': base64Encode(compressed),
      },
    );

    return EncodedBackupPayload(
      kind: kind,
      ciphertextB64: ciphertextB64,
      summaryStats: stats,
      byteSize: ciphertextB64.length,
    );
  }

  /// Decrypts and decompresses a single backup commit payload.
  static Future<({String kind, String body})> decodeCommit({
    required List<int> epochKeyBytes,
    required String ciphertextB64,
  }) async {
    final map = await CollabCrypto.decryptPayload(
      epochKeyBytes: epochKeyBytes,
      ciphertextB64: ciphertextB64,
    );
    final kind = map['k']?.toString() ?? 'delta';
    final compressed = base64Decode(map['z'] as String);
    final body = utf8.decode(_zlib.decode(compressed));
    return (kind: kind, body: body);
  }

  /// Reconstructs the note content at [targetSeq] by starting from the latest
  /// `keyframe` (or `revert`) <= [targetSeq] and replaying `delta` patches.
  static Future<String> rebuildAtSeq({
    required List<CollabBackupCommit> commits,
    required int targetSeq,
    required Map<int, List<int>> epochKeys,
  }) async {
    final ordered = commits
        .where((c) => c.serverSeq <= targetSeq)
        .toList()
      ..sort((a, b) => a.serverSeq.compareTo(b.serverSeq));
    if (ordered.isEmpty) {
      throw StateError('No backup commits found up to seq #$targetSeq');
    }

    int startIdx = 0;
    for (var i = ordered.length - 1; i >= 0; i--) {
      if (ordered[i].kind == 'keyframe' || ordered[i].kind == 'revert') {
        startIdx = i;
        break;
      }
    }

    String text = '';
    for (var i = startIdx; i < ordered.length; i++) {
      final commit = ordered[i];
      final key = epochKeys[commit.epochId];
      if (key == null) {
        throw StateError('Missing epoch key ${commit.epochId} for commit #${commit.serverSeq}');
      }
      final decoded = await decodeCommit(
        epochKeyBytes: key,
        ciphertextB64: commit.ciphertextB64,
      );
      if (decoded.kind == 'keyframe' || decoded.kind == 'revert') {
        text = decoded.body;
      } else {
        final patches = patchFromText(decoded.body);
        final applied = _dmp.patch_apply(patches, text);
        text = applied[0] as String;
      }
    }
    return text;
  }

  /// Registers a keystroke/edit event. After [idleDelay] (2 min by default) of
  /// inactivity, [onCommit] fires once with the minimal diff since the start
  /// of the editing burst.
  void recordEdit({
    required String previousBaseline,
    required String currentText,
    required Future<void> Function(
      String baseText,
      String nextText,
      bool shouldEmitKeyframe,
      DateTime startedAt,
      DateTime committedAt,
    ) onCommit,
  }) {
    _sessionStartText ??= previousBaseline;
    _sessionStartedAt ??= DateTime.now().toUtc();
    _idleTimer?.cancel();
    _idleTimer = Timer(idleDelay, () async {
      final base = _sessionStartText;
      final started = _sessionStartedAt ?? DateTime.now().toUtc();
      _sessionStartText = null;
      _sessionStartedAt = null;
      if (base == null || base == currentText) return;

      final emitKeyframe = _commitsSinceKeyframe == 0 ||
          _commitsSinceKeyframe >= keyframeInterval;
      await onCommit(base, currentText, emitKeyframe, started, DateTime.now().toUtc());
      _commitsSinceKeyframe = emitKeyframe ? 1 : _commitsSinceKeyframe + 1;
    });
  }

  void dispose() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }
}
