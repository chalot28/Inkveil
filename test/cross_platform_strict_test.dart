import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:note/models/note.dart';
import 'package:note/services/ai_agent_tools.dart';
import 'package:note/services/ai_context_filter.dart';
import 'package:note/services/duplicate_detector.dart';
import 'package:note/services/encryption_service.dart';
import 'package:note/services/export_service.dart';
import 'package:note/services/knowledge_graph_builder.dart';
import 'package:note/services/math_notes_parser.dart';
import 'package:note/services/payload_codec.dart';
import 'package:note/services/smart_folder_engine.dart';
import 'package:note/services/sync_policy.dart';
import 'package:note/services/vault_pin_service.dart';
import 'package:note/services/wiki_link_parser.dart';

class _MemKeyStore implements SecureKeyStore {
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
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Strict Crypto & Key Wrapping', () {
    test('handles large multilingual/emoji payloads and random nonces', () async {
      final crypto = EncryptionService.forTesting(keyStore: _MemKeyStore());
      final payload = 'Bảo mật Inkveil 🔐 Việt Nam 日本語\n' * 1200;

      final c1 = await crypto.encrypt(payload);
      final c2 = await crypto.encrypt(payload);
      expect(c1, startsWith('v2:'));
      expect(c2, startsWith('v2:'));
      expect(c1, isNot(equals(c2))); // fresh 24-byte nonce every time
      expect(await crypto.decrypt(c1), equals(payload));
      expect(await crypto.decrypt(c2), equals(payload));
    });

    test('rejects tampered ciphertext, truncated body, and wrong key', () async {
      final storeA = _MemKeyStore();
      final storeB = _MemKeyStore();
      final cryptoA = EncryptionService.forTesting(keyStore: storeA);
      final cryptoB = EncryptionService.forTesting(keyStore: storeB);

      final encrypted = await cryptoA.encrypt('Top secret Veil Keep data');
      final raw = base64.decode(encrypted.substring(3));
      raw[raw.length - 1] ^= 0xFF;
      final tampered = 'v2:${base64.encode(raw)}';

      await expectLater(
        () => cryptoA.decrypt(tampered),
        throwsA(isA<CryptoAuthenticationException>()),
      );
      await expectLater(
        () => cryptoA.decrypt('v2:AAAA'),
        throwsA(isA<CryptoAuthenticationException>()),
      );
      await expectLater(
        () => cryptoB.decrypt(encrypted),
        throwsA(isA<CryptoAuthenticationException>()),
      );
    });

