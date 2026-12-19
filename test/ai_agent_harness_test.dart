import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/ai_agent_tools.dart';
import 'package:note/services/encryption_service.dart';

void main() {
  final now = DateTime(2026, 12, 19, 9, 45);

  final normalNote = Note(
    id: 1,
    title: 'Build PC 2026',
    content: 'CPU Ryzen 5 5600G 2.2tr, RAM 16GB 800k',
    tags: ['pc'],
    createdAt: now,
    updatedAt: now,
  );

  final vaultNote = Note(
    id: 2,
    title: 'Ví Crypto Seed',
    content: 'Ryzen 5600G seed phrase bí mật',
    isVault: true,
    createdAt: now,
    updatedAt: now,
  );

  final lockedNote = Note(
    id: 3,
    title: 'PIN Ngân hàng',
    content: '999999 PC bank',
    passwordHash: PasswordHasher.hashPassword('1234'),
    createdAt: now,
    updatedAt: now,
  );

  final trashedNote = Note(
    id: 4,
    title: 'Note đã xóa',
    content: 'PC cũ',
    deletedAt: now,
    createdAt: now,
    updatedAt: now,
  );

  group('AiAgentTools Strict Zero-Knowledge Isolation Tests', () {
    final allNotes = [normalNote, vaultNote, lockedNote, trashedNote];

    test('search_notes MUST never return vault, locked, or trashed notes', () {
      final result = AiAgentTools.executeSearchNotes('PC', allNotes);
      final results = result['results'] as List<dynamic>;
      expect(results.length, equals(1));
      expect(results.first['id'], equals(1));
    });

    test('read_note MUST strictly deny access to vault, locked, and trashed notes', () {
      final vaultRes = AiAgentTools.executeReadNote(2, allNotes);
      expect(vaultRes['error'], isNotNull);
      expect(vaultRes.containsKey('content'), isFalse);

      final lockedRes = AiAgentTools.executeReadNote(3, allNotes);
      expect(lockedRes['error'], isNotNull);
      expect(lockedRes.containsKey('content'), isFalse);

      final trashedRes = AiAgentTools.executeReadNote(4, allNotes);
      expect(trashedRes['error'], isNotNull);
      expect(trashedRes.containsKey('content'), isFalse);

      final okRes = AiAgentTools.executeReadNote(1, allNotes);
      expect(okRes['error'], isNull);
      expect(okRes['content'], contains('Ryzen 5 5600G'));
    });

    test('list_recent_notes excludes vault, locked, and trashed notes', () {
      final result = AiAgentTools.executeListRecentNotes(allNotes, limit: 10);
      final notes = result['notes'] as List<dynamic>;
      expect(notes.length, equals(1));
      expect(notes.first['id'], equals(1));
    });

    test('calculate_math accurately evaluates Vietnamese currency units', () {
      final res = AiAgentTools.executeCalculateMath('2.2tr + 800k + 1.5tr');
      expect(res['result'], equals('4.5tr'));
    });
  });
}
