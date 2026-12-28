import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/collab_models.dart';
import 'package:note/services/collab_crypto.dart';
import 'package:note/services/collab_native_bridge.dart';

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
  });
}
