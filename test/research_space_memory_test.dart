import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/research_space.dart';
import 'package:note/services/ai_agent_tools.dart';

void main() {
  group('Research Space Self-Learning Memory & Cross-Thread Tools', () {
    test('toolDefinitions exposes space memory and cross-thread tools', () {
      final names = AiAgentTools.toolDefinitions
          .map((t) => (t['function'] as Map<String, dynamic>)['name'])
          .toSet();
      expect(names, containsAll([
        'search_space_memory',
        'record_space_memory',
        'search_space_threads',
      ]));
    });

    test('search_space_memory retrieves facts and past lessons with diacritic folding', () {
      final now = DateTime.now();
      final memories = [
        SpaceMemoryEntry(
          id: 1,
          spaceId: 10,
          category: 'fact',
          topic: 'Nhân sự - Hằng',
          content: 'Hằng phụ trách triển khai dự án A và tổng hợp báo cáo.',
          createdAt: now,
        ),
        SpaceMemoryEntry(
          id: 2,
          spaceId: 10,
          category: 'lesson',
          topic: 'Lỗi tìm chi phí',
          content: 'Lần trước tìm "hạ tầng" không ra, phải tìm theo từ khóa "R2" hoặc "SES".',
          createdAt: now,
        ),
      ];

      final factRes = AiAgentTools.executeSearchSpaceMemory(
        query: 'hang phu trach du an nao',
        memories: memories,
      );
      expect(factRes['count'], 1);
      expect((factRes['memories'] as List).first['topic'], 'Nhân sự - Hằng');

      final lessonRes = AiAgentTools.executeSearchSpaceMemory(
        query: '',
        memories: memories,
        category: 'lesson',
      );
      expect(lessonRes['count'], 1);
      expect((lessonRes['memories'] as List).first['category'], 'lesson');
    });

    test('search_space_threads finds facts mentioned in sibling threads', () {
      final siblingMessages = [
        {
          'session_id': 101,
          'session_title': 'Phân công nhân sự',
          'role': 'user',
          'message': 'Chốt lại là Hằng sẽ làm dự án A còn Minh lo phần backend nhé.',
        },
        {
          'session_id': 102,
          'session_title': 'Chi phí máy chủ',
          'role': 'assistant',
          'message': 'Cloudflare R2 miễn phí 10GB đầu tiên mỗi tháng.',
        },
      ];

      final res = AiAgentTools.executeSearchSpaceThreads(
        query: 'hang lam du an nao',
        siblingMessages: siblingMessages,
      );
      expect(res['count'], 1);
      final hit = (res['results'] as List).first as Map<String, dynamic>;
      expect(hit['session_id'], 101);
      expect(hit['session_title'], 'Phân công nhân sự');
      expect(hit['snippet'], contains('Hằng sẽ làm dự án A'));
    });

    test('ResearchSpace and SpaceMemoryEntry map round-trip accurately', () {
      final now = DateTime.now();
      final sp = ResearchSpace(
        id: 7,
        title: 'Dự án Web DVTN',
        description: 'Nghiên cứu toàn bộ tài liệu',
        createdAt: now,
        updatedAt: now,
      );
      final decodedSpace = ResearchSpace.fromMap(sp.toMap());
      expect(decodedSpace.id, 7);
      expect(decodedSpace.title, 'Dự án Web DVTN');

      final mem = SpaceMemoryEntry(
        id: 3,
        spaceId: 7,
        sessionId: 101,
        category: 'decision',
        topic: 'Chọn lưu trữ',
        content: 'Dùng Cloudflare R2 thay vì S3.',
        createdAt: now,
      );
      final decodedMem = SpaceMemoryEntry.fromMap(mem.toMap());
      expect(decodedMem.categoryLabel, 'Quyết định đã chốt');
      expect(decodedMem.topic, 'Chọn lưu trữ');
    });
  });
}
