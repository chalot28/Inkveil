import 'dart:io';
import 'package:flutter_quill/quill_delta.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/collab_models.dart';
import 'package:note/services/collab_crypto.dart';
import 'package:note/services/collab_native_bridge.dart';
import 'package:note/services/collab_sync_engine.dart';

void main() {
  test('Dart encrypts/signs -> Go libinkveil_collab.so verifies/decrypts batch & matches HMAC', () async {
    const libPath = 'native/collab_core/dist/linux/libinkveil_collab.so';
    expect(File(libPath).existsSync(), isTrue,
        reason: 'Run note_app/native/collab_core/build_linux.sh first');

    final bridge = CollabNativeBridge.tryOpen(explicitPath: libPath);
    expect(bridge, isNotNull);

    final keyA = await CollabCrypto.generateSigningKeyPair();
    final keyB = await CollabCrypto.generateSigningKeyPair();
    final pubA = await CollabCrypto.exportPublicKeyB64(keyA);
    final pubB = await CollabCrypto.exportPublicKeyB64(keyB);
    final epoch3Key = CollabCrypto.generateEpochKey();

    // Valid mutation encrypted & signed in Dart
    final ctGood = await CollabCrypto.encryptPayload(
      epochKeyBytes: epoch3Key,
      payload: {'block_id': 'b1', 'text': 'Xin chào từ Dart qua Go FFI!'},
    );
    final mGood = await CollabCrypto.signEnvelope(
      unsigned: WireMutation(
        mutationId: 'm_good',
        projectId: 'proj_ffi',
        serverSeq: 5,
        epochId: 3,
        authorId: 'userA',
        authorPublicKeyB64: pubA,
        typeName: CollabMutationType.blockDelta.name,
        ciphertextB64: ctGood,
        signatureB64: '',
        createdAt: DateTime.utc(2026, 12, 28, 12, 0, 5),
      ),
      signingKeyPair: keyA,
    );

    // Forged mutation claiming userA but signed by keyB
    final mForged = await CollabCrypto.signEnvelope(
      unsigned: WireMutation(
        mutationId: 'm_forged',
        projectId: 'proj_ffi',
        serverSeq: 6,
        epochId: 3,
        authorId: 'userA',
        authorPublicKeyB64: pubB,
        typeName: CollabMutationType.blockDelta.name,
        ciphertextB64: ctGood,
        signatureB64: '',
        createdAt: DateTime.utc(2026, 12, 28, 12, 0, 6),
      ),
      signingKeyPair: keyB,
    );

    final result = bridge!.verifyAndDecryptBatch(
      projectId: 'proj_ffi',
      lastAppliedSeq: 4,
      currentEpochId: 4,
      currentEpochPublishedAtSeq: 4,
      epochKeys: {3: epoch3Key},
      memberPublicKeys: {'userA': pubA, 'userB': pubB},
      mutations: [mForged, mGood],
    );

    expect(result.ok, isTrue);
    expect(result.nextSeq, 6);
    expect(result.accepted.length, 1);
    expect(result.accepted.first.mutationId, 'm_good');
    expect(result.accepted.first.isStaleEpoch, isTrue);
    expect(result.accepted.first.payload['text'], 'Xin chào từ Dart qua Go FFI!');

    expect(result.quarantined.length, 1);
    expect(result.quarantined.first.mutationId, 'm_forged');
    expect(result.quarantined.first.reason, 'invalid_signature');

    // Verify Go and Dart produce byte-identical HMAC-SHA256 presence slot tokens
    final dartSlot = CollabCrypto.computePresenceSlot(
      projectEpochKey: epoch3Key,
      blockId: 'b1',
    );
    final goSlot = bridge.computePresenceSlot(
      projectEpochKey: epoch3Key,
      blockId: 'b1',
    );
    expect(goSlot, equals(dartSlot));
  }, skip: Platform.isLinux ? false : 'Linux-only libinkveil_collab.so FFI test');

  test('CollabSyncEngine uses native Go bridge end-to-end including mid-batch epochRotate', () async {
    const libPath = 'native/collab_core/dist/linux/libinkveil_collab.so';
    final bridge = CollabNativeBridge.tryOpen(explicitPath: libPath);
    expect(bridge, isNotNull);

    final ownerSign = await CollabCrypto.generateSigningKeyPair();
    final aSign = await CollabCrypto.generateSigningKeyPair();
    final bSign = await CollabCrypto.generateSigningKeyPair();
    final ownerEx = await CollabCrypto.generateExchangeKeyPair();
    final aEx = await CollabCrypto.generateExchangeKeyPair();

    final pubKeys = {
      'owner': await CollabCrypto.exportPublicKeyB64(ownerSign),
      'userA': await CollabCrypto.exportPublicKeyB64(aSign),
      'userB': await CollabCrypto.exportPublicKeyB64(bSign),
    };

    final epoch1Key = CollabCrypto.generateEpochKey();
    final epoch2Key = CollabCrypto.generateEpochKey();

    final engine = CollabSyncEngine(
      projectId: 'proj_engine_ffi',
      localUserId: 'userA',
      initialEpoch: EpochRecord(
        epochId: 1,
        publishedAtSeq: 1,
        keyBytes: epoch1Key,
        memberRoles: const {
          'owner': CollabRole.owner,
          'userA': CollabRole.contributor,
          'userB': CollabRole.contributor,
        },
        sectionAssignments: const {
          'userA': {'sec_1'},
          'userB': {'sec_1'},
        },
      ),
      memberPublicKeys: pubKeys,
      localExchangeKeyPair: aEx,
      nativeBridge: bridge,
    );
    expect(engine.isUsingNativeCore, isTrue);

    Future<WireMutation> sign({
      required String id,
      required int seq,
      required int epochId,
      required List<int> key,
      required String author,
      required dynamic signingKey,
      required CollabMutationType type,
      required Map<String, dynamic> payload,
    }) async {
      final ct = await CollabCrypto.encryptPayload(epochKeyBytes: key, payload: payload);
      final pub = await CollabCrypto.exportPublicKeyB64(signingKey);
      return CollabCrypto.signEnvelope(
        unsigned: WireMutation(
          mutationId: id,
          projectId: 'proj_engine_ffi',
          serverSeq: seq,
          epochId: epochId,
          authorId: author,
          authorPublicKeyB64: pub,
          typeName: type.name,
          ciphertextB64: ct,
          signatureB64: '',
          createdAt: DateTime.utc(2026, 12, 29, 3, 0, seq),
        ),
        signingKeyPair: signingKey,
      );
    }

    final mCreate = await sign(
      id: 'm1',
      seq: 2,
      epochId: 1,
      key: epoch1Key,
      author: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b1',
        'section_id': 'sec_1',
        'order_key': 'a',
        'delta': (Delta()..insert('Gốc\n')).toJson(),
      },
    );

    final mRotate = await sign(
      id: 'm2_rot',
      seq: 3,
      epochId: 1,
      key: epoch1Key,
      author: 'owner',
      signingKey: ownerSign,
      type: CollabMutationType.epochRotate,
      payload: {
        'new_epoch_id': 2,
        'revoked_user_ids': ['userB'],
        'wrapped_keys': {
          'owner': await CollabCrypto.wrapEpochKey(
            epochKeyBytes: epoch2Key,
            recipientPublicKey: await ownerEx.extractPublicKey(),
          ),
          'userA': await CollabCrypto.wrapEpochKey(
            epochKeyBytes: epoch2Key,
            recipientPublicKey: await aEx.extractPublicKey(),
          ),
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

    // Same batch! Encrypted with NEW epoch 2 key -> must be re-batched & decrypted.
    final mAfterRotate = await sign(
      id: 'm3_new_epoch',
      seq: 4,
      epochId: 2,
      key: epoch2Key,
      author: 'userA',
      signingKey: aSign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b1',
        'base_version': 1,
        'delta': (Delta()
              ..retain(3)
              ..insert(' + E2'))
            .toJson(),
      },
    );

    // Stale-epoch write from revoked userB -> quarantined as stale_epoch.
    final mStaleB = await sign(
      id: 'm4_stale_b',
      seq: 5,
      epochId: 1,
      key: epoch1Key,
      author: 'userB',
      signingKey: bSign,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b1',
        'base_version': 1,
        'delta': (Delta()
              ..retain(3)
              ..insert(' (B)'))
            .toJson(),
      },
    );

    await engine.applyOrderedMutations([mStaleB, mAfterRotate, mRotate, mCreate]);

    expect(engine.currentEpochId, 2);
    expect(engine.lastAppliedSeq, 5);
    expect(engine.quarantine, isEmpty);
    expect(engine.proposals['m4_stale_b']?.status, ProposalStatus.quarantined);
    expect(engine.proposals['m4_stale_b']?.reason, 'stale_epoch');

    final text = engine.blocks['b1']!.delta
        .toList()
        .where((op) => op.isInsert && op.data is String)
        .map((op) => op.data as String)
        .join();
    expect(text, 'Gốc + E2\n');

    expect(
      engine.computePresenceSlot('b1'),
      equals(CollabCrypto.computePresenceSlot(projectEpochKey: epoch2Key, blockId: 'b1')),
    );
  }, skip: Platform.isLinux ? false : 'Linux-only libinkveil_collab.so FFI test');
}
