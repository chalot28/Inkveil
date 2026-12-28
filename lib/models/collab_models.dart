import 'package:flutter_quill/quill_delta.dart';

/// Permission roles within a collaborative project/note.
enum CollabRole {
  owner,
  sectionLead,
  contributor,
  proposer,
  revoked,
}

/// Supported mutation types in the append-only encrypted log.
///
/// Notice `tableCellDelta` is intentionally separated from `blockDelta` because
/// `flutter_quill`'s `Delta.transform()` treats custom embeds (like
/// `TableBlockEmbed`) as length-1 characters. Isolating edits by
/// `(blockId, rowId, colId)` allows two users to edit different cells in the
/// same table with zero conflict.
enum CollabMutationType {
  blockCreate,
  blockDelta,
  tableCellDelta,
  blockMove,
  blockDelete,
  proposalAccept,
  proposalReject,
  epochRotate,
}

enum ProposalStatus {
  pending,
  accepted,
  rejected,
  quarantined,
}

/// Encrypted envelope delivered by the append-only sync server (`server-go`).
///
/// The server assigns a monotonic [serverSeq] and routes presence slots without
/// reading [ciphertextB64]. Clients verify [signatureB64] (Ed25519) before
/// decrypting or applying any mutation.
class WireMutation {
  final String mutationId;
  final String projectId;
  final int serverSeq;
  final int epochId;
  final String authorId;
  final String authorPublicKeyB64;
  final String typeName;
  final String ciphertextB64;
  final String signatureB64;
  final DateTime createdAt;

  const WireMutation({
    required this.mutationId,
    required this.projectId,
    required this.serverSeq,
    required this.epochId,
    required this.authorId,
    required this.authorPublicKeyB64,
    required this.typeName,
    required this.ciphertextB64,
    required this.signatureB64,
    required this.createdAt,
  });

  /// Canonical string covered by the Ed25519 signature.
  ///
  /// Includes server-independent immutable fields so the server can assign
  /// [serverSeq] after the client signs the envelope.
  String canonicalSigningMessage() => [
        mutationId,
        projectId,
        epochId.toString(),
        authorId,
        typeName,
        ciphertextB64,
        createdAt.toUtc().toIso8601String(),
      ].join('|');

