import 'package:cryptography/cryptography.dart';
import 'package:flutter_quill/quill_delta.dart';
import 'package:note/models/collab_models.dart';
import 'package:note/services/collab_crypto.dart';
import 'package:note/services/collab_native_bridge.dart';

/// Client-side append-only collaboration sync engine MVP.
///
/// Guarantees:
/// 1. **Epoch Key Rotation & Stale-Epoch Quarantine**: Clients retain older
///    epoch keys to read historical data, while any mutation signed with an
///    older `epochId` whose `serverSeq` arrived after a newer epoch's
///    `publishedAtSeq` is automatically routed into Proposals/Quarantine
///    instead of modifying `main`.
/// 2. **Isolated Table Cell Mutations**: `tableCellDelta` mutations operate on
///    `(blockId, rowId, colId)` independently so concurrent edits to different
///    cells in the same table compose cleanly without colliding.
/// 3. **Poison-Pill Sync Cursor Protection**: Ed25519 proves authenticity, not
///    payload schema validity. Every mutation is decoded/applied inside a
///    `try-catch`; malformed packets are logged to [quarantine] and the
///    [lastAppliedSeq] cursor always advances.
/// 4. **Quill Delta Rebasing**: Stale `blockDelta` / `tableCellDelta` edits are
///    transformed with `Delta.transform` against intervening deltas to preserve
///    inline rich-text attributes (bold, italic, link).
/// 5. **In-Context Ghost Swap Preview**: [previewProposal] clones the target
///    block in memory and applies the proposal without mutating `main`.
class CollabSyncEngine {
  final String projectId;
  final String localUserId;
  final SimpleKeyPair? localExchangeKeyPair;

  /// Optional Go native crypto core bridge (`libinkveil_collab.so`).
  /// When provided, batch Ed25519 verification, XChaCha20-Poly1305 decryption,
  /// stale-epoch tagging, and HMAC presence slots are offloaded to Go, falling
  /// back to pure Dart automatically if a native call fails.
  final CollabNativeBridge? nativeBridge;

  /// Trusted Ed25519 public keys keyed by `userId`.
  final Map<String, String> memberPublicKeys;

  int lastAppliedSeq = 0;
  int currentEpochId;

  final Map<int, EpochRecord> epochs = {};
  final Map<String, CollabBlock> blocks = {};
  final Map<String, CollabProposal> proposals = {};
  final List<QuarantinedMutation> quarantine = [];
  final List<BlockEvent> events = [];

  CollabSyncEngine({
    required this.projectId,
    required this.localUserId,
    required EpochRecord initialEpoch,
    Map<String, String>? memberPublicKeys,
    this.localExchangeKeyPair,
    this.nativeBridge,
  })  : currentEpochId = initialEpoch.epochId,
        memberPublicKeys = Map<String, String>.from(memberPublicKeys ?? const {}) {
    epochs[initialEpoch.epochId] = initialEpoch;
  }

  bool get isUsingNativeCore => nativeBridge != null;

  EpochRecord get currentEpoch => epochs[currentEpochId]!;

  /// Computes an opaque HMAC-SHA256 presence slot token for [blockId] using
  /// the active epoch key, offloading to Go native core when available.
  String computePresenceSlot(String blockId) {
    final bridge = nativeBridge;
    if (bridge != null) {
      try {
        return bridge.computePresenceSlot(
          projectEpochKey: currentEpoch.keyBytes,
          blockId: blockId,
        );
      } catch (_) {
        // Fall back to pure Dart below.
      }
    }
    return CollabCrypto.computePresenceSlot(
      projectEpochKey: currentEpoch.keyBytes,
      blockId: blockId,
    );
  }

  /// Processes an unordered or ordered batch of encrypted [WireMutation]s.
  ///
  /// Strictly advances [lastAppliedSeq] for every packet above the cursor,
  /// even when signature verification, decryption, or Delta parsing fails.
  Future<void> applyOrderedMutations(List<WireMutation> incoming) async {
    final pending = incoming
        .where((m) => m.serverSeq > lastAppliedSeq)
        .toList()
      ..sort((a, b) => a.serverSeq.compareTo(b.serverSeq));
    if (pending.isEmpty) return;

    final bridge = nativeBridge;
    if (bridge != null) {
      final handled = await _applyBatchWithNativeBridge(bridge, pending);
      if (handled) return;
    }

    for (final mutation in pending) {
      if (mutation.serverSeq <= lastAppliedSeq) {
        continue;
      }

      try {
        await _processSingle(mutation);
      } catch (e) {
        // Poison-pill guard: never stall the sync cursor on a malformed packet.
        quarantine.add(
          QuarantinedMutation(
            serverSeq: mutation.serverSeq,
            mutationId: mutation.mutationId,
            authorId: mutation.authorId,
            reason: 'malformed_payload',
            errorDetail: e.toString(),
            recordedAt: DateTime.now().toUtc(),
          ),
        );
      } finally {
        lastAppliedSeq = mutation.serverSeq;
      }
    }
  }

