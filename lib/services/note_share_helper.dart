import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../models/collab_models.dart';
import '../models/note.dart';
import '../models/note_revision.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/collab_share_sheets.dart';
import 'collab_api_client.dart';
import 'collab_backup_service.dart';
import 'collab_crypto.dart';
import 'collab_native_bridge.dart';
import 'local_database_service.dart';

class _LocalInviteRecord {
  final String projectId;
  final String shareNoteId;
  String code;
  String defaultRole;
  DateTime expiresAt;
  String titleHint;
  String snapshotPayload;
  bool revoked;

  _LocalInviteRecord({
    required this.projectId,
    required this.shareNoteId,
    required this.code,
    required this.defaultRole,
    required this.expiresAt,
    required this.titleHint,
    required this.snapshotPayload,
    this.revoked = false,
  });
}

/// In-memory mirror of `server-go/internal/server/collab_share.go` so sharing,
/// joining, permission switching, and member management can be tested locally
/// without waiting for a remote server deploy.
class LocalTestShareStore {
  static final LocalTestShareStore instance = LocalTestShareStore._();
  LocalTestShareStore._();

  final Map<String, _LocalInviteRecord> _byProjectId = {};
  final Map<String, _LocalInviteRecord> _byShareNoteId = {};
  final Map<String, List<CollabMember>> _membersByProjectId = {};
  final Map<String, List<WireMutation>> _mutationsByProjectId = {};
  final Map<String, List<CollabBackupCommit>> _backupsByProjectId = {};
  int _nextSeq = 1;
  int _nextBackupSeq = 1;

  String _randomDigits(int count) {
    final rng = Random.secure();
    return List.generate(count, (_) => rng.nextInt(10).toString()).join();
  }

  void reset() {
    _byProjectId.clear();
    _byShareNoteId.clear();
    _membersByProjectId.clear();
    _mutationsByProjectId.clear();
    _backupsByProjectId.clear();
    _nextSeq = 1;
    _nextBackupSeq = 1;
  }

  CollabBackupPushResult pushBackup({
    required String commitId,
    required String projectId,
    int parentSeq = 0,
    int baseSeq = 0,
    required String kind,
    int epochId = 1,
    required String ciphertext,
    String summaryStats = '',
    required DateTime startedAt,
    required DateTime committedAt,
  }) {
    final list = _backupsByProjectId.putIfAbsent(projectId, () => []);
    for (final existing in list) {
      if (existing.commitId == commitId) {
        return CollabBackupPushResult(
          commitId: existing.commitId,
          serverSeq: existing.serverSeq,
          byteSize: existing.byteSize,
          duplicate: true,
        );
      }
    }
    final seq = _nextBackupSeq++;
    list.add(
      CollabBackupCommit(
        commitId: commitId,
        projectId: projectId,
        serverSeq: seq,
        parentSeq: parentSeq,
        baseSeq: baseSeq,
        kind: kind,
        authorId: 'local_owner',
        authorName: 'Bạn',
        epochId: epochId,
        ciphertextB64: ciphertext,
        byteSize: ciphertext.length,
        summaryStats: summaryStats,
        startedAt: startedAt,
        committedAt: committedAt,
      ),
    );
    return CollabBackupPushResult(
      commitId: commitId,
      serverSeq: seq,
      byteSize: ciphertext.length,
    );
  }

