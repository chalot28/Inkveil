import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Exception thrown when AEAD authentication fails, data is tampered,
/// or a wrong decryption key is used.
class CryptoAuthenticationException implements Exception {
  final String message;
  const CryptoAuthenticationException(this.message);

  @override
  String toString() => 'CryptoAuthenticationException: $message';
}

/// Abstract secure key storage so EncryptionService can be backed by
/// OS Keystore/Keychain in production and InMemorySecureKeyStore in tests.
abstract class SecureKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureStorageKeyStore implements SecureKeyStore {
  final FlutterSecureStorage _storage;

  FlutterSecureStorageKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Zero-Knowledge AEAD Encryption Service using XChaCha20-Poly1305 (24-byte nonce).
/// Maintains backward-compatible decryption for legacy v1 (12-byte ChaCha20) ciphertexts.
class EncryptionService {
  static const String masterKeyStorageKey = 'safe_note_v2_master_key';
  static const String _v2Prefix = 'v2:';
  static const int _xchachaNonceSize = 24;
  static const int _chachaLegacyNonceSize = 12;
  static const int _macSize = 16;

  static final EncryptionService _instance = EncryptionService._internal();
  factory EncryptionService() => _instance;

  EncryptionService._internal()
      : _keyStore = FlutterSecureStorageKeyStore(),
        _storageKey = masterKeyStorageKey;

  /// Creates an isolated EncryptionService instance backed by its own
  /// dedicated key in SecureStorage (e.g. separate key for Vault vs Notes).
  EncryptionService.withStorageKey({
    required String storageKey,
    SecureKeyStore? keyStore,
  })  : _keyStore = keyStore ?? FlutterSecureStorageKeyStore(),
        _storageKey = storageKey;

  /// Dedicated constructor for isolated unit/security testing.
  EncryptionService.forTesting({
    required SecureKeyStore keyStore,
    String storageKey = masterKeyStorageKey,
  })  : _keyStore = keyStore,
        _storageKey = storageKey;

  final SecureKeyStore _keyStore;
  final String _storageKey;
  final Xchacha20 _xchacha = Xchacha20.poly1305Aead();
  final Chacha20 _legacyChacha = Chacha20.poly1305Aead();

  Uint8List? _cachedKeyBytes;
  Future<SecretKey>? _pendingKeyLoad;

  bool get hasCachedKey => _cachedKeyBytes != null;

  /// Clears the in-memory key buffer (e.g. on Vault lock / Panic Lock).
  void lockMemoryKey() {
    _pendingKeyLoad = null;
    if (_cachedKeyBytes != null) {
      _cachedKeyBytes!.fillRange(0, _cachedKeyBytes!.length, 0);
      _cachedKeyBytes = null;
    }
  }

  Future<SecretKey> _getOrCreateMasterKey() async {
    if (_cachedKeyBytes != null) {
      return SecretKey(Uint8List.fromList(_cachedKeyBytes!));
    }

    final pending = _pendingKeyLoad;
    if (pending != null) {
      final key = await pending;
      return SecretKey(Uint8List.fromList(await key.extractBytes()));
    }

    final future = _loadOrCreateMasterKeyInternal();
    _pendingKeyLoad = future;
    try {
      final key = await future;
      return SecretKey(Uint8List.fromList(await key.extractBytes()));
    } finally {
      if (identical(_pendingKeyLoad, future)) {
        _pendingKeyLoad = null;
      }
    }
  }

  Future<SecretKey> _loadOrCreateMasterKeyInternal() async {
    String? storedB64 = await _keyStore.read(_storageKey);
    if (storedB64 != null && storedB64.isNotEmpty) {
      final decoded = base64.decode(storedB64);
      if (decoded.length != 32) {
        throw const CryptoAuthenticationException(
            'Stored master key has invalid length (expected 32 bytes).');
      }
      _cachedKeyBytes = Uint8List.fromList(decoded);
      return SecretKey(Uint8List.fromList(_cachedKeyBytes!));
    }

    // Generate cryptographically random 256-bit key
    final random = Random.secure();
    final newKey = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      newKey[i] = random.nextInt(256);
    }

