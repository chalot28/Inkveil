import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/encryption_service.dart';
import 'package:note/services/vault_pin_service.dart';

class _InMemoryKeyStore implements SecureKeyStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

void main() {
  group('VaultPinService', () {
    late _InMemoryKeyStore store;
    late VaultPinService service;

    setUp(() {
      store = _InMemoryKeyStore();
      service = VaultPinService(keyStore: store);
    });

    test('initially has no PIN', () async {
      expect(await service.hasPin(), isFalse);
      expect(await service.verifyPin('123456'), isFalse);
    });

    test('sets and verifies salted PBKDF2 PIN without storing plaintext', () async {
      await service.setPin('482910');
      expect(await service.hasPin(), isTrue);
      expect(await service.verifyPin('482910'), isTrue);
      expect(await service.verifyPin('000000'), isFalse);
      expect(await service.verifyPin('48291'), isFalse);
      final raw = await store.read('inkveil_vault_pin_v1');
      expect(raw, isNotNull);
      expect(raw!.contains('482910'), isFalse);
      expect(raw.startsWith('v1:'), isTrue);
    });

    test('rejects invalid PIN format', () async {
      expect(() => service.setPin('12'), throwsArgumentError);
      expect(() => service.setPin('abcdef'), throwsArgumentError);
    });

    test('clears PIN cleanly', () async {
      await service.setPin('123456');
      await service.clearPin();
      expect(await service.hasPin(), isFalse);
      expect(await service.verifyPin('123456'), isFalse);
    });
  });
}