  CollabBackupListResult listBackups({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) {
    final list = _backupsByProjectId[projectId] ?? const <CollabBackupCommit>[];
    final filtered = list
        .where((c) => c.serverSeq > afterSeq)
        .take(limit)
        .toList(growable: false);
    final nextSeq = filtered.isEmpty ? afterSeq : filtered.last.serverSeq;
    return CollabBackupListResult(
      projectId: projectId,
      ownerId: 'local_owner',
      canRestore: true,
      nextSeq: nextSeq,
      commits: filtered,
    );
  }

  /// Appends an E2EE, Ed25519-signed mutation envelope to the in-memory log,
  /// assigning a monotonic `serverSeq` (idempotent on `mutationId`).
  int pushMutation(WireMutation mutation) {
    final list = _mutationsByProjectId.putIfAbsent(mutation.projectId, () => []);
    for (final existing in list) {
      if (existing.mutationId == mutation.mutationId) {
        return existing.serverSeq;
      }
    }
    final seq = _nextSeq++;
    list.add(
      WireMutation(
        mutationId: mutation.mutationId,
        projectId: mutation.projectId,
        serverSeq: seq,
        epochId: mutation.epochId,
        authorId: mutation.authorId,
        authorPublicKeyB64: mutation.authorPublicKeyB64,
        typeName: mutation.typeName,
        ciphertextB64: mutation.ciphertextB64,
        signatureB64: mutation.signatureB64,
        createdAt: mutation.createdAt,
      ),
    );
    return seq;
  }

  /// Pulls ordered encrypted mutations strictly newer than [afterSeq].
  CollabPullResult pullMutations({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) {
    final list = _mutationsByProjectId[projectId] ?? const <WireMutation>[];
    final filtered = list
        .where((m) => m.serverSeq > afterSeq)
        .take(limit)
        .toList(growable: false);
    final nextSeq = filtered.isEmpty ? afterSeq : filtered.last.serverSeq;
    return CollabPullResult(nextSeq: nextSeq, mutations: filtered);
  }

  CollabShareInvite createOrRotate({
    required String projectId,
    required String titleHint,
    required String snapshotPayload,
    required String defaultRole,
    String? preferredShareNoteId,
  }) {
    final existing = _byProjectId[projectId];
    final shareNoteId = existing?.shareNoteId ??
        (preferredShareNoteId != null && preferredShareNoteId.length == 9
            ? preferredShareNoteId
            : _randomDigits(9));
    final code = _randomDigits(8);
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 30));

    final rec = _LocalInviteRecord(
      projectId: projectId,
      shareNoteId: shareNoteId,
      code: code,
      defaultRole: defaultRole,
      expiresAt: expiresAt,
      titleHint: titleHint,
      snapshotPayload: snapshotPayload,
      revoked: false,
    );
    _byProjectId[projectId] = rec;
    _byShareNoteId[shareNoteId] = rec;

    // Seed owner + 2 sample members once so permissions UI can be tested right away.
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _membersByProjectId.putIfAbsent(
      projectId,
      () => [
        CollabMember(
          userId: 'local_owner',
          displayName: 'Bạn (Chủ ghi chú)',
          role: 'owner',
          joinedAt: nowSec - 3600,
          charsContributed: 142,
          wordsContributed: 31,
          lastSeenAt: nowSec,
          isOnline: true,
        ),
        CollabMember(
          userId: 'local_an',
          displayName: 'An (Test)',
          role: defaultRole,
          joinedAt: nowSec - 1800,
          charsContributed: 84,
          wordsContributed: 19,
          lastSeenAt: nowSec,
          isOnline: true,
        ),
        CollabMember(
          userId: 'local_binh',
          displayName: 'Bình (Test)',
          role: 'proposer',
          joinedAt: nowSec - 600,
          charsContributed: 32,
          wordsContributed: 7,
          lastSeenAt: nowSec - 600,
          isOnline: false,
        ),
      ],
    );

    return CollabShareInvite(
      projectId: projectId,
      shareNoteId: shareNoteId,
      code: code,
      defaultRole: defaultRole,
      expiresAt: expiresAt,
      titleHint: titleHint,
    );
  }

  void updateDefaultRole(String projectId, String defaultRole) {
    final rec = _byProjectId[projectId];
    if (rec != null) {
      rec.defaultRole = defaultRole;
    }
  }

  void revoke(String projectId) {
    final rec = _byProjectId[projectId];
    if (rec != null) {
      rec.revoked = true;
    }
  }

  CollabJoinResult join({
    required String shareNoteId,
    required String code,
  }) {
    final rec = _byShareNoteId[shareNoteId];
    if (rec == null) {
      throw StateError('Không tìm thấy ID ghi chú (local test).');
    }
    if (rec.revoked) {
      throw StateError('Mã chia sẻ đã bị hủy.');
    }
    if (rec.expiresAt.isBefore(DateTime.now().toUtc())) {
      throw StateError('Mã chia sẻ đã hết hạn (30 phút).');
    }
    if (rec.code != code) {
      throw StateError('Mã 8 số không đúng.');
    }

    return CollabJoinResult(
      projectId: rec.projectId,
      shareNoteId: rec.shareNoteId,
      ownerId: 'local_owner',
      role: rec.defaultRole,
      titleHint: rec.titleHint,
      snapshotPayload: rec.snapshotPayload,
      wrappedKey: '',
    );
  }

