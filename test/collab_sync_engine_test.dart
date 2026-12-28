import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/collab_models.dart';
import 'package:note/services/collab_crypto.dart';
import 'package:note/services/collab_sync_engine.dart';

String _deltaText(Delta delta) {
  final buf = StringBuffer();
  for (final op in delta.toList()) {
    if (op.isInsert && op.data is String) {
      buf.write(op.data as String);
    }
  }
  return buf.toString();
}

Future<WireMutation> _makeSignedMutation({
  required String mutationId,
  required String projectId,
  required int serverSeq,
  required int epochId,
  required List<int> epochKey,
  required String authorId,
  required SimpleKeyPair signingKey,
  required CollabMutationType type,
  required Map<String, dynamic> payload,
}) async {
  final ct = await CollabCrypto.encryptPayload(
    epochKeyBytes: epochKey,
    payload: payload,
  );
  final pubB64 = await CollabCrypto.exportPublicKeyB64(signingKey);
  final unsigned = WireMutation(
    mutationId: mutationId,
    projectId: projectId,
    serverSeq: serverSeq,
    epochId: epochId,
    authorId: authorId,
    authorPublicKeyB64: pubB64,
    typeName: type.name,
    ciphertextB64: ct,
    signatureB64: '',
    createdAt: DateTime.utc(2026, 12, 28, 12, 0, serverSeq),
  );
  return CollabCrypto.signEnvelope(unsigned: unsigned, signingKeyPair: signingKey);
}