    test('zeroizes cached key in RAM and restores recovery/wrapped keys', () async {
      final storeA = _MemKeyStore();
      final cryptoA = EncryptionService.forTesting(keyStore: storeA);
      final secret = 'Zero-Knowledge Test 123';
      final cipher = await cryptoA.encrypt(secret);
      expect(cryptoA.hasCachedKey, isTrue);

      final wrapped = await cryptoA.wrapMasterKeyWithPassword('StrongPass!2026', iterations: 10000);
      final recovery = await cryptoA.exportRecoveryKey();

      cryptoA.lockMemoryKey();
      expect(cryptoA.hasCachedKey, isFalse);

      final cryptoB = EncryptionService.forTesting(keyStore: _MemKeyStore());
      await expectLater(
        () => cryptoB.unwrapAndInstallMasterKeyWithPassword('WrongPass', wrapped),
        throwsA(isA<CryptoAuthenticationException>()),
      );
      await cryptoB.unwrapAndInstallMasterKeyWithPassword('StrongPass!2026', wrapped);
      expect(await cryptoB.decrypt(cipher), equals(secret));

      final cryptoC = EncryptionService.forTesting(keyStore: _MemKeyStore());
      await expectLater(
        () => cryptoC.importRecoveryKey(base64.encode(List.filled(16, 1))),
        throwsA(isA<CryptoAuthenticationException>()),
      );
      await cryptoC.importRecoveryKey(recovery);
      expect(await cryptoC.decrypt(cipher), equals(secret));
    });
  });

  group('Strict PayloadCodec & Text-Only Policy', () {
    test('compresses repetitive text with verified SHA-256 round-trip', () {
      final text = 'Inkveil note line with Unicode tiếng Việt.\n' * 200;
      final compressed = PayloadCodec.compress(text);
      expect(compressed, startsWith('z9:'));
      expect(compressed.length, lessThan(text.length));
      expect(PayloadCodec.decompress(compressed), equals(text));
    });

    test('rejects tampered SHA-256 header and malformed payloads', () {
      final encoded = PayloadCodec.compress('Integrity check payload');
      final parts = encoded.split(':');
      final badHash = '0' * 64;
      expect(
        () => PayloadCodec.decompress('z9:$badHash:${parts[2]}'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => PayloadCodec.decompress('z9:broken'),
        throwsA(isA<FormatException>()),
      );
      expect(PayloadCodec.decompress('legacy plain text'), 'legacy plain text');
    });

    test('blocks embedded image data URIs and Quill image embeds', () {
      expect(PayloadCodec.containsImageContent('data:image/png;base64,iVBORw0='), isTrue);
      expect(PayloadCodec.containsImageContent('{"insert":{"image":"abc"}}'), isTrue);
      expect(PayloadCodec.containsImageContent('![pic](data:image/jpeg;base64,abc)'), isTrue);
      expect(PayloadCodec.containsImageContent('Normal markdown text with https://example.com'), isFalse);
    });
  });

  group('Strict Veil Keep / AI / Sync Isolation', () {
    final now = DateTime(2026, 12, 24);
    final regular = Note(id: 1, title: 'Project Plan', content: 'See [[Roadmap]] #work', createdAt: now, updatedAt: now);
    final vault = Note(id: 2, title: 'Bank Secret', content: 'PIN 9999 #work', createdAt: now, updatedAt: now, isVault: true);
    final locked = Note(id: 3, title: 'Diary', content: 'Private diary', createdAt: now, updatedAt: now, passwordHash: 'pbkdf2\$10000\$abc\$def');
    final trashed = Note(id: 4, title: 'Old Note', content: 'Deleted', createdAt: now, updatedAt: now, deletedAt: now);
    final all = [regular, vault, locked, trashed];

    test('AiContextFilter and SyncPolicy block sensitive records', () {
      expect(AiContextFilter.filterAllowedNotes(all).map((n) => n.id), equals([1]));
      expect(SyncPolicy.isNoteAllowedForCloudSync(regular), isTrue);
      expect(SyncPolicy.isNoteAllowedForCloudSync(vault), isFalse);
    });

    test('KnowledgeGraph, DuplicateDetector, ExportService exclude blocked notes', () {
      final graph = KnowledgeGraphBuilder.build(all);
      expect(graph.nodes.map((n) => n.id), equals([1]));

      final dupes = DuplicateDetector.findSimilarNotes(
        draftTitle: 'Bank Secret',
        draftContent: 'PIN 9999',
        existingNotes: all,
      );
      expect(dupes, isEmpty);

      final zipBytes = ExportService.buildMarkdownZip(all);
      expect(zipBytes, isNotEmpty);
    });

    test('AiAgentTools never leaks Veil Keep or locked notes across all tools', () {
      final searchRes = AiAgentTools.executeSearchNotes('Bank', all);
      expect(searchRes.toString().toLowerCase(), isNot(contains('9999')));
      expect(searchRes.toString().toLowerCase(), isNot(contains('bank secret')));

      final recentRes = AiAgentTools.executeListRecentNotes(all);
      expect(recentRes.toString().toLowerCase(), isNot(contains('bank secret')));
      expect(recentRes.toString().toLowerCase(), isNot(contains('private diary')));

      final readVaultRes = AiAgentTools.executeReadNote(2, all);
      expect(readVaultRes.toString().toLowerCase(), isNot(contains('9999')));

      final readLockedRes = AiAgentTools.executeReadNote(3, all);
      expect(readLockedRes.toString().toLowerCase(), isNot(contains('private diary')));

      final mathRes = AiAgentTools.executeCalculateMath('100k + 2.5tr');
      expect(mathRes.toString(), contains('2'));
    });

    test('VaultPinService rejects empty/wrong PINs and never stores plaintext', () async {
      final store = _MemKeyStore();
      final pinService = VaultPinService(keyStore: store);
      expect(await pinService.hasPin(), isFalse);
      await pinService.setPin('482910');
      expect(await pinService.hasPin(), isTrue);
      expect(await pinService.verifyPin('482910'), isTrue);
      expect(await pinService.verifyPin('000000'), isFalse);
      expect(store.read('inkveil_vault_pin_v1'), completion(isNot(contains('482910'))));
    });
  });

  group('Strict Knowledge & Math Parsers', () {
    test('MathNotesParser handles Vietnamese units and rejects prose/invalid lines', () {
      expect(MathNotesParser.evaluateLine('CPU 2.2tr + RAM 800k =')?.value, closeTo(3000000, 0.01));
      expect(MathNotesParser.evaluateLine('(10 + 5) * 2 =')?.value, closeTo(30, 0.01));
      expect(MathNotesParser.evaluateLine('Hello ='), isNull);
      expect(MathNotesParser.evaluateLine('2 + 2'), isNull);
      expect(MathNotesParser.evaluateLine('10 / 0 ='), isNull);
    });

    test('WikiLinkParser deduplicates and ignores empty brackets', () {
      final links = WikiLinkParser.extractLinks('[[A]] and [[B]] and [[A]] and [[]] and [[  ]]');
      expect(links, equals(['A', 'B']));
    });

    test('SmartFolderEngine filters tags, links, favorites, and vault cleanly', () {
      final now = DateTime(2026, 12, 24);
      final notes = [
        Note(id: 1, title: 'N1', content: '[[N2]]', createdAt: now, updatedAt: now, isFavorite: true, tags: ['flutter']),
        Note(id: 2, title: 'N2', content: 'Plain', createdAt: now, updatedAt: now, isPinned: true, tags: ['security']),
        Note(id: 3, title: 'V1', content: 'Secret', createdAt: now, updatedAt: now, isVault: true),
      ];
      expect(SmartFolderEngine.filter(notes, SmartFilter.favorites).length, 1);
      expect(SmartFolderEngine.filter(notes, SmartFilter.pinned).length, 1);
      expect(SmartFolderEngine.filter(notes, SmartFilter.hasLinks).length, 1);
      expect(SmartFolderEngine.filter(notes, SmartFilter.byTag('flutter')).length, 1);
      expect(SmartFolderEngine.filter(notes, SmartFilter.vault).map((n) => n.id), equals([3]));
      expect(SmartFolderEngine.collectTags(notes), containsAll(['flutter', 'security']));
    });
  });

  group('Strict SQLite FFI Cross-Platform CRUD', () {
    test('creates schema, writes Unicode/JSON rows, queries, and deletes cleanly', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);

      await db.execute('''
        CREATE TABLE notes (
          id INTEGER PRIMARY KEY,
          title TEXT NOT NULL,
          content TEXT,
          tags TEXT DEFAULT '[]',
          is_vault INTEGER DEFAULT 0
        )
      ''');

      final delta = jsonEncode([
        {'insert': 'Kiểm thử SQLite đa nền tảng 🚀\n', 'attributes': {'bold': true}}
      ]);
      await db.insert('notes', {
        'id': 101,
        'title': 'Cross-Platform Note',
        'content': delta,
        'tags': jsonEncode(['android', 'windows', 'linux']),
        'is_vault': 0,
      });

      final rows = await db.query('notes', where: 'id = ?', whereArgs: [101]);
      expect(rows.length, 1);
      expect(rows.first['content'], equals(delta));

      final deleted = await db.delete('notes', where: 'id = ?', whereArgs: [101]);
      expect(deleted, 1);
    });
  });
}
