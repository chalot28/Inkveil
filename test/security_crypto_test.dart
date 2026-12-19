import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/encryption_service.dart';

/// In-memory mock of SecureKeyStore for deterministic, isolated security tests.
class InMemorySecureKeyStore implements SecureKeyStore {
  final Map<String, String> _store = {};

  @override
  Future<String?> read(String key) async => _store[key];

  @override
  Future<void> write(String key, String value) async {
    _store[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _store.remove(key);
  }
}

void main() {
  group('Strict XChaCha20-Poly1305 & Key Management Security Tests', () {
    late InMemorySecureKeyStore keyStore;
    late EncryptionService crypto;

    setUp(() {
      keyStore = InMemorySecureKeyStore();
      crypto = EncryptionService.forTesting(keyStore: keyStore);
    });

    test('Generates and persists a random 256-bit (32-byte) key in SecureKeyStore', () async {
      expect(await keyStore.read(EncryptionService.masterKeyStorageKey), isNull);

      final encrypted = await crypto.encrypt('Secret Zero-Knowledge Data');
      expect(encrypted, startsWith('v2:'));

      final storedKeyB64 = await keyStore.read(EncryptionService.masterKeyStorageKey);
      expect(storedKeyB64, isNotNull);
      final keyBytes = base64.decode(storedKeyB64!);
      expect(keyBytes.length, equals(32));
    });

    test('Produces unique 24-byte nonces (IND-CPA: same plaintext yields different ciphertexts)', () async {
      const plaintext = 'Mật khẩu ngân hàng: 123456';
      final c1 = await crypto.encrypt(plaintext);
      final c2 = await crypto.encrypt(plaintext);

      expect(c1, isNot(equals(c2)));
      expect(c1.startsWith('v2:'), isTrue);
      expect(c2.startsWith('v2:'), isTrue);

      final raw1 = base64.decode(c1.substring(3));
      final raw2 = base64.decode(c2.substring(3));
      // Minimum length: 24-byte nonce + 16-byte Poly1305 MAC + ciphertext
      expect(raw1.length, greaterThan(24 + 16));
      // First 24 bytes (nonce) must differ
      expect(raw1.sublist(0, 24), isNot(equals(raw2.sublist(0, 24))));

      expect(await crypto.decrypt(c1), equals(plaintext));
      expect(await crypto.decrypt(c2), equals(plaintext));
    });

    test('Tamper detection: flipping 1 bit in ciphertext MUST throw CryptoAuthenticationException', () async {
      final encrypted = await crypto.encrypt('Critical financial secret');
      final raw = Uint8List.fromList(base64.decode(encrypted.substring(3)));

      // Flip 1 bit in the ciphertext portion (last byte)
      raw[raw.length - 1] ^= 0x01;
      final tampered = 'v2:${base64.encode(raw)}';

      await expectLater(
        () => crypto.decrypt(tampered),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('Tamper detection: flipping 1 bit in Poly1305 MAC MUST throw CryptoAuthenticationException', () async {
      final encrypted = await crypto.encrypt('Critical financial secret');
      final raw = Uint8List.fromList(base64.decode(encrypted.substring(3)));

      // Flip 1 bit in MAC (bytes 24..39)
      raw[24] ^= 0x80;
      final tampered = 'v2:${base64.encode(raw)}';

      await expectLater(
        () => crypto.decrypt(tampered),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('Tamper detection: flipping 1 bit in 24-byte nonce MUST throw CryptoAuthenticationException', () async {
      final encrypted = await crypto.encrypt('Critical financial secret');
      final raw = Uint8List.fromList(base64.decode(encrypted.substring(3)));

      // Flip 1 bit in nonce (byte 0)
      raw[0] ^= 0x01;
      final tampered = 'v2:${base64.encode(raw)}';

      await expectLater(
        () => crypto.decrypt(tampered),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('Wrong key MUST throw CryptoAuthenticationException', () async {
      final encrypted = await crypto.encrypt('Belongs to Key A');

      final otherKeyStore = InMemorySecureKeyStore();
      final otherCrypto = EncryptionService.forTesting(keyStore: otherKeyStore);

      await expectLater(
        () => otherCrypto.decrypt(encrypted),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('Rejects truncated or malformed ciphertext with CryptoAuthenticationException', () async {
      await expectLater(
        () => crypto.decrypt('v2:${base64.encode([1, 2, 3])}'),
        throwsA(isA<CryptoAuthenticationException>()),
      );
      await expectLater(
        () => crypto.decrypt('not-valid-base64!!!'),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('lockMemoryKey zeroes/clears cached key and re-reads from SecureKeyStore when needed', () async {
      final encrypted = await crypto.encrypt('Test lock');
      expect(crypto.hasCachedKey, isTrue);

      crypto.lockMemoryKey();
      expect(crypto.hasCachedKey, isFalse);

      // Should still decrypt by loading securely from keyStore
      expect(await crypto.decrypt(encrypted), equals('Test lock'));
      expect(crypto.hasCachedKey, isTrue);
    });
  });

  group('Strict PBKDF2-HMAC-SHA256 Per-Note Password Hashing Tests', () {
    test('Hashes password with unique random salt and >= 100,000 iterations', () {
      const password = 'MySuperSecretPin!2026';
      final h1 = PasswordHasher.hashPassword(password);
      final h2 = PasswordHasher.hashPassword(password);

      expect(h1, isNot(equals(h2)));
      expect(h1, startsWith('pbkdf2\$100000\$'));
      expect(h1.contains(password), isFalse);

      expect(PasswordHasher.verifyPassword(password, h1), isTrue);
      expect(PasswordHasher.verifyPassword(password, h2), isTrue);
      expect(PasswordHasher.verifyPassword('wrong-password', h1), isFalse);
      expect(PasswordHasher.verifyPassword('', h1), isFalse);
      expect(PasswordHasher.verifyPassword(password, 'malformed'), isFalse);
    });
  });
}
