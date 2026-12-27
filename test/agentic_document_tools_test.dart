import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/imported_document.dart';
import 'package:note/services/ai_agent_tools.dart';

void main() {
  group('Agentic RAG Document Tools (list / search / read)', () {
    test('toolDefinitions exposes all 3 document agent tools', () {
      final names = AiAgentTools.toolDefinitions
          .map((t) => (t['function'] as Map<String, dynamic>)['name'])
          .toSet();
      expect(names, containsAll([
        'list_documents',
        'search_documents',
        'read_document_section',
      ]));
    });

    test('list_documents returns ready docs with accurate chunk counts', () {
      final now = DateTime.now();
      final docs = [
        ImportedDocument(
          id: 1,
          title: 'HopDong.pdf',
          filePath: '/tmp/1.pdf',
          fileType: 'pdf',
          fileSize: 2048,
          sha256: 's1',
          pageCount: 5,
          status: 'ready',
          createdAt: now,
        ),
        ImportedDocument(
          id: 2,
          title: 'Broken.pdf',
          filePath: '/tmp/2.pdf',
          fileType: 'pdf',
          fileSize: 100,
          sha256: 's2',
          pageCount: 0,
          status: 'error',
          createdAt: now,
        ),
      ];
      final chunks = const [
        DocumentChunk(docId: 1, pageOrSheet: 'Trang 1', content: 'A', chunkIndex: 0),
        DocumentChunk(docId: 1, pageOrSheet: 'Trang 2', content: 'B', chunkIndex: 1),
      ];

      final res = AiAgentTools.executeListDocuments(docs, chunks);
      expect(res['count'], 1);
      final list = res['documents'] as List;
      expect((list.first as Map)['title'], 'HopDong.pdf');
      expect((list.first as Map)['chunk_count'], 2);
    });

    test('search_documents searches across 20 docs with Vietnamese diacritic folding & doc_id filter', () {
      final now = DateTime.now();
      final docs = List.generate(
        20,
        (i) => ImportedDocument(
          id: i + 1,
          title: i == 14 ? 'BaoCaoBaoMat_2026.pdf' : 'TaiLieu_$i.txt',
          filePath: '/tmp/$i.txt',
          fileType: i == 14 ? 'pdf' : 'txt',
          fileSize: 512,
          sha256: 'sha_$i',
          pageCount: 3,
          status: 'ready',
          createdAt: now,
        ),
      );
      final chunks = List.generate(
        20,
        (i) => DocumentChunk(
          docId: i + 1,
          pageOrSheet: i == 14 ? 'Trang 7' : 'Phần 1',
          content: i == 14
              ? 'Hệ thống sử dụng chuẩn mã hóa XChaCha20-Poly1305 để bảo vệ dữ liệu người dùng.'
              : 'Nội dung mẫu số $i về kế hoạch vận hành thường ngày.',
          chunkIndex: 0,
        ),
      );

      // Unaccented query across all 20 docs
      final res = AiAgentTools.executeSearchDocuments(
        query: 'chuan ma hoa xchacha20',
        documents: docs,
        allChunks: chunks,
      );
      expect(res['count'], greaterThanOrEqualTo(1));
      final first = (res['results'] as List).first as Map<String, dynamic>;
      expect(first['doc_id'], 15);
      expect(first['citation'], 'BaoCaoBaoMat_2026.pdf · Trang 7');

      // Scoped to wrong doc_id -> 0 results
      final scopedMiss = AiAgentTools.executeSearchDocuments(
        query: 'xchacha20',
        documents: docs,
        allChunks: chunks,
        docId: 1,
      );
      expect(scopedMiss['count'], 0);
    });

    test('read_document_section paginates consecutive chunks cleanly', () {
      final now = DateTime.now();
      final docs = [
        ImportedDocument(
          id: 9,
          title: 'Spec.md',
          filePath: '/tmp/spec.md',
          fileType: 'md',
          fileSize: 1000,
          sha256: 's9',
          pageCount: 5,
          status: 'ready',
          createdAt: now,
        ),
      ];
      final chunks = List.generate(
        5,
        (i) => DocumentChunk(
          docId: 9,
          pageOrSheet: 'Mục ${i + 1}',
          content: 'Đoạn nội dung số $i',
          chunkIndex: i,
        ),
      );

      final page1 = AiAgentTools.executeReadDocumentSection(
        docId: 9,
        documents: docs,
        allChunks: chunks,
        startChunk: 1,
        count: 2,
      );
      expect(page1['returned_chunks'], 2);
      expect(page1['total_chunks'], 5);
      expect(page1['has_more'], isTrue);
      final sections = page1['sections'] as List;
      expect((sections[0] as Map)['chunk_index'], 1);
      expect((sections[1] as Map)['chunk_index'], 2);

      // Invalid doc_id returns clean error
      final err = AiAgentTools.executeReadDocumentSection(
        docId: 999,
        documents: docs,
        allChunks: chunks,
      );
      expect(err['error'], isNotNull);
    });
  });
}