    await _keyStore.write(_storageKey, base64.encode(newKey));
    _cachedKeyBytes = newKey;
    return SecretKey(Uint8List.fromList(_cachedKeyBytes!));
  }

  Future<SecretKey?> _getLegacyEnvKey() async {
    try {
      final keyString = dotenv.env['encryption_key'];
      if (keyString == null || keyString.isEmpty) return null;
      final keyBytes = base64.decode(keyString);
      if (keyBytes.length != 32) return null;
      return SecretKey(keyBytes);
    } catch (_) {
      return null;
    }
  }

  /// Exports the current 256-bit master key as base64 for user backup (Recovery Key).
  Future<String> exportRecoveryKey() async {
    final key = await _getOrCreateMasterKey();
    final bytes = await key.extractBytes();
    return base64.encode(bytes);
  }

  /// Validates and installs a base64-encoded 256-bit master key (Recovery Key).
  Future<void> importRecoveryKey(String base64Key) async {
    final cleaned = base64Key.trim().replaceAll(RegExp(r'\s+'), '');
    final Uint8List decoded;
    try {
      decoded = base64.decode(cleaned);
    } catch (e) {
      throw CryptoAuthenticationException('Invalid recovery key format: $e');
    }
    if (decoded.length != 32) {
      throw const CryptoAuthenticationException(
        'Recovery key must decode to exactly 32 bytes.',
      );
    }
    await _keyStore.write(_storageKey, base64.encode(decoded));
    _cachedKeyBytes = Uint8List.fromList(decoded);
  }

  /// Zero-Knowledge key wrapping: encrypts the local 256-bit master key using
  /// a key derived from [password] via PBKDF2-SHA256 (off-UI isolate) + XChaCha20-Poly1305.
  Future<String> wrapMasterKeyWithPassword(
    String password, {
    int iterations = PasswordHasher.defaultIterations,
  }) async {
    if (password.isEmpty) {
      throw ArgumentError('Password cannot be empty');
    }
    final masterKey = await _getOrCreateMasterKey();
    final masterKeyBytes = Uint8List.fromList(await masterKey.extractBytes());

    final random = Random.secure();
    final salt = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      salt[i] = random.nextInt(256);
    }

    final derivedBytes = await PasswordHasher.deriveKeyBytesAsync(
      password,
      salt,
      iterations: iterations,
      keyLength: 32,
    );
    final wrappingKey = SecretKey(derivedBytes);
    final box = await _xchacha.encrypt(masterKeyBytes, secretKey: wrappingKey);

    final packed = Uint8List(
      box.nonce.length + box.mac.bytes.length + box.cipherText.length,
    );
    var offset = 0;
    packed.setRange(offset, offset + box.nonce.length, box.nonce);
    offset += box.nonce.length;
    packed.setRange(offset, offset + box.mac.bytes.length, box.mac.bytes);
    offset += box.mac.bytes.length;
    packed.setRange(offset, offset + box.cipherText.length, box.cipherText);

