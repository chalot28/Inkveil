import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/models/vault_item.dart';
import 'package:note/services/encryption_service.dart';
import 'package:note/services/vault_service.dart';
import 'package:note/services/sync_policy.dart';

class _InMemoryKeyStore implements SecureKeyStore {
  final Map<String, String> _data = {};
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
  @override
  Future<void> delete(String key) async => _data.remove(key);
}

void main() {
  group('Strict Vault Key Separation & Zero-Knowledge Tests', () {
    test('Vault key is strictly separate from normal Notes key (cross-decrypt MUST fail)', () async {
      final sharedStore = _InMemoryKeyStore();
      final notesCrypto = EncryptionService.forTesting(keyStore: sharedStore);
      final vaultCrypto = EncryptionService.forTesting(
        keyStore: sharedStore,
        storageKey: VaultService.vaultMasterKeyStorageKey,
      );

      const secret = 'Bank Master Password #999';
      final vaultCipher = await vaultCrypto.encrypt(secret);

      // Normal notes key MUST NOT be able to decrypt Vault ciphertext
      await expectLater(
        () => notesCrypto.decrypt(vaultCipher),
        throwsA(isA<CryptoAuthenticationException>()),
      );

      // Vault key decrypts cleanly
      expect(await vaultCrypto.decrypt(vaultCipher), equals(secret));

      // Both keys stored under distinct storage keys
      expect(await sharedStore.read(EncryptionService.masterKeyStorageKey), isNotNull);
      expect(await sharedStore.read(VaultService.vaultMasterKeyStorageKey), isNotNull);
      expect(
        await sharedStore.read(EncryptionService.masterKeyStorageKey),
        isNot(equals(await sharedStore.read(VaultService.vaultMasterKeyStorageKey))),
      );
    });

    test('Locked Vault strictly blocks ALL operations with VaultLockedException', () async {
      final vault = VaultService();
      vault.lock();
      expect(vault.isUnlocked, isFalse);

      final dummy = VaultItem(title: 't', username: 'u', password: 'p');

      await expectLater(() => vault.saveItem(dummy), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.updateItem(dummy), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.getItemDecrypted('id'), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.getAllItemsEncrypted(), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.deleteItem('id'), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.wipeVault(), throwsA(isA<VaultLockedException>()));
      expect(await vault.decryptTitle('v2:abc'), equals('***'));
    });

    test('lock() zeroes/clears Vault in-memory encryption key', () async {
      final store = _InMemoryKeyStore();
      final vaultCrypto = EncryptionService.forTesting(
        keyStore: store,
        storageKey: VaultService.vaultMasterKeyStorageKey,
      );
      await vaultCrypto.encrypt('secret');
      expect(vaultCrypto.hasCachedKey, isTrue);

      vaultCrypto.lockMemoryKey();
      expect(vaultCrypto.hasCachedKey, isFalse);
    });
  });

  group('Strict Local-Only Cloud Sync Policy Tests', () {
    test('Notes flagged isVault MUST NEVER be uploaded to cloud', () {
      final now = DateTime(2026, 12, 19);
      final normalNote = Note(
        id: 1,
        title: 'Normal Note',
        content: 'Hello',
        isVault: false,
        createdAt: now,
        updatedAt: now,
      );
      final vaultNote = Note(
        id: 2,
        title: 'Vault Note',
        content: 'Secret',
        isVault: true,
        createdAt: now,
        updatedAt: now,
      );

      expect(SyncPolicy.isNoteAllowedForCloudSync(normalNote), isTrue);
      expect(SyncPolicy.isNoteAllowedForCloudSync(vaultNote), isFalse);
    });
  });
}