  List<CollabMember> listMembers(String projectId) {
    return List<CollabMember>.unmodifiable(
      _membersByProjectId[projectId] ?? const [],
    );
  }

  CollabMembersSnapshot listMembersSnapshot(String projectId) {
    final members = listMembers(projectId);
    final onlineCount = members.where((m) => m.isOnline).length;
    return CollabMembersSnapshot(
      onlineCount: onlineCount,
      totalCount: members.length,
      members: members,
    );
  }

  void setPresence({
    required String projectId,
    required String userId,
    required bool online,
  }) {
    final list = _membersByProjectId[projectId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.userId == userId);
    if (idx == -1) return;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    list[idx] = list[idx].copyWith(
      isOnline: online,
      lastSeenAt: online ? nowSec : 0,
    );
  }

  void recordContribution({
    required String projectId,
    required String userId,
    required int charsAdded,
    required int wordsAdded,
  }) {
    final list = _membersByProjectId[projectId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.userId == userId);
    if (idx == -1) return;
    if (list[idx].role == 'viewer') {
      throw StateError('Viewers cannot contribute edits');
    }
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    list[idx] = list[idx].copyWith(
      charsContributed: list[idx].charsContributed + (charsAdded > 0 ? charsAdded : 0),
      wordsContributed: list[idx].wordsContributed + (wordsAdded > 0 ? wordsAdded : 0),
      lastSeenAt: nowSec,
      isOnline: true,
    );
  }

  void updateMemberRole({
    required String projectId,
    required String userId,
    required String role,
  }) {
    final list = _membersByProjectId[projectId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.userId == userId);
    if (idx == -1 || list[idx].role == 'owner') return;
    list[idx] = list[idx].copyWith(role: role);
  }

  void removeMember({
    required String projectId,
    required String userId,
  }) {
    final list = _membersByProjectId[projectId];
    if (list == null) return;
    list.removeWhere((m) => m.userId == userId && m.role != 'owner');
  }
}

/// Shared helper that binds the 9-digit + 8-digit sharing & permission flow
/// directly to normal [Note] objects so both `QuillEditorScreen` and
/// `NoteListScreen` reuse the exact same logic.
///
/// Local test mode:
/// - Automatically active when `COLLAB_LOCAL_TEST=true` (`--dart-define=COLLAB_LOCAL_TEST=true`)
/// - Automatically active when running in debug/test without server secret configured
/// - Also points straight to a local `server-go` when you pass:
///   `--dart-define=SYNC_WORKER_URL=http://127.0.0.1:8080`
class NoteShareHelper {
  static final CollabApiClient _api = CollabApiClient();
  static final LocalDatabaseService _localDb = LocalDatabaseService();
  static final LocalTestShareStore _localStore = LocalTestShareStore.instance;

  static CollabNativeBridge? _nativeBridge;
  static bool _nativeBridgeAttempted = false;
  static final Map<String, List<int>> _sessionPresenceKeys = {};

  static CollabNativeBridge? get nativeBridge {
    if (!_nativeBridgeAttempted) {
      _nativeBridgeAttempted = true;
      _nativeBridge = CollabNativeBridge.tryOpen();
    }
    return _nativeBridge;
  }

  /// Returns the cached session key used to derive opaque HMAC presence slots
  /// when no explicit epoch key is supplied.
  static List<int> _presenceKeyForProject(String projectId) {
    return _sessionPresenceKeys.putIfAbsent(
      projectId,
      () => CollabCrypto.generateEpochKey(),
    );
  }

  /// Computes an opaque HMAC-SHA256 presence slot token so `server-go` never
  /// observes raw `blockId` strings (uses Go native core when available).
  static String computePresenceSlot({
    required String projectId,
    required String blockId,
    List<int>? epochKey,
  }) {
    final key = epochKey ?? _presenceKeyForProject(projectId);
    final bridge = nativeBridge;
    if (bridge != null) {
      try {
        return bridge.computePresenceSlot(
          projectEpochKey: key,
          blockId: blockId,
        );
      } catch (_) {
        // Fall back to pure Dart below.
      }
    }
    return CollabCrypto.computePresenceSlot(
      projectEpochKey: key,
      blockId: blockId,
    );
  }