    return 'kw1\$$iterations\$${base64.encode(salt)}\$${base64.encode(packed)}';
  }

  /// Unwraps a server-stored `kw1$...` master key bundle using [password]
  /// and installs it locally so a new device can seamlessly decrypt synced notes.
  Future<void> unwrapAndInstallMasterKeyWithPassword(
    String password,
    String wrappedBundle,
  ) async {
    final parts = wrappedBundle.trim().split('\$');
    if (parts.length != 4 || parts[0] != 'kw1') {
      throw const CryptoAuthenticationException('Invalid wrapped key format.');
    }
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 10000) {
      throw const CryptoAuthenticationException('Invalid key derivation parameters.');
    }

    final Uint8List salt;
    final Uint8List packed;
    try {
      salt = base64.decode(parts[2]);
      packed = base64.decode(parts[3]);
    } catch (e) {
      throw CryptoAuthenticationException('Malformed wrapped key encoding: $e');
    }

    if (packed.length <= _xchachaNonceSize + _macSize) {
      throw const CryptoAuthenticationException('Truncated wrapped master key.');
    }

    final nonce = packed.sublist(0, _xchachaNonceSize);
    final macBytes = packed.sublist(_xchachaNonceSize, _xchachaNonceSize + _macSize);
    final cipherText = packed.sublist(_xchachaNonceSize + _macSize);

    final derivedBytes = await PasswordHasher.deriveKeyBytesAsync(
      password,
      salt,
      iterations: iterations,
      keyLength: 32,
    );
    final wrappingKey = SecretKey(derivedBytes);
    final box = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    final Uint8List masterKeyBytes;
    try {
      masterKeyBytes = Uint8List.fromList(
        await _xchacha.decrypt(box, secretKey: wrappingKey),
      );
    } catch (e) {
      throw CryptoAuthenticationException('Failed to unwrap master key: $e');
    }

    if (masterKeyBytes.length != 32) {
      throw const CryptoAuthenticationException('Unwrapped master key has invalid length.');
    }

    await _keyStore.write(_storageKey, base64.encode(masterKeyBytes));
    _cachedKeyBytes = masterKeyBytes;
  }

  /// Encrypts [clearText] using XChaCha20-Poly1305 with a fresh 24-byte nonce.
  Future<String> encrypt(String clearText) async {
    if (clearText.isEmpty) return '';

    final secretKey = await _getOrCreateMasterKey();
    final secretBox = await _xchacha.encrypt(
      utf8.encode(clearText),
      secretKey: secretKey,
    );

    final combined = Uint8List(
      secretBox.nonce.length + secretBox.mac.bytes.length + secretBox.cipherText.length,
    );
    var offset = 0;
    combined.setRange(offset, offset + secretBox.nonce.length, secretBox.nonce);
    offset += secretBox.nonce.length;
    combined.setRange(offset, offset + secretBox.mac.bytes.length, secretBox.mac.bytes);
    offset += secretBox.mac.bytes.length;
    combined.setRange(offset, offset + secretBox.cipherText.length, secretBox.cipherText);

    return '$_v2Prefix${base64.encode(combined)}';
  }

  /// Decrypts v2 (`v2:` XChaCha20-Poly1305) or legacy v1 (ChaCha20-Poly1305) ciphertext.
  /// Throws [CryptoAuthenticationException] on any tampering, wrong key, or malformed input.
  Future<String> decrypt(String encryptedPayload) async {
    if (encryptedPayload.isEmpty) return '';

    if (encryptedPayload.startsWith(_v2Prefix)) {
      return _decryptV2(encryptedPayload.substring(_v2Prefix.length));
    }
    return _decryptLegacyV1(encryptedPayload);
  }

  Future<String> _decryptV2(String base64Body) async {
    final Uint8List combined;
    try {
      combined = base64.decode(base64Body);
    } catch (e) {
      throw CryptoAuthenticationException('Malformed base64 payload: $e');
    }

    if (combined.length <= _xchachaNonceSize + _macSize) {
      throw const CryptoAuthenticationException('Truncated v2 ciphertext.');
    }

    final nonce = combined.sublist(0, _xchachaNonceSize);
    final macBytes = combined.sublist(_xchachaNonceSize, _xchachaNonceSize + _macSize);
    final cipherText = combined.sublist(_xchachaNonceSize + _macSize);

    final secretKey = await _getOrCreateMasterKey();
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    try {
      final clearBytes = await _xchacha.decrypt(secretBox, secretKey: secretKey);
      return utf8.decode(clearBytes);
    } catch (e) {
      throw CryptoAuthenticationException('AEAD authentication failed: $e');
    }
  }

  Future<String> _decryptLegacyV1(String base64Body) async {
    final Uint8List combined;
    try {
      combined = base64.decode(base64Body);
    } catch (e) {
      throw CryptoAuthenticationException('Malformed legacy base64 payload: $e');
    }

    if (combined.length <= _chachaLegacyNonceSize + _macSize) {
      throw const CryptoAuthenticationException('Truncated legacy ciphertext.');
    }

    final nonce = combined.sublist(0, _chachaLegacyNonceSize);
    final macBytes =
        combined.sublist(_chachaLegacyNonceSize, _chachaLegacyNonceSize + _macSize);
    final cipherText = combined.sublist(_chachaLegacyNonceSize + _macSize);
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    final legacyKey = await _getLegacyEnvKey();
    if (legacyKey != null) {
      try {
        final clearBytes = await _legacyChacha.decrypt(secretBox, secretKey: legacyKey);
        return utf8.decode(clearBytes);
      } catch (_) {}
    }

    final masterKey = await _getOrCreateMasterKey();
    try {
      final clearBytes = await _legacyChacha.decrypt(secretBox, secretKey: masterKey);
      return utf8.decode(clearBytes);
    } catch (e) {
      throw CryptoAuthenticationException('Legacy AEAD authentication failed: $e');
    }
  }
}