  Future<bool> _applyBatchWithNativeBridge(
    CollabNativeBridge bridge,
    List<WireMutation> initialPending,
  ) async {
    var remaining = initialPending;
    while (remaining.isNotEmpty) {
      NativeBatchResult result;
      try {
        result = bridge.verifyAndDecryptBatch(
          projectId: projectId,
          lastAppliedSeq: lastAppliedSeq,
          currentEpochId: currentEpochId,
          currentEpochPublishedAtSeq: currentEpoch.publishedAtSeq,
          epochKeys: epochs.map((k, v) => MapEntry(k, v.keyBytes)),
          memberPublicKeys: memberPublicKeys,
          mutations: remaining,
        );
      } catch (_) {
        return false;
      }
      if (!result.ok) {
        return false;
      }

      final wireBySeq = <int, WireMutation>{
        for (final m in remaining) m.serverSeq: m,
      };
      final acceptedBySeq = <int, NativeDecryptedMutation>{
        for (final a in result.accepted) a.serverSeq: a,
      };
      final quarantinedBySeq = <int, QuarantinedMutation>{
        for (final q in result.quarantined) q.serverSeq: q,
      };

      var rotatedAtSeq = -1;
      for (final mutation in remaining) {
        if (mutation.serverSeq <= lastAppliedSeq) continue;

        final q = quarantinedBySeq[mutation.serverSeq];
        if (q != null) {
          quarantine.add(q);
          lastAppliedSeq = mutation.serverSeq;
          continue;
        }

        final decrypted = acceptedBySeq[mutation.serverSeq];
        if (decrypted == null) {
          lastAppliedSeq = mutation.serverSeq;
          continue;
        }

        final wire = wireBySeq[mutation.serverSeq]!;
        try {
          final type = _parseMutationType(decrypted.typeName);
          if (type == null) {
            _recordQuarantine(wire, 'unknown_mutation_type');
          } else if (type == CollabMutationType.epochRotate) {
            final signingEpoch = epochs[decrypted.epochId];
            if (signingEpoch == null) {
              _recordQuarantine(wire, 'unknown_epoch');
            } else {
              final prevEpoch = currentEpochId;
              await _handleEpochRotate(wire, signingEpoch, decrypted.payload);
              lastAppliedSeq = mutation.serverSeq;
              if (currentEpochId != prevEpoch) {
                rotatedAtSeq = mutation.serverSeq;
                break;
              }
            }
          } else {
            _routeDecryptedMutation(
              wire,
              type,
              decrypted.payload,
              isStaleEpoch: decrypted.isStaleEpoch,
            );
          }
        } catch (e) {
          quarantine.add(
            QuarantinedMutation(
              serverSeq: wire.serverSeq,
              mutationId: wire.mutationId,
              authorId: wire.authorId,
              reason: 'malformed_payload',
              errorDetail: e.toString(),
              recordedAt: DateTime.now().toUtc(),
            ),
          );
        } finally {
          lastAppliedSeq = mutation.serverSeq;
        }
      }

      if (rotatedAtSeq >= 0) {
        // Re-run remaining mutations with the newly installed epoch key so
        // post-rotation packets aren't misclassified as `unknown_epoch`.
        remaining = remaining.where((m) => m.serverSeq > rotatedAtSeq).toList();
      } else {
        if (result.nextSeq > lastAppliedSeq) {
          lastAppliedSeq = result.nextSeq;
        }
        break;
      }
    }
    return true;
  }

