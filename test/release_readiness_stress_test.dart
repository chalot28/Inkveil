import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/live_index_models.dart';
import 'package:note/models/note.dart';
import 'package:note/models/note_revision.dart';
import 'package:note/models/note_template.dart';
import 'package:note/models/user.dart';
import 'package:note/models/vault_item.dart';
import 'package:note/services/encryption_service.dart';
import 'package:note/services/export_service.dart';
import 'package:note/services/math_notes_parser.dart';
import 'package:note/services/vault_service.dart';
import 'package:note/services/wiki_link_parser.dart';
import 'package:note/theme/m3e_tokens.dart';
import 'package:note/widgets/m3e_loading_indicator.dart';

class _MemStore implements SecureKeyStore {
  final Map<String, String> _map = {};

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async {
    _map[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _map.remove(key);
  }
}

void main() {
  group('Model Serialization & Corrupt-Data Resilience', () {
    test('NoteRevision handles round-trip and bad date strings safely', () {
      final now = DateTime(2026, 12, 24, 19, 0);
      final rev = NoteRevision(
        id: 7,
        noteId: 42,
        title: 'Rev 1',
        content: 'Body',
        label: 'Autosave',
        savedAt: now,
      );
      final parsed = NoteRevision.fromJson(rev.toJson());
      expect(parsed.id, 7);
      expect(parsed.noteId, 42);
      expect(parsed.title, 'Rev 1');
      expect(parsed.savedAt, now);

      final fallback = NoteRevision.fromJson({
        'note_id': 1,
        'saved_at': 'not-a-date',
      });
      expect(fallback.title, '');
      expect(fallback.label, 'Đã lưu');
    });

    test('VaultItem generates unique UUIDs, round-trips, and copyWith works', () {
      final a = VaultItem(title: 't1', username: 'u1', password: 'p1');
      final b = VaultItem(title: 't1', username: 'u1', password: 'p1');
      expect(a.id, isNot(equals(b.id)));

      final decoded = VaultItem.fromJson(a.toJson());
      expect(decoded.id, a.id);
      expect(decoded.notes, '');

      final edited = a.copyWith(notes: 'updated note');
      expect(edited.id, a.id);
      expect(edited.notes, 'updated note');
    });

    test('User round-trips cleanly with nullable email', () {
      final u1 = User(id: 'u-1', username: 'inkveil_user', email: 'a@b.com');
      expect(User.fromJson(u1.toJson()).email, 'a@b.com');

      final u2 = User(id: 'u-2', username: 'offline_user');
      expect(User.fromJson(u2.toJson()).email, isNull);
    });

    test('NoteTemplate presets all have non-empty required fields', () {
      expect(NoteTemplate.presets, isNotEmpty);
      for (final t in NoteTemplate.presets) {
        expect(t.id, isNotEmpty);
        expect(t.name, isNotEmpty);
        expect(t.defaultTitle, isNotEmpty);
        expect(t.content, isNotEmpty);
      }
    });

    test('IndexBox.fromPersistedJson handles empty/corrupted maps safely', () {
      final box = IndexBox.fromPersistedJson({});
      expect(box.id, 0);
      expect(box.label, 'Mục chưa đặt tên');
      expect(box.tags, isEmpty);
      expect(box.todos, isEmpty);
      expect(box.state, IndexBoxState.clean);

      final compact = box.toCompactMetadata();
      expect(compact.containsKey('tags'), isFalse);
      expect(compact.containsKey('todoCount'), isFalse);

      final full = IndexBox(
        id: 3,
        startOffset: 0,
        endOffset: 100,
        wordCount: 25,
        contentHash: 'abc',
        rawText: 'raw',
        label: 'Planning',
        gist: 'Tasks for Q1',
        tags: ['plan'],
        todos: ['Ship v1.4'],
        isAiIndexed: true,
      );
      final restored = IndexBox.fromPersistedJson(full.toPersistedJson());
      expect(restored.label, 'Planning');
      expect(restored.tags, equals(['plan']));
      expect(restored.todos, equals(['Ship v1.4']));
      expect(restored.isAiIndexed, isTrue);
      expect(full.toCompactMetadata()['todoCount'], 1);
    });
  });

  group('Veil Keep Fail-Closed Contract', () {
    test('every sensitive operation throws VaultLockedException when locked', () async {
      final vault = VaultService();
      vault.lock();
      expect(vault.isUnlocked, isFalse);

      final item = VaultItem(title: 'Bank', username: 'u', password: 'p');
      await expectLater(() => vault.saveItem(item), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.getAllItemsEncrypted(), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.getItemDecrypted('x'), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.deleteItem('x'), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.updateItem(item), throwsA(isA<VaultLockedException>()));
      await expectLater(() => vault.wipeVault(), throwsA(isA<VaultLockedException>()));
      expect(await vault.decryptTitle('v2:ciphertext'), equals('***'));

      // Empty key must keep it locked
      vault.setEncryptionKey('');
      expect(vault.isUnlocked, isFalse);
    });
  });

  group('Export ZIP Deep Integrity & Zero-Leakage Check', () {
    test('exports only permitted notes with valid YAML frontmatter & safe filenames', () {
      final now = DateTime(2026, 12, 24);
      final notes = [
        Note(
          id: 1,
          title: 'Q4/Plan: 2026* <Draft>?|"Yes"\\Ok',
          content: jsonEncode([
            {'insert': 'Hello Inkveil\n', 'attributes': {'bold': true}},
            {'insert': 'Line 2\n'},
          ]),
          createdAt: now,
          updatedAt: now,
          tags: ['work', 'plan'],
        ),
        Note(id: 2, title: 'Veil Keep Secret', content: 'SECRET_TOKEN_999', createdAt: now, updatedAt: now, isVault: true),
        Note(id: 3, title: 'Locked Diary', content: 'LOCKED_BODY_888', createdAt: now, updatedAt: now, passwordHash: 'pbkdf2\$10000\$a\$b'),
        Note(id: 4, title: 'Deleted Note', content: 'TRASHED_777', createdAt: now, updatedAt: now, deletedAt: now),
      ];

      final bytes = ExportService.buildMarkdownZip(notes);
      final archive = ZipDecoder().decodeBytes(bytes);

      expect(archive.files.length, 1);
      final file = archive.files.first;
      expect(file.name, endsWith('.md'));
      expect(file.name.contains(':'), isFalse);
      expect(file.name.contains('*'), isFalse);
      expect(file.name.contains('?'), isFalse);

      final content = utf8.decode(file.content as List<int>);
      expect(content, startsWith('---'));
      expect(content, contains('Hello Inkveil'));
      expect(content, isNot(contains('SECRET_TOKEN_999')));
      expect(content, isNot(contains('LOCKED_BODY_888')));
      expect(content, isNot(contains('TRASHED_777')));
    });

    test('extractReadableContent handles malformed JSON gracefully', () {
      expect(ExportService.extractReadableContent(''), '');
      expect(ExportService.extractReadableContent('{bad json'), '{bad json');
      expect(ExportService.extractReadableContent('[{"insert": 123}]'), '');
    });
  });

  group('Crypto Concurrency & PasswordHasher Stress', () {
    test('20 concurrent encrypt/decrypt operations preserve data with unique nonces', () async {
      final service = EncryptionService.forTesting(keyStore: _MemStore());
      final inputs = List.generate(20, (i) => 'Concurrent payload #$i — Tiếng Việt 🔐');
      final ciphers = await Future.wait(inputs.map(service.encrypt));
      expect(ciphers.toSet().length, 20);
      final plains = await Future.wait(ciphers.map(service.decrypt));
      expect(plains, equals(inputs));
    });

    test('PasswordHasher rejects malformed hashes and produces unique salts', () {
      final h1 = PasswordHasher.hashPassword('MySecretPass', iterations: 10000);
      final h2 = PasswordHasher.hashPassword('MySecretPass', iterations: 10000);
      expect(h1, isNot(equals(h2)));
      expect(PasswordHasher.verifyPassword('MySecretPass', h1), isTrue);
      expect(PasswordHasher.verifyPassword('WrongPass', h1), isFalse);
      expect(PasswordHasher.verifyPassword('', h1), isFalse);
      expect(PasswordHasher.verifyPassword('MySecretPass', ''), isFalse);
      expect(PasswordHasher.verifyPassword('MySecretPass', 'sha256\$10000\$aa\$bb'), isFalse);
      expect(PasswordHasher.verifyPassword('MySecretPass', 'pbkdf2\$999\$aa\$bb'), isFalse);
      expect(PasswordHasher.verifyPassword('MySecretPass', 'pbkdf2\$10000\$!!!bad!!!\$bb'), isFalse);
      expect(PasswordHasher.verifyPassword('MySecretPass', 'pbkdf2\$notanumber\$aa\$bb'), isFalse);
    });
  });

  group('Parser Fuzzing (Never Crash on Weird Input)', () {
    test('MathNotesParser never throws on malformed or extreme expressions', () {
      const weirdInputs = [
        '',
        '=',
        '===',
        '(((()))) =',
        '++++ =',
        '--- =',
        '*/ =',
        '(2 + 3 =',
        '2 + 3) =',
        '99999999999999999999 + 1 =',
        '1,5tr + 0.5tr =',
        '-10 + 20 =',
        '10 / 0 =',
        'a + b =',
        'CPU 3,2tr + GPU 10tr - Voucher 500k =',
      ];
      for (final input in weirdInputs) {
        final _ = MathNotesParser.evaluateLine(input);
      }
      expect(MathNotesParser.evaluateLine('-10 + 20 =')?.value, closeTo(10, 0.01));
      expect(MathNotesParser.evaluateLine('1,5tr + 0.5tr =')?.value, closeTo(2000000, 0.01));
    });

    test('WikiLinkParser handles backlinks case-insensitively and ignores self-links', () {
      final now = DateTime(2026, 12, 24);
      final target = Note(id: 1, title: 'Roadmap', content: 'Self [[Roadmap]]', createdAt: now, updatedAt: now);
      final other = Note(id: 2, title: 'Meeting', content: 'Check [[roadmap]] later', createdAt: now, updatedAt: now);
      final backlinks = WikiLinkParser.findBacklinks(targetNote: target, allNotes: [target, other]);
      expect(backlinks.map((n) => n.id), equals([2]));
    });
  });

  group('Widget & Theme Smoke Tests', () {
    testWidgets('M3ETokens dark/light themes and loading indicator render without errors', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(scaffoldBackgroundColor: M3ETokens.surfaceLight),
          darkTheme: ThemeData.dark().copyWith(scaffoldBackgroundColor: M3ETokens.surfaceDarkOled),
          home: const Scaffold(
            body: Center(child: M3ELoadingIndicator()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(M3ELoadingIndicator), findsOneWidget);
    });
  });
}
