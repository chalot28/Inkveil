import 'dart:convert';
import 'package:note/models/collab_models.dart';
import 'package:note/services/collab_backup_service.dart';
import 'package:note/services/worker_api_client.dart';

class CollabPullResult {
  final int nextSeq;
  final List<WireMutation> mutations;

  const CollabPullResult({
    required this.nextSeq,
    required this.mutations,
  });
}

class CollabPresenceSlot {
  final String presenceSlot;
  final String userId;
  final String displayName;
  final int expiresAt;

  const CollabPresenceSlot({
    required this.presenceSlot,
    required this.userId,
    required this.displayName,
    required this.expiresAt,
  });
}

class CollabShareInvite {
  final String projectId;
  final String shareNoteId; // Permanent 9-digit ID
  final String code; // Rotating 8-digit code (30m TTL)
  final String defaultRole; // 'viewer' | 'proposer' | 'contributor'
  final DateTime expiresAt;
  final String titleHint;

  const CollabShareInvite({
    required this.projectId,
    required this.shareNoteId,
    required this.code,
    this.defaultRole = 'contributor',
    required this.expiresAt,
    this.titleHint = '',
  });
}

class CollabMember {
  final String userId;
  final String displayName;
  final String role; // 'owner' | 'viewer' | 'proposer' | 'contributor'
  final int joinedAt;
  final int charsContributed;
  final int wordsContributed;
  final int lastSeenAt;
  final bool isOnline;

  const CollabMember({
    required this.userId,
    required this.displayName,
    required this.role,
    this.joinedAt = 0,
    this.charsContributed = 0,
    this.wordsContributed = 0,
    this.lastSeenAt = 0,
    this.isOnline = false,
  });

  CollabMember copyWith({
    String? role,
    int? charsContributed,
    int? wordsContributed,
    int? lastSeenAt,
    bool? isOnline,
  }) {
    return CollabMember(
      userId: userId,
      displayName: displayName,
      role: role ?? this.role,
      joinedAt: joinedAt,
      charsContributed: charsContributed ?? this.charsContributed,
      wordsContributed: wordsContributed ?? this.wordsContributed,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      isOnline: isOnline ?? this.isOnline,
    );
  }
}

class CollabMembersSnapshot {
  final int onlineCount;
  final int totalCount;
  final List<CollabMember> members;

  const CollabMembersSnapshot({
    required this.onlineCount,
    required this.totalCount,
    required this.members,
  });
}

class CollabBackupPushResult {
  final String commitId;
  final int serverSeq;
  final int byteSize;
  final bool duplicate;

  const CollabBackupPushResult({
    required this.commitId,
    required this.serverSeq,
    required this.byteSize,
    this.duplicate = false,
  });
}

class CollabBackupListResult {
  final String projectId;
  final String ownerId;
  final bool canRestore;
  final int nextSeq;
  final List<CollabBackupCommit> commits;

  const CollabBackupListResult({
    required this.projectId,
    required this.ownerId,
    required this.canRestore,
    required this.nextSeq,
    required this.commits,
  });
}

class CollabJoinResult {
  final String projectId;
  final String shareNoteId;
  final String ownerId;
  final String role;
  final String titleHint;
  final String snapshotPayload;
  final String wrappedKey;

  const CollabJoinResult({
    required this.projectId,
    required this.shareNoteId,
    required this.ownerId,
    this.role = 'contributor',
    required this.titleHint,
    required this.snapshotPayload,
    required this.wrappedKey,
  });
}

/// Authenticated HTTP client for the `server-go` append-only collab endpoints.
///
/// Reuses [WorkerApiClient.sendSignedRequest] so every request carries the
/// HMAC-SHA256 app signature, timestamp, single-use nonce, and JWT.
class CollabApiClient {
  final WorkerApiClient _api;

  CollabApiClient({WorkerApiClient? apiClient})
      : _api = apiClient ?? WorkerApiClient();

  bool get isConfigured => _api.isConfigured;