  Future<void> _processSingle(WireMutation mutation) async {
    if (mutation.projectId != projectId) {
      _recordQuarantine(mutation, 'wrong_project');
      return;
    }

    // 1. Verify Ed25519 signature against trusted member public key.
    final trustedPubKey = memberPublicKeys[mutation.authorId];
    final sigOk = await CollabCrypto.verifyEnvelope(
      mutation: mutation,
      expectedPublicKeyB64: trustedPubKey,
    );
    if (!sigOk) {
      _recordQuarantine(mutation, 'invalid_signature');
      return;
    }

    // 2. Parse mutation type.
    final type = _parseMutationType(mutation.typeName);
    if (type == null) {
      _recordQuarantine(mutation, 'unknown_mutation_type');
      return;
    }

    // 3. Look up epoch key (older epochs are kept locally for history reads).
    final epoch = epochs[mutation.epochId];
    if (epoch == null) {
      _recordQuarantine(mutation, 'unknown_epoch');
      return;
    }

    // 4. Decrypt payload using the mutation's epoch key.
    final payload = await CollabCrypto.decryptPayload(
      epochKeyBytes: epoch.keyBytes,
      ciphertextB64: mutation.ciphertextB64,
    );

    // 5. Handle epoch rotation (signed by current epoch owner).
    if (type == CollabMutationType.epochRotate) {
      await _handleEpochRotate(mutation, epoch, payload);
      return;
    }

    // 6. Stale-epoch guard: if the mutation uses an older epochId but its
    //    serverSeq arrived AFTER the current epoch was published, force it
    //    into Proposals/Quarantine instead of applying directly to `main`.
    final isStaleEpoch = mutation.epochId < currentEpochId &&
        mutation.serverSeq > currentEpoch.publishedAtSeq;

    // 7. Route by mutation type.
    _routeDecryptedMutation(mutation, type, payload, isStaleEpoch: isStaleEpoch);
  }

  void _routeDecryptedMutation(
    WireMutation mutation,
    CollabMutationType type,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    switch (type) {
      case CollabMutationType.blockCreate:
        _handleBlockCreate(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.blockDelta:
        _handleBlockDelta(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.tableCellDelta:
        _handleTableCellDelta(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.blockMove:
        _handleBlockMove(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.blockDelete:
        _handleBlockDelete(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.proposalAccept:
        _handleProposalAccept(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.proposalReject:
        _handleProposalReject(mutation, payload, isStaleEpoch: isStaleEpoch);
      case CollabMutationType.epochRotate:
        break;
    }
  }

  Future<void> _handleEpochRotate(
    WireMutation mutation,
    EpochRecord signingEpoch,
    Map<String, dynamic> payload,
  ) async {
    final role = signingEpoch.memberRoles[mutation.authorId];
    if (role != CollabRole.owner) {
      _recordQuarantine(mutation, 'unauthorized_epoch_rotate');
      return;
    }

    final newEpochId = _requireInt(payload, 'new_epoch_id');
    if (newEpochId <= currentEpochId) {
      _recordQuarantine(mutation, 'non_monotonic_epoch');
      return;
    }

    final wrappedKeysRaw = payload['wrapped_keys'];
    if (wrappedKeysRaw is! Map<String, dynamic>) {
      throw const FormatException('Missing wrapped_keys in epochRotate');
    }

    final myWrapped = wrappedKeysRaw[localUserId];
    final revokedRaw = (payload['revoked_user_ids'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toSet();

    // If this client is revoked (or excluded from wrapped_keys), we do not
    // install a new epoch key — keep older epochs only for reading history.
    if (myWrapped == null || revokedRaw.contains(localUserId)) {
      _recordQuarantine(mutation, 'local_user_revoked_from_new_epoch');
      return;
    }

    final keyPair = localExchangeKeyPair;
    if (keyPair == null) {
      throw StateError('localExchangeKeyPair is required to unwrap epoch key');
    }

    final unwrappedKey = await CollabCrypto.unwrapEpochKey(
      wrappedJson: myWrapped.toString(),
      recipientKeyPair: keyPair,
    );

    final rolesMap = <String, CollabRole>{};
    final rawRoles = payload['member_roles'] as Map<String, dynamic>? ?? const {};
    for (final entry in rawRoles.entries) {
      final parsed = _parseRole(entry.value.toString());
      if (parsed != null) rolesMap[entry.key] = parsed;
    }

    final sectionMap = <String, Set<String>>{};
    final rawSections =
        payload['section_assignments'] as Map<String, dynamic>? ?? const {};
    for (final entry in rawSections.entries) {
      if (entry.value is List) {
        sectionMap[entry.key] =
            (entry.value as List).map((e) => e.toString()).toSet();
      }
    }

    final newEpoch = EpochRecord(
      epochId: newEpochId,
      publishedAtSeq: mutation.serverSeq,
      keyBytes: unwrappedKey,
      revokedUserIds: revokedRaw,
      memberRoles: rolesMap.isEmpty ? signingEpoch.memberRoles : rolesMap,
      sectionAssignments:
          sectionMap.isEmpty ? signingEpoch.sectionAssignments : sectionMap,
    );

    epochs[newEpochId] = newEpoch;
    currentEpochId = newEpochId;

    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: '_project',
        authorId: mutation.authorId,
        action: 'epoch_rotate',
        epochId: newEpochId,
        summary: 'Rotated to epoch $newEpochId; revoked: ${revokedRaw.join(", ")}',
      ),
    );
  }

  void _handleBlockCreate(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final blockId = _requireString(payload, 'block_id');
    final sectionId = _requireString(payload, 'section_id');
    final orderKey = _requireString(payload, 'order_key');
    final delta = _parseDelta(payload['delta']);

    if (isStaleEpoch || !currentEpoch.canWriteDirectly(mutation.authorId, sectionId)) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: sectionId,
        type: CollabMutationType.blockCreate,
        baseVersion: 0,
        delta: delta,
        isStaleEpoch: isStaleEpoch,
      );
      return;
    }

    blocks[blockId] = CollabBlock(
      blockId: blockId,
      sectionId: sectionId,
      orderKey: orderKey,
      delta: delta,
      version: 1,
      lastAuthorId: mutation.authorId,
      lastAuthorSeq: mutation.serverSeq,
      appliedDeltas: [delta],
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: 'create',
        epochId: mutation.epochId,
      ),
    );
  }

  void _handleBlockDelta(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final blockId = _requireString(payload, 'block_id');
    final baseVersion = _requireInt(payload, 'base_version');
    final incomingDelta = _parseDelta(payload['delta']);
    final block = blocks[blockId];
    if (block == null) {
      _recordQuarantine(mutation, 'missing_target_block');
      return;
    }

    if (block.isDeleted) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: block.sectionId,
        type: CollabMutationType.blockDelta,
        baseVersion: baseVersion,
        delta: incomingDelta,
        isStaleEpoch: isStaleEpoch,
        overrideReason: 'edit_on_deleted_block',
      );
      return;
    }

    if (isStaleEpoch ||
        !currentEpoch.canWriteDirectly(mutation.authorId, block.sectionId)) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: block.sectionId,
        type: CollabMutationType.blockDelta,
        baseVersion: baseVersion,
        delta: incomingDelta,
        isStaleEpoch: isStaleEpoch,
        dependsOnProposalId: payload['depends_on_proposal_id']?.toString(),
      );
      return;
    }

