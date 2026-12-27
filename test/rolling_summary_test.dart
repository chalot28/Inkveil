import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/session_summary.dart';
import 'package:note/services/ai_agent_tools.dart';
import 'package:note/services/rolling_summary_service.dart';

List<Map<String, dynamic>> _makeMessages(int count, {int bodyLength = 40}) {
  final filler = List.filled(bodyLength, 'a').join();
  return List.generate(count, (i) {
    final id = i + 1;
    return {
      'id': id,
      'role': i.isEven ? 'user' : 'model',
      'message': 'Tin $id: $filler',
      'timestamp': '2026-12-27T10:${(i % 60).toString().padLeft(2, '0')}:00Z',
    };
  });
}

List<SessionSummary> _makeSummaries(
  int count, {
  int level = 1,
  bool isMerged = false,
  int bodyLength = 200,
}) {
  final filler = List.filled(bodyLength, 'x').join();
  return List.generate(count, (i) {
    final start = i * 10 + 1;
    return SessionSummary(
      id: i + 1,
      sessionId: 99,
      spaceId: null,
      level: level,
      startMsgId: start,
      endMsgId: start + 9,
      content: '- Người dùng: hỏi mục $i $filler\n- AI: trả lời mục $i',
      isMerged: isMerged,
      createdAt: DateTime.utc(2026, 12, 27, 10, i),
    );
  });
}

