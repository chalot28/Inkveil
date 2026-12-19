import 'package:diff_match_patch/diff_match_patch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/duplicate_detector.dart';
import 'package:note/services/knowledge_graph_builder.dart';
import 'package:note/services/encryption_service.dart';

void main() {
  final now = DateTime(2026, 12, 18, 10, 0);

  group('KnowledgeGraphBuilder Security & Edge Tests', () {
    test('Builds nodes & edges from [[wiki links]] and shared #tags while strictly excluding Vault/Locked notes', () {
      final n1 = Note(
        id: 1,
        title: 'Build PC 2026',
        content: 'Xem thêm [[Kịch bản]]',
        tags: ['pc'],
        createdAt: now,
        updatedAt: now,
      );
      final n2 = Note(
        id: 2,
        title: 'Kịch bản',
        content: 'Nội dung thuyết trình',
        tags: ['work'],
        createdAt: now,
        updatedAt: now,
      );
      final n3 = Note(
        id: 3,
        title: 'Màn hình PC',
        content: '27 inch 144Hz',
        tags: ['pc'],
        createdAt: now,
        updatedAt: now,
      );
      final vaultNote = Note(
        id: 4,
        title: 'Ví Crypto',
        content: 'Liên kết [[Build PC 2026]]',
        tags: ['pc'],
        isVault: true,
        createdAt: now,
        updatedAt: now,
      );
      final lockedNote = Note(
        id: 5,
        title: 'PIN Ngân hàng',
        content: 'Liên kết [[Kịch bản]]',
        passwordHash: PasswordHasher.hashPassword('1234'),
        createdAt: now,
        updatedAt: now,
      );

      final graphData = KnowledgeGraphBuilder.build([n1, n2, n3, vaultNote, lockedNote]);

      // Vault & Locked notes MUST be excluded
      expect(graphData.nodes.map((n) => n.id), containsAll([1, 2, 3]));
      expect(graphData.nodes.map((n) => n.id), isNot(contains(4)));
      expect(graphData.nodes.map((n) => n.id), isNot(contains(5)));

      // Should have edge (1 -> 2) from [[Kịch bản]] and (1 <-> 3) from shared #pc tag
      expect(
        graphData.edges.any((e) => e.fromId == 1 && e.toId == 2 && e.kind == GraphEdgeKind.wikiLink),
        isTrue,
      );
      expect(
        graphData.edges.any((e) =>
            ((e.fromId == 1 && e.toId == 3) || (e.fromId == 3 && e.toId == 1)) &&
            e.kind == GraphEdgeKind.sharedTag),
        isTrue,
      );
    });
  });

  group('DuplicateDetector Tests', () {
    test('Detects similar non-vault notes and ignores self or vault/locked notes', () {
      final existing1 = Note(
        id: 10,
        title: 'Cấu hình build PC Ryzen 5600G',
        content: 'CPU AMD Ryzen 5 5600G, RAM 16GB DDR4, Main B550M',
        createdAt: now,
        updatedAt: now,
      );
      final existing2 = Note(
        id: 11,
        title: 'Công thức nấu phở bò',
        content: 'Xương bò, hồi quế, gừng nướng, bánh phở',
        createdAt: now,
        updatedAt: now,
      );
      final vaultSecret = Note(
        id: 12,
        title: 'Cấu hình build PC Ryzen 5600G bí mật',
        content: 'CPU AMD Ryzen 5 5600G, RAM 16GB DDR4, Main B550M',
        isVault: true,
        createdAt: now,
        updatedAt: now,
      );

      final matches = DuplicateDetector.findSimilarNotes(
        draftTitle: 'Build PC Ryzen 5600G',
        draftContent: 'AMD Ryzen 5 5600G RAM 16GB B550M',
        existingNotes: [existing1, existing2, vaultSecret],
        excludeNoteId: 99,
      );

      expect(matches.length, equals(1));
      expect(matches.first.note.id, equals(10));
      expect(matches.first.similarity, greaterThanOrEqualTo(0.4));
    });
  });

  group('Time Machine Diff (diff_match_patch) Tests', () {
    test('Computes accurate insert/delete diffs using diff_match_patch', () {
      final dmp = DiffMatchPatch();
      const oldText = 'CPU Ryzen 5600G';
      const newText = 'CPU Ryzen 5700X';
      final diffs = dmp.diff(oldText, newText);
      dmp.diffCleanupSemantic(diffs);

      expect(diffs.any((d) => d.operation == DIFF_DELETE), isTrue);
      expect(diffs.any((d) => d.operation == DIFF_INSERT), isTrue);
      final reconstructedOld = diffs.where((d) => d.operation != DIFF_INSERT).map((d) => d.text).join();
      final reconstructedNew = diffs.where((d) => d.operation != DIFF_DELETE).map((d) => d.text).join();
      expect(reconstructedOld, equals(oldText));
      expect(reconstructedNew, equals(newText));
    });
  });
}
