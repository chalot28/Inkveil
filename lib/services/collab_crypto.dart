import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:cryptography/cryptography.dart';
import 'package:note/models/collab_models.dart';

/// Cryptographic primitives for zero-knowledge team collaboration.
///
/// - Content confidentiality: XChaCha20-Poly1305 (24-byte nonce) per epoch key.
/// - Author authenticity: Ed25519 detached signatures on every [WireMutation].
/// - Presence privacy: HMAC-SHA256 slot tokens so the server routes soft-lock
///   indicators without seeing raw `block_id` strings.
/// - Key distribution: X25519 ephemeral key agreement + XChaCha20-Poly1305
///   wrapping of each epoch key for active members only.
class CollabCrypto {
  static final Xchacha20 _aead = Xchacha20.poly1305Aead();
  static final Ed25519 _ed25519 = Ed25519();
  static final X25519 _x25519 = X25519();
  static const int _nonceLength = 24;
  static const int _macLength = 16;

  /// Generates a random 256-bit epoch key.
  static Uint8List generateEpochKey() {
    final rng = Random.secure();
    return Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
  }

  static Future<SimpleKeyPair> generateSigningKeyPair() =>
      _ed25519.newKeyPair();

  static Future<String> exportPublicKeyB64(SimpleKeyPair keyPair) async {
    final pub = await keyPair.extractPublicKey();
    return base64Encode(pub.bytes);
  }

  static Future<SimpleKeyPair> generateExchangeKeyPair() =>
      _x25519.newKeyPair();

  /// Computes an opaque presence slot token for a block so the sync server
  /// cannot infer block structure or IDs from typing indicators.
  static String computePresenceSlot({
    required List<int> projectEpochKey,
    required String blockId,
  }) {
    final hmac = crypto_hash.Hmac(crypto_hash.sha256, projectEpochKey);
    return base64UrlEncode(hmac.convert(utf8.encode(blockId)).bytes);
  }

  /// Encrypts a JSON payload map using the epoch's XChaCha20-Poly1305 key.
  static Future<String> encryptPayload({
    required List<int> epochKeyBytes,
    required Map<String, dynamic> payload,
  }) async {
    final plaintext = utf8.encode(jsonEncode(payload));
    final nonce = _aead.newNonce();
    final secretKey = SecretKey(epochKeyBytes);
    final box = await _aead.encrypt(plaintext, secretKey: secretKey, nonce: nonce);
    final combined = BytesBuilder(copy: false)
      ..add(box.nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return base64Encode(combined.toBytes());
  }

  /// Decrypts and parses a JSON payload map using the epoch's key.
  static Future<Map<String, dynamic>> decryptPayload({
    required List<int> epochKeyBytes,
    required String ciphertextB64,
  }) async {
    final raw = base64Decode(ciphertextB64);
    if (raw.length < _nonceLength + _macLength) {
      throw const FormatException('Ciphertext too short');
    }
    final nonce = raw.sublist(0, _nonceLength);
    final macBytes = raw.sublist(raw.length - _macLength);
    final cipherText = raw.sublist(_nonceLength, raw.length - _macLength);
    final box = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));
    final plaintext = await _aead.decrypt(box, secretKey: SecretKey(epochKeyBytes));
    final decoded = jsonDecode(utf8.decode(plaintext));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Decrypted mutation payload must be a JSON object');
    }
    return decoded;
  }

  /// Signs a [WireMutation]'s canonical fields using Ed25519 and returns a copy
  /// with `signatureB64` populated.
  static Future<WireMutation> signEnvelope({
    required WireMutation unsigned,
    required SimpleKeyPair signingKeyPair,
  }) async {
    final pub = await signingKeyPair.extractPublicKey();
    final sig = await _ed25519.sign(
      utf8.encode(unsigned.canonicalSigningMessage()),
      keyPair: signingKeyPair,
    );
    return WireMutation(
      mutationId: unsigned.mutationId,
      projectId: unsigned.projectId,
      serverSeq: unsigned.serverSeq,
      epochId: unsigned.epochId,
      authorId: unsigned.authorId,
      authorPublicKeyB64: base64Encode(pub.bytes),
      typeName: unsigned.typeName,
      ciphertextB64: unsigned.ciphertextB64,
      signatureB64: base64Encode(sig.bytes),
      createdAt: unsigned.createdAt,
    );
  }

  /// Verifies the detached Ed25519 signature of [mutation].
  ///
  /// If [expectedPublicKeyB64] is provided, also enforces that the envelope's
  /// embedded public key matches the trusted directory key for `authorId`.
  static Future<bool> verifyEnvelope({
    required WireMutation mutation,
    String? expectedPublicKeyB64,
  }) async {
    try {
      if (expectedPublicKeyB64 != null &&
          expectedPublicKeyB64 != mutation.authorPublicKeyB64) {
        return false;
      }
      final pubBytes = base64Decode(mutation.authorPublicKeyB64);
      final sigBytes = base64Decode(mutation.signatureB64);
      if (pubBytes.length != 32 || sigBytes.length != 64) {
        return false;
      }
      final signature = Signature(
        sigBytes,
        publicKey: SimplePublicKey(pubBytes, type: KeyPairType.ed25519),
      );
      return await _ed25519.verify(
        utf8.encode(mutation.canonicalSigningMessage()),
        signature: signature,
      );
    } catch (_) {
      return false;
    }
  }

  /// Wraps a new epoch key for a single active member using X25519 + AEAD.
  static Future<String> wrapEpochKey({
    required List<int> epochKeyBytes,
    required SimplePublicKey recipientPublicKey,
  }) async {
    final ephemeral = await _x25519.newKeyPair();
    final ephemeralPub = await ephemeral.extractPublicKey();
    final shared = await _x25519.sharedSecretKey(
      keyPair: ephemeral,
      remotePublicKey: recipientPublicKey,
    );
    final sharedBytes = await shared.extractBytes();
    final wrappedCipher = await encryptPayload(
      epochKeyBytes: sharedBytes,
      payload: {'k': base64Encode(epochKeyBytes)},
    );
    return jsonEncode({
      'epk': base64Encode(ephemeralPub.bytes),
      'ct': wrappedCipher,
    });
  }

  /// Unwraps an epoch key using the recipient's X25519 private key.
  static Future<Uint8List> unwrapEpochKey({
    required String wrappedJson,
    required SimpleKeyPair recipientKeyPair,
  }) async {
    final map = jsonDecode(wrappedJson) as Map<String, dynamic>;
    final epkBytes = base64Decode(map['epk'] as String);
    final ct = map['ct'] as String;
    final shared = await _x25519.sharedSecretKey(
      keyPair: recipientKeyPair,
      remotePublicKey: SimplePublicKey(epkBytes, type: KeyPairType.x25519),
    );
    final sharedBytes = await shared.extractBytes();
    final payload = await decryptPayload(
      epochKeyBytes: sharedBytes,
      ciphertextB64: ct,
    );
    return Uint8List.fromList(base64Decode(payload['k'] as String));
  }
}