/// PBKDF2-HMAC-SHA256 password hasher for per-note lock & master PIN.
class PasswordHasher {
  static const int defaultIterations = 100000;
  static const int _saltLength = 16;
  static const int _derivedKeyLength = 32;

  static String hashPassword(String password, {int iterations = defaultIterations}) {
    if (password.isEmpty) {
      throw ArgumentError('Password cannot be empty');
    }
    final random = Random.secure();
    final salt = Uint8List(_saltLength);
    for (var i = 0; i < _saltLength; i++) {
      salt[i] = random.nextInt(256);
    }
    final derived = _pbkdf2Sha256(
      utf8.encode(password),
      salt,
      iterations,
      _derivedKeyLength,
    );
    return 'pbkdf2\$$iterations\$${base64.encode(salt)}\$${base64.encode(derived)}';
  }

  /// Async variant of [hashPassword] that runs PBKDF2 off the UI isolate.
  static Future<String> hashPasswordAsync(
    String password, {
    int iterations = defaultIterations,
  }) {
    return Isolate.run(() => hashPassword(password, iterations: iterations));
  }

  /// Async variant of [verifyPassword] that runs PBKDF2 off the UI isolate.
  static Future<bool> verifyPasswordAsync(String password, String storedHash) {
    return Isolate.run(() => verifyPassword(password, storedHash));
  }

  /// Async key derivation helper (runs PBKDF2 off the UI isolate).
  static Future<Uint8List> deriveKeyBytesAsync(
    String password,
    Uint8List salt, {
    int iterations = defaultIterations,
    int keyLength = _derivedKeyLength,
  }) {
    return Isolate.run(
      () => _pbkdf2Sha256(utf8.encode(password), salt, iterations, keyLength),
    );
  }

  static bool verifyPassword(String password, String storedHash) {
    if (password.isEmpty || storedHash.isEmpty) return false;
    final parts = storedHash.split('\$');
    if (parts.length != 4 || parts[0] != 'pbkdf2') return false;

    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 10000) return false;

    final Uint8List salt;
    final Uint8List expected;
    try {
      salt = base64.decode(parts[2]);
      expected = base64.decode(parts[3]);
    } catch (_) {
      return false;
    }

    final actual = _pbkdf2Sha256(
      utf8.encode(password),
      salt,
      iterations,
      expected.length,
    );
    return _constantTimeEquals(actual, expected);
  }

  static Uint8List _pbkdf2Sha256(
    List<int> password,
    List<int> salt,
    int iterations,
    int keyLength,
  ) {
    final hmac = crypto_hash.Hmac(crypto_hash.sha256, password);
    const hashLen = 32;
    final numBlocks = (keyLength + hashLen - 1) ~/ hashLen;
    final output = Uint8List(numBlocks * hashLen);

    for (var block = 1; block <= numBlocks; block++) {
      final blockInput = Uint8List(salt.length + 4)
        ..setRange(0, salt.length, salt);
      blockInput[salt.length] = (block >> 24) & 0xff;
      blockInput[salt.length + 1] = (block >> 16) & 0xff;
      blockInput[salt.length + 2] = (block >> 8) & 0xff;
      blockInput[salt.length + 3] = block & 0xff;

      var u = Uint8List.fromList(hmac.convert(blockInput).bytes);
      final t = Uint8List.fromList(u);

      for (var i = 1; i < iterations; i++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      output.setRange((block - 1) * hashLen, block * hashLen, t);
    }

    return output.sublist(0, keyLength);
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