  Map<String, dynamic> toJson() => {
        'mutation_id': mutationId,
        'project_id': projectId,
        'server_seq': serverSeq,
        'epoch_id': epochId,
        'author_id': authorId,
        'author_public_key': authorPublicKeyB64,
        'type': typeName,
        'ciphertext': ciphertextB64,
        'signature': signatureB64,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// Locally held key and permission metadata for a single epoch.
///
/// Clients keep older epochs in memory/storage to decrypt historical mutations,
/// while refusing direct writes from older epochs whose [serverSeq] arrived
/// after a newer epoch's [publishedAtSeq].
class EpochRecord {
  final int epochId;
  final int publishedAtSeq;
  final List<int> keyBytes;
  final Set<String> revokedUserIds;
  final Map<String, CollabRole> memberRoles;
  final Map<String, Set<String>> sectionAssignments;

  EpochRecord({
    required this.epochId,
    required this.publishedAtSeq,
    required List<int> keyBytes,
    Set<String>? revokedUserIds,
    Map<String, CollabRole>? memberRoles,
    Map<String, Set<String>>? sectionAssignments,
  })  : keyBytes = List<int>.unmodifiable(keyBytes),
        revokedUserIds = Set<String>.unmodifiable(revokedUserIds ?? const {}),
        memberRoles = Map<String, CollabRole>.unmodifiable(memberRoles ?? const {}),
        sectionAssignments = Map<String, Set<String>>.unmodifiable(
          (sectionAssignments ?? const {}).map(
            (k, v) => MapEntry(k, Set<String>.unmodifiable(v)),
          ),
        );

  bool isRevoked(String userId) =>
      revokedUserIds.contains(userId) || memberRoles[userId] == CollabRole.revoked;

  bool canWriteDirectly(String userId, String sectionId) {
    if (isRevoked(userId)) return false;
    final role = memberRoles[userId];
    if (role == CollabRole.owner) return true;
    final assignedSections = sectionAssignments[userId] ?? const {};
    if (role == CollabRole.sectionLead && assignedSections.contains(sectionId)) {
      return true;
    }
    if (role == CollabRole.contributor && assignedSections.contains(sectionId)) {
      return true;
    }
    return false;
  }

  bool canReviewSection(String userId, String sectionId) {
    if (isRevoked(userId)) return false;
    final role = memberRoles[userId];
    if (role == CollabRole.owner) return true;
    final assignedSections = sectionAssignments[userId] ?? const {};
    return role == CollabRole.sectionLead && assignedSections.contains(sectionId);
  }
}

/// Collaborative block inside a project/note.
class CollabBlock {
  final String blockId;
  final String sectionId;
  final String orderKey;
  final Delta delta;
  final int version;
  final bool isDeleted;
  final String lastAuthorId;
  final int lastAuthorSeq;

  /// Per-cell rich text deltas keyed by `cellKey(rowId, colId)`.
  final Map<String, Delta> tableCells;
  final Map<String, int> tableCellVersions;
  final Map<String, String> tableCellAuthors;

  /// History of applied Deltas by version index (for `Delta.transform` rebasing).
  final List<Delta> appliedDeltas;
  final Map<String, List<Delta>> appliedCellDeltas;

  const CollabBlock({
    required this.blockId,
    required this.sectionId,
    required this.orderKey,
    required this.delta,
    required this.version,
    this.isDeleted = false,
    required this.lastAuthorId,
    required this.lastAuthorSeq,
    this.tableCells = const {},
    this.tableCellVersions = const {},
    this.tableCellAuthors = const {},
    this.appliedDeltas = const [],
    this.appliedCellDeltas = const {},
  });

  static String cellKey(String rowId, String colId) => '$rowId:$colId';

  CollabBlock copyWith({
    String? sectionId,
    String? orderKey,
    Delta? delta,
    int? version,
    bool? isDeleted,
    String? lastAuthorId,
    int? lastAuthorSeq,
    Map<String, Delta>? tableCells,
    Map<String, int>? tableCellVersions,
    Map<String, String>? tableCellAuthors,
    List<Delta>? appliedDeltas,
    Map<String, List<Delta>>? appliedCellDeltas,
  }) {
    return CollabBlock(
      blockId: blockId,
      sectionId: sectionId ?? this.sectionId,
      orderKey: orderKey ?? this.orderKey,
      delta: delta ?? this.delta,
      version: version ?? this.version,
      isDeleted: isDeleted ?? this.isDeleted,
      lastAuthorId: lastAuthorId ?? this.lastAuthorId,
      lastAuthorSeq: lastAuthorSeq ?? this.lastAuthorSeq,
      tableCells: tableCells ?? this.tableCells,
      tableCellVersions: tableCellVersions ?? this.tableCellVersions,
      tableCellAuthors: tableCellAuthors ?? this.tableCellAuthors,
      appliedDeltas: appliedDeltas ?? this.appliedDeltas,
      appliedCellDeltas: appliedCellDeltas ?? this.appliedCellDeltas,
    );
  }
}

/// Inline pending edit or quarantined edit waiting for review.
class CollabProposal {
  final String proposalId;
  final String blockId;
  final String sectionId;
  final CollabMutationType mutationType;
  final int baseVersion;
  final String authorId;
  final int epochId;
  final int serverSeq;
  final Delta? delta;
  final String? rowId;
  final String? colId;
  final ProposalStatus status;
  final String? reason;
  final String? dependsOnProposalId;
  final String? reviewerId;

  const CollabProposal({
    required this.proposalId,
    required this.blockId,
    required this.sectionId,
    required this.mutationType,
    required this.baseVersion,
    required this.authorId,
    required this.epochId,
    required this.serverSeq,
    this.delta,
    this.rowId,
    this.colId,
    required this.status,
    this.reason,
    this.dependsOnProposalId,
    this.reviewerId,
  });

  CollabProposal copyWith({
    ProposalStatus? status,
    String? reason,
    String? reviewerId,
  }) {
    return CollabProposal(
      proposalId: proposalId,
      blockId: blockId,
      sectionId: sectionId,
      mutationType: mutationType,
      baseVersion: baseVersion,
      authorId: authorId,
      epochId: epochId,
      serverSeq: serverSeq,
      delta: delta,
      rowId: rowId,
      colId: colId,
      status: status ?? this.status,
      reason: reason ?? this.reason,
      dependsOnProposalId: dependsOnProposalId,
      reviewerId: reviewerId ?? this.reviewerId,
    );
  }
}

/// Record of a skipped/quarantined poison-pill or unauthorized mutation.
///
/// The sync cursor always advances past quarantined entries so a single
/// malformed packet cannot stall the other 29 clients.
class QuarantinedMutation {
  final int serverSeq;
  final String mutationId;
  final String authorId;
  final String reason;
  final String? errorDetail;
  final DateTime recordedAt;

  const QuarantinedMutation({
    required this.serverSeq,
    required this.mutationId,
    required this.authorId,
    required this.reason,
    this.errorDetail,
    required this.recordedAt,
  });
}

/// Per-block / per-cell attribution event (blame history).
class BlockEvent {
  final int serverSeq;
  final String blockId;
  final String authorId;
  final String? reviewerId;
  final String action;
  final int epochId;
  final String? cellKey;
  final String? summary;

  const BlockEvent({
    required this.serverSeq,
    required this.blockId,
    required this.authorId,
    this.reviewerId,
    required this.action,
    required this.epochId,
    this.cellKey,
    this.summary,
  });
}