void main() {
  group('Hybrid token-budget RollingSummaryService selectors', () {
    test('estimateTokens scales with text length', () {
      expect(RollingSummaryService.estimateTokens(''), 0);
      final shortTok = RollingSummaryService.estimateTokens('ok');
      final longTok = RollingSummaryService.estimateTokens('a' * 320);
      expect(shortTok, greaterThan(0));
      expect(longTok, greaterThanOrEqualTo(100));
    });

    test('many tiny messages do NOT trigger wasted L1 compression', () {
      final normal = CompressionProfile.forSpace(null);
      final tinyMsgs = List.generate(
        40,
        (i) => {'id': i + 1, 'role': i.isEven ? 'user' : 'model', 'message': 'ok'},
      );
      expect(
        RollingSummaryService.selectNextBatchToCompress(
          allMessages: tinyMsgs,
          maxSummarizedMsgId: 0,
          profile: normal,
        ),
        isEmpty,
      );
    });

    test('normalChat protects >= 6 newest raw and packs oldest batch by token budget', () {
      final profile = CompressionProfile.forSpace(null);
      // ~316 tokens each -> 15 messages = ~4,740 tokens total
      final msgs = _makeMessages(15, bodyLength: 990);
      final rawStart = RollingSummaryService.computeRawBufferStartIndex(msgs, profile);
      final keptCount = msgs.length - rawStart;
      expect(keptCount, greaterThanOrEqualTo(profile.keepRecentRaw));

      final batch = RollingSummaryService.selectNextBatchToCompress(
        allMessages: msgs,
        maxSummarizedMsgId: 0,
        profile: profile,
      );
      expect(batch, isNotEmpty);
      expect(batch.first['id'], 1);
      // Batch MUST stay strictly before the protected raw buffer.
      expect((batch.last['id'] as int), lessThanOrEqualTo(rawStart));
      // Subsequent call after advancing maxSummarizedMsgId respects remaining tokens.
      final nextBatch = RollingSummaryService.selectNextBatchToCompress(
        allMessages: msgs,
        maxSummarizedMsgId: (batch.last['id'] as int),
        profile: profile,
      );
      expect(nextBatch.every((m) => (m['id'] as int) > (batch.last['id'] as int)), isTrue);
    });

    test('researchSpace protects >= 8 newest raw and uses higher token budget', () {
      final profile = CompressionProfile.forSpace(7);
      expect(profile.isResearch, isTrue);
      expect(profile.keepRecentRaw, 8);
      expect(profile.l1TriggerTokens, greaterThan(CompressionProfile.normalChat.l1TriggerTokens));
      expect(profile.l1MaxCharsPerMessage, 2400);

      // Moderate messages (~316 tok each) x 14 = ~4,424 tok -> older zone stays under 2,000 tok
      final moderateMsgs = _makeMessages(14, bodyLength: 990);
      expect(
        RollingSummaryService.selectNextBatchToCompress(
          allMessages: moderateMsgs,
          maxSummarizedMsgId: 0,
          profile: profile,
        ),
        isEmpty,
      );

      // Heavy messages (~500 tok each) x 16 = ~8,000 tok -> triggers L1 cleanly
      final heavyMsgs = _makeMessages(16, bodyLength: 1580);
      final rawStart = RollingSummaryService.computeRawBufferStartIndex(heavyMsgs, profile);
      expect(heavyMsgs.length - rawStart, greaterThanOrEqualTo(profile.keepRecentRaw));

      final batch = RollingSummaryService.selectNextBatchToCompress(
        allMessages: heavyMsgs,
        maxSummarizedMsgId: 0,
        profile: profile,
      );
      expect(batch, isNotEmpty);
      expect(batch.first['id'], 1);
      expect((batch.last['id'] as int), lessThanOrEqualTo(rawStart));
    });

    test('single giant message exceeding l1BatchMaxTokens does not deadlock', () {
      final profile = CompressionProfile.forSpace(null);
      final msgs = [
        // Older giant message (~2,500 tokens)
        {'id': 1, 'role': 'model', 'message': 'x' * 8000},
        // Protected raw tail (6 messages ~320 tokens each -> fills rawBufferMaxTokens)
        ...List.generate(
          6,
          (i) => {'id': i + 2, 'role': i.isEven ? 'user' : 'model', 'message': 'y' * 1000},
        ),
      ];
      final batch = RollingSummaryService.selectNextBatchToCompress(
        allMessages: msgs,
        maxSummarizedMsgId: 0,
        profile: profile,
      );
      expect(batch.length, 1);
      expect(batch.first['id'], 1);
    });

    test('selectLevel1ToMerge triggers by token budget and skips merged entries', () {
      final normal = CompressionProfile.forSpace(null);
      // 3 small summaries (~100 tokens total) -> do NOT merge
      expect(
        RollingSummaryService.selectLevel1ToMerge(
          activeSummaries: _makeSummaries(3, bodyLength: 50),
          profile: normal,
        ),
        isEmpty,
      );
      // 4 larger summaries (~1,200+ tokens total) -> merge all 4 unmerged, ignore merged
      final ready = RollingSummaryService.selectLevel1ToMerge(
        activeSummaries: [
          ..._makeSummaries(4, bodyLength: 960),
          ..._makeSummaries(2, isMerged: true, bodyLength: 960),
        ],
        profile: normal,
      );
      expect(ready.length, 4);

      final research = CompressionProfile.forSpace(3);
      // ~1,200 tokens < 1,500 research trigger -> wait
      expect(
        RollingSummaryService.selectLevel1ToMerge(
          activeSummaries: _makeSummaries(4, bodyLength: 900),
          profile: research,
        ),
        isEmpty,
      );
      // ~1,800 tokens >= 1,500 research trigger -> merge
      expect(
        RollingSummaryService.selectLevel1ToMerge(
          activeSummaries: _makeSummaries(6, bodyLength: 900),
          profile: research,
        ).length,
        6,
      );
    });

    test('prompt builders respect higher per-message limit for researchSpace', () {
      final longMsg = [{'id': 1, 'role': 'model', 'message': 'A' * 1800}];
      final normalPrompt = RollingSummaryService.buildLevel1Prompt(longMsg, isResearch: false);
      final researchPrompt = RollingSummaryService.buildLevel1Prompt(longMsg, isResearch: true);

      // Normal clips at 1,200 chars -> contains ellipsis
      expect(normalPrompt, contains('ĐÚNG 2 vế'));
      expect(normalPrompt, contains('…'));
      // Research keeps up to 2,400 chars -> NO truncation on 1,800-char reply
      expect(researchPrompt, contains('Số liệu & Nguồn'));
      expect(researchPrompt, isNot(contains('…')));
    });

    test('formatContextBlock orders L2 before L1', () {
      final l1 = SessionSummary(
        id: 2,
        sessionId: 1,
        level: 1,
        startMsgId: 101,
        endMsgId: 110,
        content: 'Gần hơn',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      final l2 = SessionSummary(
        id: 1,
        sessionId: 1,
        level: 2,
        startMsgId: 1,
        endMsgId: 100,
        content: 'Xa hơn',
        createdAt: DateTime.utc(2026, 12, 27),
      );
      final block = RollingSummaryService.formatContextBlock([l1, l2]);
      expect(block.indexOf('Tổng hợp xa'), lessThan(block.indexOf('Đoạn cũ')));
      expect(block, contains('#1-#100'));
      expect(block, contains('#101-#110'));
    });
  });

  group('Verbatim recall and SessionSummary model', () {
    test('executeSearchChatHistory finds old message #1 with Vietnamese diacritic folding', () {
      final msgs = _makeMessages(50);
      msgs[0] = {
        'id': 1,
        'role': 'user',
        'message': 'Chốt ngân sách quý 4 là 1,2 tỷ đồng cho dự án Phượng Hoàng.',
        'timestamp': '2026-12-01T08:00:00Z',
      };

      final res = AiAgentTools.executeSearchChatHistory(
        query: 'ngan sach phuong hoang',
        allSessionMessages: msgs,
      );
      expect(res['count'], greaterThanOrEqualTo(1));
      final first = (res['results'] as List).first as Map<String, dynamic>;
      expect(first['msg_id'], 1);
      expect(first['snippet'], contains('1,2 tỷ'));
    });

    test('SessionSummary map round-trip preserves fields', () {
      final orig = SessionSummary(
        id: 12,
        sessionId: 42,
        spaceId: 5,
        level: 2,
        startMsgId: 1,
        endMsgId: 96,
        content: '- Số liệu & Nguồn: Doanh thu 2.4 tỷ',
        isMerged: true,
        createdAt: DateTime.utc(2026, 12, 27, 12, 30),
      );
      final restored = SessionSummary.fromMap(orig.toMap());
      expect(restored.id, orig.id);
      expect(restored.sessionId, orig.sessionId);
      expect(restored.spaceId, orig.spaceId);
      expect(restored.level, orig.level);
      expect(restored.startMsgId, orig.startMsgId);
      expect(restored.endMsgId, orig.endMsgId);
      expect(restored.content, orig.content);
      expect(restored.isMerged, isTrue);
    });
  });
}