    blocks[blockId] = _applyRebasedBlockDelta(
      block: block,
      incoming: incomingDelta,
      baseVersion: baseVersion,
      authorId: mutation.authorId,
      serverSeq: mutation.serverSeq,
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: 'edit_direct',
        epochId: mutation.epochId,
      ),
    );
  }

  void _handleTableCellDelta(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final blockId = _requireString(payload, 'block_id');
    final rowId = _requireString(payload, 'row_id');
    final colId = _requireString(payload, 'col_id');
    final baseVersion = _requireInt(payload, 'base_version');
    final incomingDelta = _parseDelta(payload['delta']);
    final block = blocks[blockId];
    if (block == null) {
      _recordQuarantine(mutation, 'missing_target_block');
      return;
    }

    final cellKey = CollabBlock.cellKey(rowId, colId);
    if (isStaleEpoch ||
        block.isDeleted ||
        !currentEpoch.canWriteDirectly(mutation.authorId, block.sectionId)) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: block.sectionId,
        type: CollabMutationType.tableCellDelta,
        baseVersion: baseVersion,
        delta: incomingDelta,
        rowId: rowId,
        colId: colId,
        isStaleEpoch: isStaleEpoch,
        overrideReason: block.isDeleted ? 'edit_on_deleted_block' : null,
      );
      return;
    }

    blocks[blockId] = _applyRebasedCellDelta(
      block: block,
      cellKey: cellKey,
      incoming: incomingDelta,
      baseVersion: baseVersion,
      authorId: mutation.authorId,
      serverSeq: mutation.serverSeq,
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: 'table_cell_edit',
        epochId: mutation.epochId,
        cellKey: cellKey,
      ),
    );
  }

  void _handleBlockMove(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final blockId = _requireString(payload, 'block_id');
    final orderKey = _requireString(payload, 'order_key');
    final block = blocks[blockId];
    if (block == null) {
      _recordQuarantine(mutation, 'missing_target_block');
      return;
    }
    if (isStaleEpoch ||
        !currentEpoch.canWriteDirectly(mutation.authorId, block.sectionId)) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: block.sectionId,
        type: CollabMutationType.blockMove,
        baseVersion: block.version,
        isStaleEpoch: isStaleEpoch,
      );
      return;
    }

    blocks[blockId] = block.copyWith(
      orderKey: orderKey,
      version: block.version + 1,
      lastAuthorId: mutation.authorId,
      lastAuthorSeq: mutation.serverSeq,
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: 'move',
        epochId: mutation.epochId,
        summary: 'Moved to $orderKey',
      ),
    );
  }

  void _handleBlockDelete(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final blockId = _requireString(payload, 'block_id');
    final block = blocks[blockId];
    if (block == null) {
      _recordQuarantine(mutation, 'missing_target_block');
      return;
    }
    if (isStaleEpoch ||
        !currentEpoch.canWriteDirectly(mutation.authorId, block.sectionId)) {
      _enqueueProposal(
        mutation: mutation,
        blockId: blockId,
        sectionId: block.sectionId,
        type: CollabMutationType.blockDelete,
        baseVersion: block.version,
        isStaleEpoch: isStaleEpoch,
      );
      return;
    }

    // Soft delete (tombstone) so concurrent edits are never silently lost.
    blocks[blockId] = block.copyWith(
      isDeleted: true,
      version: block.version + 1,
      lastAuthorId: mutation.authorId,
      lastAuthorSeq: mutation.serverSeq,
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: 'delete_tombstone',
        epochId: mutation.epochId,
      ),
    );
  }

  void _handleProposalAccept(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final proposalId = _requireString(payload, 'proposal_id');
    final proposal = proposals[proposalId];
    if (proposal == null) return;
    if (isStaleEpoch ||
        !currentEpoch.canReviewSection(mutation.authorId, proposal.sectionId)) {
      _recordQuarantine(mutation, 'unauthorized_review');
      return;
    }
    acceptProposal(proposalId, reviewerId: mutation.authorId, seq: mutation.serverSeq);
  }

  void _handleProposalReject(
    WireMutation mutation,
    Map<String, dynamic> payload, {
    required bool isStaleEpoch,
  }) {
    final proposalId = _requireString(payload, 'proposal_id');
    final proposal = proposals[proposalId];
    if (proposal == null) return;
    if (isStaleEpoch ||
        !currentEpoch.canReviewSection(mutation.authorId, proposal.sectionId)) {
      _recordQuarantine(mutation, 'unauthorized_review');
      return;
    }
    rejectProposal(proposalId, reviewerId: mutation.authorId, seq: mutation.serverSeq);
  }

  /// Non-destructive in-context Ghost Swap preview.
  ///
  /// Returns a cloned [CollabBlock] with [proposalId] applied on top of current
  /// `main` without mutating [blocks].
  CollabBlock previewProposal(String proposalId) {
    final proposal = proposals[proposalId];
    if (proposal == null) {
      throw StateError('Proposal not found: $proposalId');
    }
    final block = blocks[proposal.blockId];
    if (block == null) {
      throw StateError('Target block not found: ${proposal.blockId}');
    }
    switch (proposal.mutationType) {
      case CollabMutationType.blockDelta:
        return _applyRebasedBlockDelta(
          block: block,
          incoming: proposal.delta ?? Delta(),
          baseVersion: proposal.baseVersion,
          authorId: proposal.authorId,
          serverSeq: proposal.serverSeq,
        );
      case CollabMutationType.tableCellDelta:
        final key = CollabBlock.cellKey(proposal.rowId!, proposal.colId!);
        return _applyRebasedCellDelta(
          block: block,
          cellKey: key,
          incoming: proposal.delta ?? Delta(),
          baseVersion: proposal.baseVersion,
          authorId: proposal.authorId,
          serverSeq: proposal.serverSeq,
        );
      case CollabMutationType.blockDelete:
        return block.copyWith(isDeleted: true);
      default:
        return block;
    }
  }

  /// Accepts a pending/quarantined proposal into `main` and records attribution.
  bool acceptProposal(
    String proposalId, {
    required String reviewerId,
    int? seq,
  }) {
    final proposal = proposals[proposalId];
    if (proposal == null ||
        (proposal.status != ProposalStatus.pending &&
            proposal.status != ProposalStatus.quarantined)) {
      return false;
    }
    if (!currentEpoch.canReviewSection(reviewerId, proposal.sectionId)) {
      return false;
    }
    final block = blocks[proposal.blockId];
    if (block == null && proposal.mutationType != CollabMutationType.blockCreate) {
      return false;
    }

    final effectiveSeq = seq ?? lastAppliedSeq;
    if (proposal.mutationType == CollabMutationType.blockDelta && block != null) {
      blocks[block.blockId] = _applyRebasedBlockDelta(
        block: block,
        incoming: proposal.delta ?? Delta(),
        baseVersion: proposal.baseVersion,
        authorId: proposal.authorId,
        serverSeq: effectiveSeq,
        resurrectIfDeleted: true,
      );
    } else if (proposal.mutationType == CollabMutationType.tableCellDelta &&
        block != null) {
      final key = CollabBlock.cellKey(proposal.rowId!, proposal.colId!);
      blocks[block.blockId] = _applyRebasedCellDelta(
        block: block,
        cellKey: key,
        incoming: proposal.delta ?? Delta(),
        baseVersion: proposal.baseVersion,
        authorId: proposal.authorId,
        serverSeq: effectiveSeq,
      );
    } else if (proposal.mutationType == CollabMutationType.blockDelete &&
        block != null) {
      blocks[block.blockId] = block.copyWith(isDeleted: true, version: block.version + 1);
    }

    proposals[proposalId] = proposal.copyWith(
      status: ProposalStatus.accepted,
      reviewerId: reviewerId,
    );
    events.add(
      BlockEvent(
        serverSeq: effectiveSeq,
        blockId: proposal.blockId,
        authorId: proposal.authorId,
        reviewerId: reviewerId,
        action: 'accept_proposal',
        epochId: currentEpochId,
        cellKey: (proposal.rowId != null && proposal.colId != null)
            ? CollabBlock.cellKey(proposal.rowId!, proposal.colId!)
            : null,
      ),
    );
    return true;
  }

  /// Rejects a proposal and flags any child proposals that depended on it.
  bool rejectProposal(
    String proposalId, {
    required String reviewerId,
    int? seq,
  }) {
    final proposal = proposals[proposalId];
    if (proposal == null ||
        (proposal.status != ProposalStatus.pending &&
            proposal.status != ProposalStatus.quarantined)) {
      return false;
    }
    if (!currentEpoch.canReviewSection(reviewerId, proposal.sectionId)) {
      return false;
    }

    proposals[proposalId] = proposal.copyWith(
      status: ProposalStatus.rejected,
      reviewerId: reviewerId,
    );

    // Flag dependent child proposals so they never become silent orphans.
    for (final entry in proposals.entries.toList()) {
      if (entry.value.dependsOnProposalId == proposalId &&
          entry.value.status == ProposalStatus.pending) {
        proposals[entry.key] = entry.value.copyWith(
          status: ProposalStatus.quarantined,
          reason: 'parent_proposal_rejected',
        );
      }
    }

    events.add(
      BlockEvent(
        serverSeq: seq ?? lastAppliedSeq,
        blockId: proposal.blockId,
        authorId: proposal.authorId,
        reviewerId: reviewerId,
        action: 'reject_proposal',
        epochId: currentEpochId,
      ),
    );
    return true;
  }

  CollabBlock _applyRebasedBlockDelta({
    required CollabBlock block,
    required Delta incoming,
    required int baseVersion,
    required String authorId,
    required int serverSeq,
    bool resurrectIfDeleted = false,
  }) {
    var transformed = incoming;
    // Transform incoming Delta against every Delta applied since `baseVersion`.
    final safeBase = baseVersion.clamp(0, block.appliedDeltas.length);
    for (var i = safeBase; i < block.appliedDeltas.length; i++) {
      transformed = block.appliedDeltas[i].transform(transformed, true);
    }
    final nextDoc = block.delta.compose(transformed);
    return block.copyWith(
      delta: nextDoc,
      version: block.version + 1,
      isDeleted: resurrectIfDeleted ? false : block.isDeleted,
      lastAuthorId: authorId,
      lastAuthorSeq: serverSeq,
      appliedDeltas: [...block.appliedDeltas, transformed],
    );
  }

  CollabBlock _applyRebasedCellDelta({
    required CollabBlock block,
    required String cellKey,
    required Delta incoming,
    required int baseVersion,
    required String authorId,
    required int serverSeq,
  }) {
    final currentCell = block.tableCells[cellKey] ?? Delta();
    final cellHistory = block.appliedCellDeltas[cellKey] ?? const <Delta>[];
    var transformed = incoming;
    final safeBase = baseVersion.clamp(0, cellHistory.length);
    for (var i = safeBase; i < cellHistory.length; i++) {
      transformed = cellHistory[i].transform(transformed, true);
    }

    final nextCell = currentCell.compose(transformed);
    final nextCells = Map<String, Delta>.from(block.tableCells)..[cellKey] = nextCell;
    final nextVersions = Map<String, int>.from(block.tableCellVersions)
      ..[cellKey] = (block.tableCellVersions[cellKey] ?? 0) + 1;
    final nextAuthors = Map<String, String>.from(block.tableCellAuthors)
      ..[cellKey] = authorId;
    final nextHistory = Map<String, List<Delta>>.from(block.appliedCellDeltas)
      ..[cellKey] = [...cellHistory, transformed];

    return block.copyWith(
      version: block.version + 1,
      lastAuthorId: authorId,
      lastAuthorSeq: serverSeq,
      tableCells: nextCells,
      tableCellVersions: nextVersions,
      tableCellAuthors: nextAuthors,
      appliedCellDeltas: nextHistory,
    );
  }

  void _enqueueProposal({
    required WireMutation mutation,
    required String blockId,
    required String sectionId,
    required CollabMutationType type,
    required int baseVersion,
    Delta? delta,
    String? rowId,
    String? colId,
    required bool isStaleEpoch,
    String? dependsOnProposalId,
    String? overrideReason,
  }) {
    final isRevoked = currentEpoch.isRevoked(mutation.authorId);
    final reason = overrideReason ??
        (isStaleEpoch
            ? 'stale_epoch'
            : (isRevoked ? 'revoked_member' : 'insufficient_permission'));
    final status = (isStaleEpoch || isRevoked)
        ? ProposalStatus.quarantined
        : ProposalStatus.pending;

    proposals[mutation.mutationId] = CollabProposal(
      proposalId: mutation.mutationId,
      blockId: blockId,
      sectionId: sectionId,
      mutationType: type,
      baseVersion: baseVersion,
      authorId: mutation.authorId,
      epochId: mutation.epochId,
      serverSeq: mutation.serverSeq,
      delta: delta,
      rowId: rowId,
      colId: colId,
      status: status,
      reason: reason,
      dependsOnProposalId: dependsOnProposalId,
    );
    events.add(
      BlockEvent(
        serverSeq: mutation.serverSeq,
        blockId: blockId,
        authorId: mutation.authorId,
        action: status == ProposalStatus.quarantined ? 'quarantine_proposal' : 'propose',
        epochId: mutation.epochId,
        cellKey: (rowId != null && colId != null)
            ? CollabBlock.cellKey(rowId, colId)
            : null,
        summary: reason,
      ),
    );
  }

  void _recordQuarantine(WireMutation mutation, String reason) {
    quarantine.add(
      QuarantinedMutation(
        serverSeq: mutation.serverSeq,
        mutationId: mutation.mutationId,
        authorId: mutation.authorId,
        reason: reason,
        recordedAt: DateTime.now().toUtc(),
      ),
    );
  }

  CollabMutationType? _parseMutationType(String raw) {
    for (final v in CollabMutationType.values) {
      if (v.name == raw) return v;
    }
    return null;
  }

  CollabRole? _parseRole(String raw) {
    for (final v in CollabRole.values) {
      if (v.name == raw) return v;
    }
    return null;
  }

  String _requireString(Map<String, dynamic> map, String key) {
    final v = map[key];
    if (v is! String || v.isEmpty) {
      throw FormatException('Missing or invalid string field "$key"');
    }
    return v;
  }

  int _requireInt(Map<String, dynamic> map, String key) {
    final v = map[key];
    if (v is! int) {
      throw FormatException('Missing or invalid int field "$key"');
    }
    return v;
  }

  Delta _parseDelta(dynamic raw) {
    if (raw is! List) {
      throw const FormatException('Delta payload must be a JSON array');
    }
    return Delta.fromJson(raw);
  }
}
