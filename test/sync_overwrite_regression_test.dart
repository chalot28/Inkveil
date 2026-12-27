import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/local_database_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePathProvider extends PathProviderPlatform {
  final String dir;
  _FakePathProvider(this.dir);

  @override
  Future<String?> getApplicationSupportPath() async => dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => dir;

  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Note copyWith & UTC regression tests', () {
    test('copyWith(clearDeletedAt: true) clears deletedAt', () {
      final now = DateTime.utc(2026, 12, 27, 13, 0, 0);
      final deleted = Note(
        id: 1,
        title: 'Test',
        content: '[]',
        createdAt: now,
        updatedAt: now,
        deletedAt: now,
      );

      // Without clearDeletedAt, existing value is kept
      expect(deleted.copyWith(deletedAt: null).deletedAt, isNotNull);

      // With clearDeletedAt: true, deletedAt is cleared to null
      final restored = deleted.copyWith(
        clearDeletedAt: true,
        updatedAt: now.add(const Duration(seconds: 5)),
      );
      expect(restored.deletedAt, isNull);
      expect(restored.updatedAt.isAfter(deleted.updatedAt), isTrue);
    });

    test('local vs UTC DateTime representing same instant match via isAtSameMomentAs', () {
      final utcTime = DateTime.utc(2026, 12, 27, 13, 0, 0, 123);
      final localTime = utcTime.toLocal();
      expect(localTime.isAtSameMomentAs(utcTime), isTrue);
    });
  });

  group('LocalDatabaseService persistence regression tests', () {
    late Directory tempDir;
    late LocalDatabaseService dbService;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tempDir = await Directory.systemTemp.createTemp('inkveil_sync_reg_');
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      dbService = LocalDatabaseService();
      await dbService.database;
    });

    setUp(() async {
      final db = await dbService.database;
      await db.delete('notes');
    });

    tearDownAll(() async {
      try {
        final db = await dbService.database;
        await db.close();
      } catch (_) {}
      try {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {
        // Windows may briefly retain a lock on the SQLite temp directory.
      }
    });

    test('upsertNote persists password_hash, is_pinned, is_vault, tags and UTC timestamps', () async {
      final created = DateTime(2026, 12, 27, 20, 0, 0, 123);
      final note = Note(
        id: 901,
        title: 'Vault Pin Note',
        content: '[{"insert":"hello\\n"}]',
        createdAt: created,
        updatedAt: created,
        passwordHash: 'pbkdf2\$test\$hash',
        isPinned: true,
        isVault: true,
        tags: ['work', 'secret'],
      );

      await dbService.upsertNote(note, isSynced: false);
      final loaded = await dbService.getNoteById(901);

      expect(loaded, isNotNull);
      expect(loaded!.passwordHash, 'pbkdf2\$test\$hash');
      expect(loaded.isPinned, isTrue);
      expect(loaded.isVault, isTrue);
      expect(loaded.tags, ['work', 'secret']);
      expect(loaded.createdAt.isUtc, isTrue);
      expect(loaded.updatedAt.isUtc, isTrue);
    });

    test('softDeleteNote and restoreNote both bump updated_at in UTC', () async {
      final initialTime = DateTime.utc(2020, 1, 1, 0, 0, 0);
      await dbService.upsertNote(
        Note(
          id: 902,
          title: 'Trash Test',
          content: '[{"insert":"body\\n"}]',
          createdAt: initialTime,
          updatedAt: initialTime,
        ),
        isSynced: true,
      );

      await dbService.softDeleteNote(902);
      final deleted = await dbService.getNoteById(902);
      expect(deleted, isNotNull);
      expect(deleted!.deletedAt, isNotNull);
      expect(deleted.deletedAt!.isUtc, isTrue);
      expect(deleted.updatedAt.isAfter(initialTime), isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 5));
      await dbService.restoreNote(902);
      final restored = await dbService.getNoteById(902);
      expect(restored, isNotNull);
      expect(restored!.deletedAt, isNull);
      expect(restored.updatedAt.isAfter(deleted.updatedAt), isTrue);
    });
  });
}
