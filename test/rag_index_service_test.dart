import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/rag_index_service.dart';

Note _note({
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
  group('RagIndexService', () {
    final indexer = RagIndexService();

    setUp(() {
      indexer.clear();
    });

    test('Vietnamese diacritic folding matches unaccented query', () {
      final notes = [
        _note(
          id: 1,
          title: 'Cấu hình PC gaming',
          content: 'CPU Ryzen 7 7800X3D, RAM 32GB DDR5, GPU RTX 4070 Super.',
        ),
        _note(
          id: 2,
          title: 'Danh sách đi chợ',
          content: 'Mua rau, thịt gà, trứng và sữa tươi.',
        ),
      ];

      final hits = indexer.search(notes, 'cau hinh pc la gi');
      expect(hits, isNotEmpty);
      expect(hits.first.note.id, 1);
      expect(hits.first.normalizedScore, closeTo(1.0, 0.001));
    });

    test('Title match ranks higher than body-only match', () {
      final notes = [
        _note(
          id: 1,
          title: 'Nhật ký cuối tuần',
          content: 'Hôm nay đọc một bài về flutter và làm giao diện.',
        ),
        _note(
          id: 2,
          title: 'Mẹo tối ưu Flutter',
          content: 'Dùng const widget và tránh rebuild toàn màn hình.',
          tags: ['flutter', 'mobile'],
        ),
      ];

      final hits = indexer.search(notes, 'flutter');
      expect(hits.length, 2);
      expect(hits.first.note.id, 2);
      expect(hits.first.score, greaterThan(hits.last.score));
    });

    test('Strictly excludes Vault and locked notes from index', () {
      final notes = [
        _note(
          id: 1,
          title: 'Mật khẩu ngân hàng',
          content: 'PIN bi mat 123456',
          isVault: true,
        ),
        _note(
          id: 2,
          title: 'Nhật ký khóa',
          content: 'Bi mat rieng tu',
          password: 'hashed_password',
        ),
        _note(
          id: 3,
          title: 'Ghi chú công khai',
          content: 'Thông tin về dự án bí mật',
        ),
      ];

      final hits = indexer.search(notes, 'bi mat');
      expect(indexer.indexedNoteCount, 1);
      expect(hits.map((h) => h.note.id).toList(), [3]);
    });

    test('Builds focused snippet and chunks for long note', () {
      final longNote = _note(
        id: 10,
        title: 'Kế hoạch học tập',
        content: [
          'Đoạn mở đầu về mục tiêu năm nay và thói quen đọc sách mỗi ngày.',
          'Phần tiếng Anh: tập trung luyện nghe IELTS mỗi sáng 45 phút và ôn từ vựng.',
          'Phần lập trình: thực hành thuật toán, hệ thống phân tán và bảo mật ứng dụng.',
        ].join('\n\n'),
      );

      final hits = indexer.search([longNote], 'luyen nghe ielts');
      expect(hits, isNotEmpty);
      expect(hits.first.snippet.toLowerCase(), contains('ielts'));
    });
  });
}