  static Future<int> pushEncryptedMutation(WireMutation mutation) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      return _localStore.pushMutation(mutation);
    }
    return _api.pushMutation(mutation);
  }

  static Future<CollabPullResult> pullEncryptedMutations({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      return _localStore.pullMutations(
        projectId: projectId,
        afterSeq: afterSeq,
        limit: limit,
      );
    }
    return _api.pullMutations(
      projectId: projectId,
      afterSeq: afterSeq,
      limit: limit,
    );
  }

  static const bool _envLocalTest =
      bool.fromEnvironment('COLLAB_LOCAL_TEST', defaultValue: false);

  /// Override in unit tests or debug toggles if needed.
  static bool? forceLocalTest;

  static bool get useLocalTest {
    if (forceLocalTest != null) return forceLocalTest!;
    if (_envLocalTest) return true;
    return kDebugMode && !_api.isConfigured;
  }

  static String _randomDigits(int count) {
    final rng = Random.secure();
    return List.generate(count, (_) => rng.nextInt(10).toString()).join();
  }

  static String ensureProjectId(Note note) {
    if (note.collabProjectId != null && note.collabProjectId!.isNotEmpty) {
      return note.collabProjectId!;
    }
    return 'note_${note.id ?? DateTime.now().millisecondsSinceEpoch}_${_randomDigits(6)}';
  }

  /// Opens [ShareNoteSheet] directly for a normal [Note].
  /// Returns the updated [Note] if sharing metadata changed, or `null`.
  static Future<Note?> openShareSheetForNote(
    BuildContext context,
    Note note,
  ) async {
    if (note.isVault || note.isLocked) {
      AppSnackBar.info(
        context,
        'Hãy tắt Vault hoặc gỡ khóa ghi chú trước khi chia sẻ.',
      );
      return null;
    }

    final projectId = ensureProjectId(note);
    final baseTitle =
        note.title.trim().isEmpty ? 'Ghi chú chưa đặt tên' : note.title.trim();
    final isLocal = useLocalTest || !_api.isConfigured;
    final displayTitle = isLocal ? '$baseTitle (Local Test)' : baseTitle;
    String currentDefaultRole = note.shareDefaultRole;
    Note updatedNote = note;

    Future<CollabShareInvite> createOrRotate(String role) async {
      currentDefaultRole = role;
      if (!isLocal) {
        return _api.createShareInvite(
          projectId: projectId,
          titleHint: baseTitle,
          snapshotPayload: note.content,
          defaultRole: role,
        );
      }
      return _localStore.createOrRotate(
        projectId: projectId,
        titleHint: displayTitle,
        snapshotPayload: note.content,
        defaultRole: role,
        preferredShareNoteId: note.shareNoteId,
      );
    }

    try {
      final invite = await createOrRotate(currentDefaultRole);
      updatedNote = note.copyWith(
        collabProjectId: projectId,
        shareNoteId: invite.shareNoteId,
        shareDefaultRole: invite.defaultRole,
        myRole: note.myRole ?? 'owner',
        isShared: true,
      );
      await _persistNoteMeta(updatedNote);

      if (!context.mounted) return updatedNote;
      await ShareNoteSheet.show(
        context,
        titleHint: invite.titleHint,
        initialInvite: invite,
        onRotateCode: () => createOrRotate(currentDefaultRole),
        onRotateCodeWithRole: (role) async {
          final next = await createOrRotate(role);
          updatedNote = updatedNote.copyWith(
            shareNoteId: next.shareNoteId,
            shareDefaultRole: next.defaultRole,
            isShared: true,
          );
          await _persistNoteMeta(updatedNote);
          return next;
        },
        onChangeDefaultRole: (role) async {
          currentDefaultRole = role;
          if (!isLocal) {
            await _api.updateShareDefaultRole(
              projectId: projectId,
              defaultRole: role,
            );
          } else {
            _localStore.updateDefaultRole(projectId, role);
          }
          updatedNote = updatedNote.copyWith(shareDefaultRole: role);
          await _persistNoteMeta(updatedNote);
        },
        onRevoke: () async {
          if (!isLocal) {
            await _api.revokeShareInvite(projectId: projectId);
          } else {
            _localStore.revoke(projectId);
          }
          updatedNote = updatedNote.copyWith(isShared: false);
          await _persistNoteMeta(updatedNote);
          if (context.mounted) {
            AppSnackBar.success(
              context,
              'Đã hủy mã chia sẻ (ID 9 số vẫn được giữ).',
            );
          }
        },
        onLoadMembers: isLocal
            ? () async => _localStore.listMembers(projectId)
            : () => _api.listMembers(projectId: projectId),
        onChangeMemberRole: isLocal
            ? (userId, role) async => _localStore.updateMemberRole(
                  projectId: projectId,
                  userId: userId,
                  role: role,
                )
            : (userId, role) => _api.updateMemberRole(
                  projectId: projectId,
                  userId: userId,
                  role: role,
                ),
        onRemoveMember: isLocal
            ? (userId) async => _localStore.removeMember(
                  projectId: projectId,
                  userId: userId,
                )
            : (userId) => _api.removeMember(
                  projectId: projectId,
                  userId: userId,
                ),
      );
      return updatedNote;
    } catch (e) {
      if (context.mounted) {
        AppSnackBar.error(context, 'Không thể tạo mã chia sẻ: $e');
      }
      return null;
    }
  }

  /// Opens [JoinShareSheet] and saves the joined note into the user's normal
  /// local note list so it can be opened directly in `QuillEditorScreen`.
  static Future<Note?> openJoinSheetAndSaveNote(BuildContext context) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    final result = await JoinShareSheet.show(
      context,
      onJoin: (shareNoteId, code) async {
        if (isLocal) {
          return _localStore.join(shareNoteId: shareNoteId, code: code);
        }
        return _api.joinShareInvite(shareNoteId: shareNoteId, code: code);
      },
    );
    if (result == null) return null;

    // Check if this shared note already exists locally.
    final all = await _localDb.getAllNotes();
    for (final existing in all) {
      if (existing.collabProjectId == result.projectId ||
          existing.shareNoteId == result.shareNoteId) {
        final merged = existing.copyWith(
          isShared: true,
          myRole: result.role,
          title: result.titleHint.isNotEmpty ? result.titleHint : existing.title,
          content: result.snapshotPayload.isNotEmpty
              ? result.snapshotPayload
              : existing.content,
          updatedAt: DateTime.now(),
        );
        await _persistNoteMeta(merged);
        return merged;
      }
    }

    final now = DateTime.now();
    final newNote = Note(
      title: result.titleHint.isNotEmpty
          ? result.titleHint
          : 'Ghi chú chia sẻ ${formatNineDigitId(result.shareNoteId)}',
      content: result.snapshotPayload,
      createdAt: now,
      updatedAt: now,
      collabProjectId: result.projectId,
      shareNoteId: result.shareNoteId,
      myRole: result.role,
      isShared: true,
    );
    final insertedId = await _localDb.upsertNote(newNote, isSynced: false);
    return newNote.copyWith(id: insertedId);
  }

  static Future<CollabShareInvite> createOrRotateInvite({
    required Note note,
    String? defaultRole,
  }) async {
    final projectId = ensureProjectId(note);
    final baseTitle =
        note.title.trim().isEmpty ? 'Ghi chú chưa đặt tên' : note.title.trim();
    final isLocal = useLocalTest || !_api.isConfigured;
    final role = defaultRole ?? note.shareDefaultRole;
    if (!isLocal) {
      return _api.createShareInvite(
        projectId: projectId,
        titleHint: baseTitle,
        snapshotPayload: note.content,
        defaultRole: role,
      );
    }
    return _localStore.createOrRotate(
      projectId: projectId,
      titleHint: '$baseTitle (Local Test)',
      snapshotPayload: note.content,
      defaultRole: role,
      preferredShareNoteId: note.shareNoteId,
    );
  }

  static Future<void> updateDefaultRole({
    required String projectId,
    required String defaultRole,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.updateDefaultRole(projectId, defaultRole);
      return;
    }
    await _api.updateShareDefaultRole(
      projectId: projectId,
      defaultRole: defaultRole,
    );
  }

  static Future<void> revokeInvite(String projectId) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.revoke(projectId);
      return;
    }
    await _api.revokeShareInvite(projectId: projectId);
  }

  static Future<CollabMembersSnapshot> fetchMembersSnapshot(String projectId) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      return _localStore.listMembersSnapshot(projectId);
    }
    return _api.listMembersSnapshot(projectId: projectId);
  }

  static Future<void> updateMemberRole({
    required String projectId,
    required String userId,
    required String role,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.updateMemberRole(projectId: projectId, userId: userId, role: role);
      return;
    }
    await _api.updateMemberRole(projectId: projectId, userId: userId, role: role);
  }

  static Future<void> removeMember({
    required String projectId,
    required String userId,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.removeMember(projectId: projectId, userId: userId);
      return;
    }
    await _api.removeMember(projectId: projectId, userId: userId);
  }

  static Future<void> sendPresence({
    required String projectId,
    String blockId = 'note_view',
    List<int>? epochKey,
    String displayName = '',
    bool clear = false,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.setPresence(projectId: projectId, userId: 'local_owner', online: !clear);
      return;
    }
    final slot = computePresenceSlot(
      projectId: projectId,
      blockId: blockId,
      epochKey: epochKey,
    );
    await _api.sendPresence(
      projectId: projectId,
      presenceSlot: slot,
      displayName: displayName,
      ttlSeconds: 60,
      clear: clear,
    );
  }

  static Future<void> reportContribution({
    required String projectId,
    required int charsAdded,
    required int wordsAdded,
  }) async {
    if (charsAdded <= 0 && wordsAdded <= 0) return;
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      _localStore.recordContribution(
        projectId: projectId,
        userId: 'local_owner',
        charsAdded: charsAdded,
        wordsAdded: wordsAdded,
      );
      return;
    }
    await _api.reportContribution(
      projectId: projectId,
      charsAdded: charsAdded,
      wordsAdded: wordsAdded,
    );
  }

  static const Uuid _uuid = Uuid();
  static final Map<String, int> _lastBackupSeqByProject = {};
  static final Map<String, List<CollabBackupCommit>> _cachedCommitsByProject = {};
  static final Map<String, List<NoteRevision>> _cachedDecodedRevisionsByProject = {};

  /// Clears cached remote backup state (useful in tests or sign-out).
  static void clearBackupCache([String? projectId]) {
    if (projectId == null) {
      _lastBackupSeqByProject.clear();
      _cachedCommitsByProject.clear();
      _cachedDecodedRevisionsByProject.clear();
      return;
    }
    _lastBackupSeqByProject.remove(projectId);
    _cachedCommitsByProject.remove(projectId);
    _cachedDecodedRevisionsByProject.remove(projectId);
  }

  /// Derives a deterministic 256-bit backup key for [projectId] until full
  /// per-member X25519 epoch key distribution is attached to `QuillEditorScreen`.
  static List<int> backupEpochKeyForProject(String projectId) {
    final digest = crypto_hash.sha256.convert(
      utf8.encode('inkveil_collab_backup_v1:$projectId'),
    );
    return digest.bytes;
  }

  /// Encodes and pushes a Git-style E2EE delta/keyframe backup commit to
  /// `server-go` (`POST /api/collab/backups`) or the local test store.
  ///
  /// Returns `null` when [forceKeyframe] is false and nothing changed.
  static Future<CollabBackupPushResult?> pushBackupCommit({
    required String projectId,
    required String previousText,
    required String currentText,
    required bool forceKeyframe,
    int parentSeq = 0,
    int baseSeq = 0,
    int epochId = 1,
    List<int>? epochKey,
    DateTime? startedAt,
    DateTime? committedAt,
  }) async {
    final key = epochKey ?? backupEpochKeyForProject(projectId);
    final encoded = await CollabBackupService.encodeCommit(
      epochKeyBytes: key,
      previousText: previousText,
      currentText: currentText,
      forceKeyframe: forceKeyframe,
    );
    if (encoded == null) return null;

    final now = DateTime.now().toUtc();
    final commitId = _uuid.v4();
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      return _localStore.pushBackup(
        commitId: commitId,
        projectId: projectId,
        parentSeq: parentSeq,
        baseSeq: baseSeq,
        kind: encoded.kind,
        epochId: epochId,
        ciphertext: encoded.ciphertextB64,
        summaryStats: encoded.summaryStats,
        startedAt: startedAt ?? now,
        committedAt: committedAt ?? now,
      );
    }
    return _api.pushBackup(
      commitId: commitId,
      projectId: projectId,
      parentSeq: parentSeq,
      baseSeq: baseSeq,
      kind: encoded.kind,
      epochId: epochId,
      ciphertext: encoded.ciphertextB64,
      summaryStats: encoded.summaryStats,
      startedAt: startedAt ?? now,
      committedAt: committedAt ?? now,
    );
  }

  /// Lists ordered E2EE backup commits for [projectId].
  static Future<CollabBackupListResult> listBackupCommits({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) async {
    final isLocal = useLocalTest || !_api.isConfigured;
    if (isLocal) {
      return _localStore.listBackups(
        projectId: projectId,
        afterSeq: afterSeq,
        limit: limit,
      );
    }
    return _api.listBackups(
      projectId: projectId,
      afterSeq: afterSeq,
      limit: limit,
    );
  }

  /// Incrementally fetches ONLY new remote backup commits strictly newer than
  /// the locally cached `server_seq` (`?after_seq=<lastSeq>`).
  ///
  /// - If the server has **no new commits**, returns the cached decoded
  ///   revisions immediately without re-decrypting or replaying history.
  /// - If the server has **new commits**, appends them and decodes/replays
  ///   **only the newly arrived commits**.
  static Future<({List<NoteRevision> revisions, int nextSeq})>
      fetchDecodedBackupRevisions({
    required int noteId,
    required String projectId,
    List<int>? epochKey,
    int limit = 100,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      clearBackupCache(projectId);
    }

    final lastSeq = _lastBackupSeqByProject[projectId] ?? 0;
    final res = await listBackupCommits(
      projectId: projectId,
      afterSeq: lastSeq,
      limit: limit,
    );

    final cachedCommits = _cachedCommitsByProject.putIfAbsent(
      projectId,
      () => <CollabBackupCommit>[],
    );
    final cachedRevisions = _cachedDecodedRevisionsByProject.putIfAbsent(
      projectId,
      () => <NoteRevision>[],
    );

    // Nothing new on the server -> reuse cached decoded history directly.
    if (res.commits.isEmpty) {
      return (
        revisions: List<NoteRevision>.unmodifiable(cachedRevisions),
        nextSeq: res.nextSeq > lastSeq ? res.nextSeq : lastSeq,
      );
    }

    // Append only unseen commits (defensive dedup by serverSeq).
    final seenSeqs = cachedCommits.map((c) => c.serverSeq).toSet();
    final newlyAdded = <CollabBackupCommit>[];
    for (final c in res.commits) {
      if (seenSeqs.add(c.serverSeq)) {
        cachedCommits.add(c);
        newlyAdded.add(c);
      }
    }

    final key = epochKey ?? backupEpochKeyForProject(projectId);
    final epochKeys = <int, List<int>>{};
    for (final c in cachedCommits) {
      epochKeys.putIfAbsent(c.epochId, () => key);
    }

    for (final c in newlyAdded) {
      try {
        final rebuilt = await CollabBackupService.rebuildAtSeq(
          commits: cachedCommits,
          targetSeq: c.serverSeq,
          epochKeys: epochKeys,
        );
        final kindLabel = switch (c.kind) {
          'keyframe' => 'Mốc gốc',
          'revert' => 'Khôi phục',
          _ => 'Chỉnh sửa',
        };
        final author = c.authorName.trim().isNotEmpty
            ? c.authorName.trim()
            : c.authorId;
        cachedRevisions.add(
          NoteRevision(
            noteId: noteId,
            title: '',
            content: rebuilt,
            label: '$kindLabel · $author',
            savedAt: c.committedAt.toLocal(),
          ),
        );
      } catch (_) {
        // Skip commits encrypted with an unavailable/mismatched key or legacy payload.
      }
    }

    cachedRevisions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    final updatedSeq = res.nextSeq > lastSeq ? res.nextSeq : lastSeq;
    _lastBackupSeqByProject[projectId] = updatedSeq;

    return (
      revisions: List<NoteRevision>.unmodifiable(cachedRevisions),
      nextSeq: updatedSeq,
    );
  }

  static Future<void> _persistNoteMeta(Note note) async {
    if (note.id == null) return;
    await _localDb.upsertNote(note, isSynced: false);
  }
}