  /// Pushes an E2EE, Ed25519-signed mutation envelope and returns the
  /// monotonic `server_seq` assigned by `server-go`.
  Future<int> pushMutation(WireMutation mutation) async {
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/mutations',
      body: {
        'mutation_id': mutation.mutationId,
        'project_id': mutation.projectId,
        'epoch_id': mutation.epochId,
        'author_id': mutation.authorId,
        'author_public_key': mutation.authorPublicKeyB64,
        'type': mutation.typeName,
        'ciphertext': mutation.ciphertextB64,
        'signature': mutation.signatureB64,
        'created_at': mutation.createdAt.toUtc().toIso8601String(),
      },
    );

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Push collab mutation failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['server_seq'] as num?)?.toInt() ?? 0;
  }

  /// Pulls ordered encrypted mutations strictly newer than [afterSeq].
  Future<CollabPullResult> pullMutations({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'GET',
      path: '/api/collab/mutations',
      queryParameters: {
        'project_id': projectId,
        'after_seq': afterSeq.toString(),
        'limit': limit.toString(),
      },
    );

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Pull collab mutations failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final rawList = data['mutations'] as List<dynamic>? ?? const [];
    final mutations = rawList.map((item) {
      final m = item as Map<String, dynamic>;
      return WireMutation(
        mutationId: m['mutation_id']?.toString() ?? '',
        projectId: m['project_id']?.toString() ?? projectId,
        serverSeq: (m['server_seq'] as num?)?.toInt() ?? 0,
        epochId: (m['epoch_id'] as num?)?.toInt() ?? 0,
        authorId: m['author_id']?.toString() ?? '',
        authorPublicKeyB64: m['author_public_key']?.toString() ?? '',
        typeName: m['type']?.toString() ?? '',
        ciphertextB64: m['ciphertext']?.toString() ?? '',
        signatureB64: m['signature']?.toString() ?? '',
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '') ??
            DateTime.now().toUtc(),
      );
    }).toList();

    return CollabPullResult(
      nextSeq: (data['next_seq'] as num?)?.toInt() ?? afterSeq,
      mutations: mutations,
    );
  }

  /// Sends an opaque HMAC presence heartbeat for a block slot.
  Future<void> sendPresence({
    required String projectId,
    required String presenceSlot,
    String displayName = '',
    int ttlSeconds = 60,
    bool clear = false,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/presence',
      body: {
        'project_id': projectId,
        'presence_slot': presenceSlot,
        'display_name': displayName,
        'ttl_seconds': ttlSeconds,
        'clear': clear,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Presence heartbeat failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Lists active opaque presence slots for [projectId].
  Future<List<CollabPresenceSlot>> listPresence({
    required String projectId,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'GET',
      path: '/api/collab/presence',
      queryParameters: {'project_id': projectId},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('List presence failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final raw = data['slots'] as List<dynamic>? ?? const [];
    return raw.map((item) {
      final m = item as Map<String, dynamic>;
      return CollabPresenceSlot(
        presenceSlot: m['presence_slot']?.toString() ?? '',
        userId: m['user_id']?.toString() ?? '',
        displayName: m['display_name']?.toString() ?? '',
        expiresAt: (m['expires_at'] as num?)?.toInt() ?? 0,
      );
    }).toList();
  }

  /// Creates or rotates an 8-digit share code (30m TTL) for a note.
  /// The returned 9-digit [CollabShareInvite.shareNoteId] stays permanent.
  Future<CollabShareInvite> createShareInvite({
    required String projectId,
    String titleHint = '',
    String snapshotPayload = '',
    String wrappedKey = '',
    String defaultRole = 'contributor',
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/share',
      body: {
        'project_id': projectId,
        'title_hint': titleHint,
        'snapshot_payload': snapshotPayload,
        'wrapped_key': wrappedKey,
        'default_role': defaultRole,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Create share failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final expiresUnix = (data['expires_at'] as num?)?.toInt() ?? 0;
    return CollabShareInvite(
      projectId: data['project_id']?.toString() ?? projectId,
      shareNoteId: data['share_note_id']?.toString() ?? '',
      code: data['code']?.toString() ?? '',
      defaultRole: data['default_role']?.toString() ?? defaultRole,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        expiresUnix * 1000,
        isUtc: true,
      ),
      titleHint: data['title_hint']?.toString() ?? titleHint,
    );
  }

  /// Joins a shared note immediately using its permanent 9-digit ID + 8-digit code.
  Future<CollabJoinResult> joinShareInvite({
    required String shareNoteId,
    required String code,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/join',
      body: {
        'share_note_id': shareNoteId,
        'code': code,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Không thể tham gia (${res.statusCode})';
      try {
        final err = jsonDecode(res.body) as Map<String, dynamic>;
        if (err['error'] != null) msg = err['error'].toString();
      } catch (_) {}
      throw StateError(msg);
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return CollabJoinResult(
      projectId: data['project_id']?.toString() ?? '',
      shareNoteId: data['share_note_id']?.toString() ?? shareNoteId,
      ownerId: data['owner_id']?.toString() ?? '',
      role: data['role']?.toString() ?? 'contributor',
      titleHint: data['title_hint']?.toString() ?? '',
      snapshotPayload: data['snapshot_payload']?.toString() ?? '',
      wrappedKey: data['wrapped_key']?.toString() ?? '',
    );
  }

  /// Updates the active invite's default role without rotating the 8-digit code.
  Future<void> updateShareDefaultRole({
    required String projectId,
    required String defaultRole,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'PATCH',
      path: '/api/collab/share',
      body: {
        'project_id': projectId,
        'default_role': defaultRole,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Update share role failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Revokes the active 8-digit share code while keeping the 9-digit ID permanent.
  Future<void> revokeShareInvite({required String projectId}) async {
    final res = await _api.sendSignedRequest(
      method: 'DELETE',
      path: '/api/collab/share',
      queryParameters: {'project_id': projectId},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Revoke share failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Lists all members of a shared note with live online status and contributions.
  Future<CollabMembersSnapshot> listMembersSnapshot({
    required String projectId,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'GET',
      path: '/api/collab/members',
      queryParameters: {'project_id': projectId},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('List members failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final raw = data['members'] as List<dynamic>? ?? const [];
    final members = raw.map((item) {
      final m = item as Map<String, dynamic>;
      return CollabMember(
        userId: m['user_id']?.toString() ?? '',
        displayName: m['display_name']?.toString() ?? '',
        role: m['role']?.toString() ?? 'contributor',
        joinedAt: (m['joined_at'] as num?)?.toInt() ?? 0,
        charsContributed: (m['chars_contributed'] as num?)?.toInt() ?? 0,
        wordsContributed: (m['words_contributed'] as num?)?.toInt() ?? 0,
        lastSeenAt: (m['last_seen_at'] as num?)?.toInt() ?? 0,
        isOnline: m['is_online'] == true,
      );
    }).toList();
    return CollabMembersSnapshot(
      onlineCount: (data['online_count'] as num?)?.toInt() ??
          members.where((m) => m.isOnline).length,
      totalCount: (data['total_count'] as num?)?.toInt() ?? members.length,
      members: members,
    );
  }

  /// Convenience wrapper returning only the member list.
  Future<List<CollabMember>> listMembers({required String projectId}) async {
    final snap = await listMembersSnapshot(projectId: projectId);
    return snap.members;
  }

  /// Records exact chars/words contributed by the authenticated user.
  Future<void> reportContribution({
    required String projectId,
    required int charsAdded,
    required int wordsAdded,
  }) async {
    if (charsAdded <= 0 && wordsAdded <= 0) return;
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/contributions',
      body: {
        'project_id': projectId,
        'chars_added': charsAdded,
        'words_added': wordsAdded,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Report contribution failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Updates a member's permission role (`viewer` | `proposer` | `contributor`).
  Future<void> updateMemberRole({
    required String projectId,
    required String userId,
    required String role,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'PATCH',
      path: '/api/collab/members',
      body: {
        'project_id': projectId,
        'user_id': userId,
        'role': role,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Update role failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Removes a member from a shared note.
  Future<void> removeMember({
    required String projectId,
    required String userId,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'DELETE',
      path: '/api/collab/members',
      queryParameters: {
        'project_id': projectId,
        'user_id': userId,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Remove member failed (${res.statusCode}): ${res.body}');
    }
  }

  /// Appends an E2EE Git-style backup commit (`keyframe` | `delta` | `revert`)
  /// to `server-go` (`POST /api/collab/backups`).
  Future<CollabBackupPushResult> pushBackup({
    required String commitId,
    required String projectId,
    int parentSeq = 0,
    int baseSeq = 0,
    required String kind,
    int epochId = 1,
    required String ciphertext,
    String signature = '',
    String summaryStats = '',
    required DateTime startedAt,
    required DateTime committedAt,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'POST',
      path: '/api/collab/backups',
      body: {
        'commit_id': commitId,
        'project_id': projectId,
        'parent_seq': parentSeq,
        'base_seq': baseSeq,
        'kind': kind,
        'epoch_id': epochId,
        'ciphertext': ciphertext,
        'signature': signature,
        'summary_stats': summaryStats,
        'started_at': startedAt.toUtc().toIso8601String(),
        'committed_at': committedAt.toUtc().toIso8601String(),
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('Push backup failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return CollabBackupPushResult(
      commitId: data['commit_id']?.toString() ?? commitId,
      serverSeq: (data['server_seq'] as num?)?.toInt() ?? 0,
      byteSize: (data['byte_size'] as num?)?.toInt() ?? ciphertext.length,
      duplicate: data['duplicate'] == true,
    );
  }

  /// Lists ordered E2EE backup commits for [projectId] (`GET /api/collab/backups`).
  Future<CollabBackupListResult> listBackups({
    required String projectId,
    int afterSeq = 0,
    int limit = 100,
  }) async {
    final res = await _api.sendSignedRequest(
      method: 'GET',
      path: '/api/collab/backups',
      queryParameters: {
        'project_id': projectId,
        'after_seq': afterSeq.toString(),
        'limit': limit.toString(),
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError('List backups failed (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final raw = data['commits'] as List<dynamic>? ?? const [];
    final commits = raw.map((item) {
      final m = item as Map<String, dynamic>;
      return CollabBackupCommit(
        commitId: m['commit_id']?.toString() ?? '',
        projectId: m['project_id']?.toString() ?? projectId,
        serverSeq: (m['server_seq'] as num?)?.toInt() ?? 0,
        parentSeq: (m['parent_seq'] as num?)?.toInt() ?? 0,
        baseSeq: (m['base_seq'] as num?)?.toInt() ?? 0,
        kind: m['kind']?.toString() ?? 'delta',
        authorId: m['author_id']?.toString() ?? '',
        authorName: m['author_name']?.toString() ?? '',
        epochId: (m['epoch_id'] as num?)?.toInt() ?? 1,
        ciphertextB64: m['ciphertext']?.toString() ?? '',
        byteSize: (m['byte_size'] as num?)?.toInt() ?? 0,
        summaryStats: m['summary_stats']?.toString() ?? '',
        startedAt: DateTime.tryParse(m['started_at']?.toString() ?? '') ??
            DateTime.now().toUtc(),
        committedAt: DateTime.tryParse(m['committed_at']?.toString() ?? '') ??
            DateTime.now().toUtc(),
      );
    }).toList();

    return CollabBackupListResult(
      projectId: data['project_id']?.toString() ?? projectId,
      ownerId: data['owner_id']?.toString() ?? '',
      canRestore: data['can_restore'] == true,
      nextSeq: (data['next_seq'] as num?)?.toInt() ?? afterSeq,
      commits: commits,
    );
  }
}
