import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/imported_document.dart';
import 'package:note/models/note.dart';
import 'package:note/services/embedding_service.dart';
import 'package:note/services/rag_index_service.dart';

Note _makeNote({
  required int id,
  required String title,
  required String content,
  List<String> tags = const [],
  bool isVault = false,
  String? password,
}) {
  final now = DateTime.now();
  return Note(
    id: id,
    title: title,
    content: content,
    tags: tags,
    isVault: isVault,
    password: password,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  group('EmbeddingService', () {
    test('Float32List BLOB encode/decode round-trip is accurate and compact', () {
      final original = Float32List.fromList([0.125, -0.5, 0.75, 1.0, 0.0]);
      final bytes = EmbeddingService.encodeVector(original);
      expect(bytes.lengthInBytes, original.length * 4);

      final decoded = EmbeddingService.decodeVector(bytes);
      expect(decoded.length, original.length);
      for (var i = 0; i < original.length; i++) {
        expect(decoded[i], closeTo(original[i], 1e-6));
      }
    });

    test('cosineSimilarity handles identical, orthogonal, opposite, and invalid', () {
      final a = Float32List.fromList([1, 0, 0]);
      final b = Float32List.fromList([0, 1, 0]);
      final c = Float32List.fromList([-1, 0, 0]);
      final d = Float32List.fromList([1, 0]);

      expect(EmbeddingService.cosineSimilarity(a, a), closeTo(1.0, 1e-6));
      expect(EmbeddingService.cosineSimilarity(a, b), closeTo(0.0, 1e-6));
      expect(EmbeddingService.cosineSimilarity(a, c), closeTo(-1.0, 1e-6));
      expect(EmbeddingService.cosineSimilarity(a, d), equals(0.0));
    });

    test('computeContentHash is deterministic and changes on content edit', () {
      final h1 = EmbeddingService.computeContentHash('Hello Inkveil');
      final h2 = EmbeddingService.computeContentHash('Hello Inkveil');
      final h3 = EmbeddingService.computeContentHash('Hello Inkveil!');
      expect(h1, equals(h2));
      expect(h1, isNot(equals(h3)));
    });
  });

  group('Hybrid RAG Search (BM25 + Semantic RRF)', () {
    final indexer = RagIndexService();

    setUp(() {
      indexer.clear();
    });

    test('Semantic vector rescues conceptual query with zero keyword overlap', () async {
      final notes = [
        _makeNote(
          id: 1,
          title: 'Sự cố thiết bị',
          content: 'Laptop bị đơ sau khi cập nhật driver đồ họa.',
        ),
        _makeNote(
          id: 2,
          title: 'Thực đơn bữa tối',
          content: 'Nấu canh chua cá lóc và thịt kho trứng.',
        ),
      ];

      // Query "máy tính chậm" has zero keyword overlap with note 1,
      // but its vector points in the exact same semantic direction as note 1.
      final queryVec = EmbeddingService.normalizeVector([0.98, 0.2, 0.0]);
      final cached = {
        'note:1:0': ChunkEmbeddingRecord(
          sourceType: 'note',
          sourceId: 1,
          chunkIndex: 0,
          contentHash: 'h1',
          vector: EmbeddingService.normalizeVector([0.99, 0.14, 0.0]),
          model: EmbeddingService.defaultModel,
          updatedAt: DateTime.now(),
        ),
        'note:2:0': ChunkEmbeddingRecord(
          sourceType: 'note',
          sourceId: 2,
          chunkIndex: 0,
          contentHash: 'h2',
          vector: EmbeddingService.normalizeVector([0.0, 0.1, 0.99]),
          model: EmbeddingService.defaultModel,
          updatedAt: DateTime.now(),
        ),
      };

      final hits = await indexer.hybridSearch(
        rawNotes: notes,
        query: 'máy tính chậm',
        queryEmbedding: queryVec,
        cachedEmbeddings: cached,
      );

      expect(hits, isNotEmpty);
      expect(hits.first.sourceType, 'note');
      expect(hits.first.sourceId, 1);
      expect(hits.first.retrievalMode, 'hybrid');
      expect(hits.first.semanticScore, greaterThan(0.95));
    });

    test('Strictly excludes Vault & locked notes even with stale cached embeddings', () async {
      final notes = [
        _makeNote(
          id: 10,
          title: 'Mật khẩu Vault',
          content: 'Mã PIN ngân hàng cực kỳ bí mật.',
          isVault: true,
        ),
        _makeNote(
          id: 11,
          title: 'Ghi chú khóa',
          content: 'Tài liệu nội bộ khóa mật khẩu.',
          password: 'secret_hash',
        ),
        _makeNote(
          id: 12,
          title: 'Ghi chú thường',
          content: 'Kế hoạch du lịch Đà Lạt tháng sau.',
        ),
      ];

      final queryVec = EmbeddingService.normalizeVector([1.0, 0.0, 0.0]);
      final staleCached = {
        'note:10:0': ChunkEmbeddingRecord(
          sourceType: 'note',
          sourceId: 10,
          chunkIndex: 0,
          contentHash: 'v1',
          vector: EmbeddingService.normalizeVector([1.0, 0.0, 0.0]),
          model: EmbeddingService.defaultModel,
          updatedAt: DateTime.now(),
        ),
        'note:11:0': ChunkEmbeddingRecord(
          sourceType: 'note',
          sourceId: 11,
          chunkIndex: 0,
          contentHash: 'v2',
          vector: EmbeddingService.normalizeVector([1.0, 0.0, 0.0]),
          model: EmbeddingService.defaultModel,
          updatedAt: DateTime.now(),
        ),
      };

      final hits = await indexer.hybridSearch(
        rawNotes: notes,
        query: 'bí mật ngân hàng',
        queryEmbedding: queryVec,
        cachedEmbeddings: staleCached,
      );

      expect(hits.where((h) => h.sourceId == 10 || h.sourceId == 11), isEmpty);
      expect(indexer.extractIndexableNoteChunks(notes).map((c) => c.sourceId), [12]);
    });

    test('Merges Note hits and ImportedDocument hits with page citations', () async {
      final notes = [
        _makeNote(
          id: 1,
          title: 'Ghi chú họp quý 3',
          content: 'Doanh thu quý 3 tăng trưởng 22% nhờ kênh online.',
        ),
      ];
      final docs = [
        ImportedDocument(
          id: 50,
          title: 'BaoCaoTaiChinh_Q3.pdf',
          filePath: '/tmp/BaoCaoTaiChinh_Q3.pdf',
          fileType: 'pdf',
          fileSize: 102400,
          sha256: 'abc123',
          pageCount: 12,
          status: 'ready',
          createdAt: DateTime.now(),
        ),
      ];
      final docChunks = [
        const DocumentChunk(
          id: 1,
          docId: 50,
          pageOrSheet: 'Trang 4',
          heading: 'Tổng quan doanh thu',
          content: 'Tổng doanh thu quý 3 đạt 14,5 tỷ đồng, vượt chỉ tiêu 18%.',
          chunkIndex: 0,
        ),
      ];

      final hits = await indexer.hybridSearch(
        rawNotes: notes,
        documents: docs,
        documentChunks: docChunks,
        query: 'doanh thu quy 3',
      );

      expect(hits.length, 2);
      final docHit = hits.firstWhere((h) => h.sourceType == 'doc');
      expect(docHit.citationLabel, 'BaoCaoTaiChinh_Q3.pdf · Trang 4');
      expect(docHit.fileType, 'pdf');
    });

    test('Stress test: 1000 notes + 1000 vectors in Isolate runs fast and accurate', () async {
      final notes = List<Note>.generate(
        1000,
        (i) => _makeNote(
          id: i + 1,
          title: i == 777 ? 'Kiến trúc hệ thống Inkveil' : 'Ghi chú số $i',
          content: i == 777
              ? 'Đoạn đầu giới thiệu.\n\nCơ chế mã hóa Zero-Knowledge bảo vệ toàn bộ dữ liệu người dùng.'
              : 'Nội dung ghi chú mẫu số $i về công việc hàng ngày và lịch trình tuần này.',
        ),
      );

      final cached = <String, ChunkEmbeddingRecord>{};
      for (var i = 0; i < 1000; i++) {
        final raw = List<double>.filled(64, 0.01);
        if (i == 777) {
          raw[0] = 1.0;
          raw[1] = 0.8;
        } else {
          raw[(i % 60) + 2] = 1.0;
        }
        cached['note:${i + 1}:0'] = ChunkEmbeddingRecord(
          sourceType: 'note',
          sourceId: i + 1,
          chunkIndex: 0,
          contentHash: 'hash_$i',
          vector: EmbeddingService.normalizeVector(raw),
          model: EmbeddingService.defaultModel,
          updatedAt: DateTime.now(),
        );
      }

      final qRaw = List<double>.filled(64, 0.01);
      qRaw[0] = 1.0;
      qRaw[1] = 0.8;
      final queryVec = EmbeddingService.normalizeVector(qRaw);

      final sw = Stopwatch()..start();
      final hits = await indexer.hybridSearch(
        rawNotes: notes,
        query: 'zero knowledge bao ve du lieu',
        queryEmbedding: queryVec,
        cachedEmbeddings: cached,
        limit: 5,
      );
      sw.stop();

      expect(hits, isNotEmpty);
      expect(hits.first.sourceId, 778);
      expect(hits.first.retrievalMode, 'hybrid');
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