void main() {
  const projectId = 'proj_inkveil_team_30';

  late SimpleKeyPair ownerSign;
  late SimpleKeyPair memberASign;
  late SimpleKeyPair memberBSign;
  late SimpleKeyPair ownerEx;
  late SimpleKeyPair memberAEx;
  late SimpleKeyPair memberBEx;
  late Map<String, String> pubKeys;
  late List<int> epoch3Key;
  late EpochRecord epoch3;

  setUp(() async {
    ownerSign = await CollabCrypto.generateSigningKeyPair();
    memberASign = await CollabCrypto.generateSigningKeyPair();
    memberBSign = await CollabCrypto.generateSigningKeyPair();

    ownerEx = await CollabCrypto.generateExchangeKeyPair();
    memberAEx = await CollabCrypto.generateExchangeKeyPair();
    memberBEx = await CollabCrypto.generateExchangeKeyPair();

    pubKeys = {
      'owner': await CollabCrypto.exportPublicKeyB64(ownerSign),
      'userA': await CollabCrypto.exportPublicKeyB64(memberASign),
      'userB': await CollabCrypto.exportPublicKeyB64(memberBSign),
    };

    epoch3Key = CollabCrypto.generateEpochKey();
    epoch3 = EpochRecord(
      epochId: 3,
      publishedAtSeq: 1,
      keyBytes: epoch3Key,
      memberRoles: const {
        'owner': CollabRole.owner,
        'userA': CollabRole.contributor,
        'userB': CollabRole.contributor,
      },
      sectionAssignments: const {
        'userA': {'sec_1'},
        'userB': {'sec_1'},
      },
    );
  });

  test('Epoch rotation keeps old key for history and quarantines stale-epoch writes after seq', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'userA',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
      localExchangeKeyPair: memberAEx,
    );

    final engineB = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'userB',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
      localExchangeKeyPair: memberBEx,
    );

    // Seq 2: create block under epoch 3
    final mCreate = await _makeSignedMutation(
      mutationId: 'm_create',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b1',
        'section_id': 'sec_1',
        'order_key': 'a',
        'delta': (Delta()..insert('Doanh thu 10 tỷ\n')).toJson(),
      },
    );

    // Seq 3: owner rotates to epoch 4 and revokes userB
    final epoch4Key = CollabCrypto.generateEpochKey();
    final wrappedForOwner = await CollabCrypto.wrapEpochKey(
      epochKeyBytes: epoch4Key,
      recipientPublicKey: await ownerEx.extractPublicKey(),
    );
    final wrappedForA = await CollabCrypto.wrapEpochKey(
      epochKeyBytes: epoch4Key,
      recipientPublicKey: await memberAEx.extractPublicKey(),
    );

    final mRotate = await _makeSignedMutation(
      mutationId: 'm_rot_4',
      projectId: projectId,
      serverSeq: 3,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.epochRotate,
      payload: {
        'new_epoch_id': 4,
        'revoked_user_ids': ['userB'],
        'wrapped_keys': {
          'owner': wrappedForOwner,
          'userA': wrappedForA,
        },
        'member_roles': {
          'owner': 'owner',
          'userA': 'contributor',
          'userB': 'revoked',
        },
        'section_assignments': {
          'userA': ['sec_1'],
        },
      },
    );

    // Seq 4: revoked userB tries to sneak in a direct edit signed under epoch 3
    final mStaleFromB = await _makeSignedMutation(
      mutationId: 'm_stale_b',
      projectId: projectId,
      serverSeq: 4,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userB',
      signingKey: memberBSign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b1',
        'base_version': 1,
        'delta': (Delta()
              ..retain(15)
              ..insert(' (B sửa lách quyền)'))
            .toJson(),
      },
    );

    await engine.applyOrderedMutations([mCreate, mRotate, mStaleFromB]);
    await engineB.applyOrderedMutations([mCreate, mRotate]);

    // Active client A moved to epoch 4 while keeping epoch 3 key for history
    expect(engine.currentEpochId, 4);
    expect(engine.epochs.containsKey(3), isTrue);
    expect(engine.epochs.containsKey(4), isTrue);

    // Revoked client B did NOT receive epoch 4 key
    expect(engineB.currentEpochId, 3);
    expect(engineB.epochs.containsKey(4), isFalse);

    // B's stale-epoch mutation did NOT modify `main`!
    expect(_deltaText(engine.blocks['b1']!.delta), 'Doanh thu 10 tỷ\n');
    expect(engine.proposals['m_stale_b']?.status, ProposalStatus.quarantined);
    expect(engine.proposals['m_stale_b']?.reason, 'stale_epoch');
    expect(engine.lastAppliedSeq, 4);
  });

  test('TABLE_CELL_DELTA isolates concurrent edits to different cells in the same table', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'owner',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
    );

    final mCreateTable = await _makeSignedMutation(
      mutationId: 'm_tbl',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'tbl_1',
        'section_id': 'sec_1',
        'order_key': 'b',
        'delta': (Delta()..insert('[table]\n')).toJson(),
      },
    );

    // Both A and B start from base_version = 0 on DIFFERENT cells
    final mCellA = await _makeSignedMutation(
      mutationId: 'm_cell_a',
      projectId: projectId,
      serverSeq: 3,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userA',
      signingKey: memberASign,
      type: CollabMutationType.tableCellDelta,
      payload: {
        'block_id': 'tbl_1',
        'row_id': 'r1',
        'col_id': 'c1',
        'base_version': 0,
        'delta': (Delta()..insert('100 triệu')).toJson(),
      },
    );

    final mCellB = await _makeSignedMutation(
      mutationId: 'm_cell_b',
      projectId: projectId,
      serverSeq: 4,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userB',
      signingKey: memberBSign,
      type: CollabMutationType.tableCellDelta,
      payload: {
        'block_id': 'tbl_1',
        'row_id': 'r1',
        'col_id': 'c2',
        'base_version': 0,
        'delta': (Delta()..insert('Hoàn thành')).toJson(),
      },
    );

    await engine.applyOrderedMutations([mCreateTable, mCellA, mCellB]);

    final tbl = engine.blocks['tbl_1']!;
    expect(_deltaText(tbl.tableCells['r1:c1']!), '100 triệu');
    expect(_deltaText(tbl.tableCells['r1:c2']!), 'Hoàn thành');
    expect(tbl.tableCellAuthors['r1:c1'], 'userA');
    expect(tbl.tableCellAuthors['r1:c2'], 'userB');
    expect(engine.proposals, isEmpty);
    expect(engine.quarantine, isEmpty);
  });

  test('Poison-pill signed mutation with broken schema does not stall sync cursor', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'owner',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
    );

    // Valid Ed25519 signature, but delta is a String instead of a List!
    final mPoison = await _makeSignedMutation(
      mutationId: 'm_poison',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userA',
      signingKey: memberASign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_bad',
        'section_id': 'sec_1',
        'order_key': 'c',
        'delta': 'NOT_A_VALID_DELTA_ARRAY',
      },
    );

    // Subsequent valid mutation at seq 3 MUST still be applied!
    final mGood = await _makeSignedMutation(
      mutationId: 'm_good',
      projectId: projectId,
      serverSeq: 3,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_good',
        'section_id': 'sec_1',
        'order_key': 'd',
        'delta': (Delta()..insert('Dữ liệu vẫn sync bình thường\n')).toJson(),
      },
    );

    await engine.applyOrderedMutations([mPoison, mGood]);

    expect(engine.lastAppliedSeq, 3);
    expect(engine.quarantine.length, 1);
    expect(engine.quarantine.first.serverSeq, 2);
    expect(engine.quarantine.first.reason, 'malformed_payload');
    expect(engine.blocks.containsKey('b_bad'), isFalse);
    expect(
      _deltaText(engine.blocks['b_good']!.delta),
      'Dữ liệu vẫn sync bình thường\n',
    );
  });

  test('Invalid Ed25519 signature is rejected and quarantined without stalling cursor', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'owner',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
    );

    final valid = await _makeSignedMutation(
      mutationId: 'm_forged',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userA',
      signingKey: memberBSign, // WRONG key for userA!
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_forged',
        'section_id': 'sec_1',
        'order_key': 'a',
        'delta': (Delta()..insert('Giả mạo\n')).toJson(),
      },
    );

    await engine.applyOrderedMutations([valid]);
    expect(engine.lastAppliedSeq, 2);
    expect(engine.blocks, isEmpty);
    expect(engine.quarantine.single.reason, 'invalid_signature');
  });

  test('Quill Delta transform preserves bold attribute during concurrent edit rebase', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'owner',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
    );

    final mCreate = await _makeSignedMutation(
      mutationId: 'm1',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_rich',
        'section_id': 'sec_1',
        'order_key': 'a',
        'delta': (Delta()..insert('Hello world\n')).toJson(),
      },
    );

    // User A bolds "Hello world" based on v1
    final mBoldA = await _makeSignedMutation(
      mutationId: 'm2',
      projectId: projectId,
      serverSeq: 3,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userA',
      signingKey: memberASign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b_rich',
        'base_version': 1,
        'delta': (Delta()..retain(11, {'bold': true})).toJson(),
      },
    );

    // User B inserts "big " before "world" ALSO based on stale v1!
    final mInsertB = await _makeSignedMutation(
      mutationId: 'm3',
      projectId: projectId,
      serverSeq: 4,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userB',
      signingKey: memberBSign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b_rich',
        'base_version': 1,
        'delta': (Delta()
              ..retain(6)
              ..insert('big '))
            .toJson(),
      },
    );

    await engine.applyOrderedMutations([mCreate, mBoldA, mInsertB]);
    final result = engine.blocks['b_rich']!.delta;
    expect(_deltaText(result), 'Hello big world\n');

    // Verify bold attribute was preserved after rebase
    final ops = result.toJson();
    final hasBold = ops.any(
      (op) => (op['attributes'] as Map?)?['bold'] == true,
    );
    expect(hasBold, isTrue);
  });

  test('Ghost Swap preview is non-destructive and rejecting parent flags child proposal', () async {
    final engine = CollabSyncEngine(
      projectId: projectId,
      localUserId: 'owner',
      initialEpoch: epoch3,
      memberPublicKeys: pubKeys,
    );

    final mCreate = await _makeSignedMutation(
      mutationId: 'm_c',
      projectId: projectId,
      serverSeq: 2,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_sec2',
        'section_id': 'sec_2', // userA is NOT assigned to sec_2 -> proposal
        'order_key': 'a',
        'delta': (Delta()..insert('Bản gốc\n')).toJson(),
      },
    );

    final mPropA = await _makeSignedMutation(
      mutationId: 'prop_a',
      projectId: projectId,
      serverSeq: 3,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userA',
      signingKey: memberASign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b_sec2',
        'base_version': 1,
        'delta': (Delta()
              ..retain(7)
              ..insert(' + A'))
            .toJson(),
      },
    );

    final mPropB = await _makeSignedMutation(
      mutationId: 'prop_b',
      projectId: projectId,
      serverSeq: 4,
      epochId: 3,
      epochKey: epoch3Key,
      authorId: 'userB',
      signingKey: memberBSign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b_sec2',
        'base_version': 1,
        'depends_on_proposal_id': 'prop_a',
        'delta': (Delta()
              ..retain(7)
              ..insert(' + B'))
            .toJson(),
      },
    );

    await engine.applyOrderedMutations([mCreate, mPropA, mPropB]);

    // Preview does NOT mutate `main`
    final preview = engine.previewProposal('prop_a');
    expect(_deltaText(preview.delta), 'Bản gốc + A\n');
    expect(_deltaText(engine.blocks['b_sec2']!.delta), 'Bản gốc\n');

    // Rejecting parent quarantines dependent child proposal
    expect(engine.rejectProposal('prop_a', reviewerId: 'owner'), isTrue);
    expect(engine.proposals['prop_a']!.status, ProposalStatus.rejected);
    expect(engine.proposals['prop_b']!.status, ProposalStatus.quarantined);
    expect(engine.proposals['prop_b']!.reason, 'parent_proposal_rejected');

    // Presence slot HMAC hides raw block_id and rotates per epoch
    final slot3 = CollabCrypto.computePresenceSlot(
      projectEpochKey: epoch3Key,
      blockId: 'b_sec2',
    );
    final slot4 = CollabCrypto.computePresenceSlot(
      projectEpochKey: CollabCrypto.generateEpochKey(),
      blockId: 'b_sec2',
    );
    expect(slot3.contains('b_sec2'), isFalse);
    expect(slot3, isNot(equals(slot4)));
    expect(base64Url.decode(slot3).length, 32);
  });
}
