import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:note/models/collab_models.dart';

typedef _VerifyBatchNative = Pointer<Utf8> Function(Pointer<Utf8> reqJson);
typedef _VerifyBatchDart = Pointer<Utf8> Function(Pointer<Utf8> reqJson);

typedef _PresenceSlotNative = Pointer<Utf8> Function(
  Pointer<Utf8> epochKeyB64,
  Pointer<Utf8> blockId,
);
typedef _PresenceSlotDart = Pointer<Utf8> Function(
  Pointer<Utf8> epochKeyB64,
  Pointer<Utf8> blockId,
);

typedef _FreeNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeDart = void Function(Pointer<Utf8> ptr);

class NativeDecryptedMutation {
  final String mutationId;
  final int serverSeq;
  final int epochId;
  final String authorId;
  final String typeName;
  final bool isStaleEpoch;
  final Map<String, dynamic> payload;

  const NativeDecryptedMutation({
    required this.mutationId,
    required this.serverSeq,
    required this.epochId,
    required this.authorId,
    required this.typeName,
    required this.isStaleEpoch,
    required this.payload,
  });
}

class NativeBatchResult {
  final bool ok;
  final int nextSeq;
  final List<NativeDecryptedMutation> accepted;
  final List<QuarantinedMutation> quarantined;
  final String? error;

  const NativeBatchResult({
    required this.ok,
    required this.nextSeq,
    required this.accepted,
    required this.quarantined,
    this.error,
  });
}

/// Dart FFI bridge to the Go native `libinkveil_collab.so` library
/// (`note_app/native/collab_core`).
///
/// Offloads CPU-heavy batch Ed25519 verification, XChaCha20-Poly1305 decryption,
/// and HMAC-SHA256 presence slot hashing to Go while keeping E2EE 100% client-side.
class CollabNativeBridge {
  final DynamicLibrary _lib;
  late final _VerifyBatchDart _verifyBatch;
  late final _PresenceSlotDart _presenceSlot;
  late final _FreeDart _freeString;

  CollabNativeBridge._(this._lib) {
    _verifyBatch = _lib
        .lookup<NativeFunction<_VerifyBatchNative>>(
          'collab_verify_and_decrypt_batch',
        )
        .asFunction();
    _presenceSlot = _lib
        .lookup<NativeFunction<_PresenceSlotNative>>(
          'collab_compute_presence_slot',
        )
        .asFunction();
    _freeString = _lib
        .lookup<NativeFunction<_FreeNative>>('collab_free_string')
        .asFunction();
  }

  /// Tries to load `libinkveil_collab` from standard locations or [explicitPath].
  /// Returns `null` if the native library is not built on this platform so callers
  /// can fall back to pure Dart seamlessly.
  static CollabNativeBridge? tryOpen({String? explicitPath}) {
    final candidates = <String>[
      if (explicitPath != null) explicitPath,
      if (Platform.isLinux) ...[
        'libinkveil_collab.so',
        'native/collab_core/dist/linux/libinkveil_collab.so',
        'note_app/native/collab_core/dist/linux/libinkveil_collab.so',
      ],
      if (Platform.isAndroid) 'libinkveil_collab.so',
      if (Platform.isMacOS) 'libinkveil_collab.dylib',
      if (Platform.isWindows) 'inkveil_collab.dll',
    ];

    for (final path in candidates) {
      try {
        final lib = DynamicLibrary.open(path);
        return CollabNativeBridge._(lib);
      } catch (_) {
        // Try next candidate.
      }
    }
    return null;
  }

  /// Verifies Ed25519 signatures and decrypts XChaCha20-Poly1305 mutation
  /// envelopes in a single FFI batch call into Go.
  NativeBatchResult verifyAndDecryptBatch({
    required String projectId,
    required int lastAppliedSeq,
    required int currentEpochId,
    required int currentEpochPublishedAtSeq,
    required Map<int, List<int>> epochKeys,
    required Map<String, String> memberPublicKeys,
    required List<WireMutation> mutations,
  }) {
    final reqJson = jsonEncode({
      'project_id': projectId,
      'last_applied_seq': lastAppliedSeq,
      'current_epoch_id': currentEpochId,
      'current_epoch_published_at_seq': currentEpochPublishedAtSeq,
      'epoch_keys': epochKeys.map((k, v) => MapEntry(k.toString(), base64Encode(v))),
      'member_public_keys': memberPublicKeys,
      'mutations': mutations.map((m) => m.toJson()).toList(),
    });

    final reqPtr = reqJson.toNativeUtf8();
    Pointer<Utf8>? respPtr;
    try {
      respPtr = _verifyBatch(reqPtr);
      final raw = respPtr.toDartString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final ok = decoded['ok'] == true;
      final accepted = (decoded['accepted'] as List<dynamic>? ?? const []).map((e) {
        final m = e as Map<String, dynamic>;
        return NativeDecryptedMutation(
          mutationId: m['mutation_id'] as String,
          serverSeq: (m['server_seq'] as num).toInt(),
          epochId: (m['epoch_id'] as num).toInt(),
          authorId: m['author_id'] as String,
          typeName: m['type'] as String,
          isStaleEpoch: m['is_stale_epoch'] == true,
          payload: (m['payload'] as Map<String, dynamic>?) ?? const {},
        );
      }).toList();

      final quarantined =
          (decoded['quarantined'] as List<dynamic>? ?? const []).map((e) {
        final m = e as Map<String, dynamic>;
        return QuarantinedMutation(
          serverSeq: (m['server_seq'] as num).toInt(),
          mutationId: m['mutation_id'] as String,
          authorId: m['author_id'] as String,
          reason: m['reason'] as String,
          errorDetail: m['error_detail']?.toString(),
          recordedAt: DateTime.now().toUtc(),
        );
      }).toList();

      return NativeBatchResult(
        ok: ok,
        nextSeq: (decoded['next_seq'] as num?)?.toInt() ?? lastAppliedSeq,
        accepted: accepted,
        quarantined: quarantined,
        error: decoded['error']?.toString(),
      );
    } finally {
      calloc.free(reqPtr);
      if (respPtr != null && respPtr != nullptr) {
        _freeString(respPtr);
      }
    }
  }

  /// Computes the opaque HMAC-SHA256 presence slot token in Go.
  String computePresenceSlot({
    required List<int> projectEpochKey,
    required String blockId,
  }) {
    final keyPtr = base64Encode(projectEpochKey).toNativeUtf8();
    final blockPtr = blockId.toNativeUtf8();
    Pointer<Utf8>? respPtr;
    try {
      respPtr = _presenceSlot(keyPtr, blockPtr);
      final decoded = jsonDecode(respPtr.toDartString()) as Map<String, dynamic>;
      if (decoded['ok'] != true) {
        throw StateError('Native computePresenceSlot failed: ${decoded['error']}');
      }
      return decoded['slot'] as String;
    } finally {
      calloc.free(keyPtr);
      calloc.free(blockPtr);
      if (respPtr != null && respPtr != nullptr) {
        _freeString(respPtr);
      }
    }
  }
}
