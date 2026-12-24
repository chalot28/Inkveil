import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:note/models/note.dart';
import 'package:note/services/encryption_service.dart';

class _InMemoryKeyStore implements SecureKeyStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}

void main() {
  setUpAll(() {
    // Initialize FFI
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Encryption Integration Test', () {
    test('EncryptionService encrypts and decrypts correctly', () async {
      final service = EncryptionService.forTesting(keyStore: _InMemoryKeyStore());
      final original = 'Nội dung bí mật cần mã hóa';

      final encrypted = await service.encrypt(original);

      expect(encrypted, isNot(equals(original)));
      expect(encrypted, startsWith('v2:'));
      expect(encrypted, isNotEmpty);

      final decrypted = await service.decrypt(encrypted);

      expect(decrypted, equals(original));
    });

    // test('LocalDatabaseService stores encrypted_content', () async {
    //   final dbService = LocalDatabaseService();
    //   final note = Note(
    //     title: 'Test Note',
    //     content: 'Plain Content',
    //     encryptedContent: 'EncryptedStringFromServer',
    //     createdAt: DateTime.now(),
    //     updatedAt: DateTime.now(),
    //   );
      
    //   final json = note.toJson();
    //   expect(json['encrypted_content'], equals('EncryptedStringFromServer'));
      
    //   final parsed = Note.fromJson(json);
    //   expect(parsed.encryptedContent, equals('EncryptedStringFromServer'));
    // });
    
    test('Note model handles encrypted_content correctly', () {
      final note = Note(
        title: 'Test Note',
        content: 'Plain Content',
        encryptedContent: 'EncryptedStringFromServer',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      
      final json = note.toJson();
      expect(json['encrypted_content'], equals('EncryptedStringFromServer'));
      
      final parsed = Note.fromJson(json);
      expect(parsed.encryptedContent, equals('EncryptedStringFromServer'));
    });

    test('EncryptionService handles empty strings', () async {
      final service = EncryptionService.forTesting(keyStore: _InMemoryKeyStore());
      expect(await service.encrypt(''), equals(''));
      expect(await service.decrypt(''), equals(''));
    });
  });
}
