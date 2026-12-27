import '../models/session_summary.dart';
import 'local_database_service.dart';

/// Hierarchical Rolling Summary Engine with Hybrid Token-Budget Compression:
/// - **Normal Chat** (`spaceId == null`): protects >= 6 newest raw messages (up to
///   ~1,800 tokens), compresses oldest uncompressed messages once they reach >= 1,200
///   tokens into a 2-sided L1 summary (`Người dùng` / `AI`), and merges active L1
///   summaries into L2 once their combined size reaches >= 1,000 tokens.
/// - **Research Space** (`spaceId != null`): protects >= 8 newest raw messages (up to
///   ~2,800 tokens), compresses oldest uncompressed messages once they reach >= 2,000
///   tokens into a fact-preserving L1 summary (`Số liệu & Nguồn` / `Quyết định` /
///   `Chưa chốt`), and merges/deduplicates active L1 into L2 once >= 1,500 tokens.
///
/// Original rows in `chat_history` are NEVER deleted so the AI can always recall exact old messages.
class RollingSummaryService {
  static final RollingSummaryService _instance = RollingSummaryService._internal();
  factory RollingSummaryService() => _instance;
  RollingSummaryService._internal();

  final Set<int> _inFlightSessions = {};

  /// Lightweight, dependency-free token estimator tuned for Vietnamese/English text
  /// (~3.2 chars/token + small framing overhead per message).
  static int estimateTokens(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return (trimmed.length / 3.2).ceil() + 4;
  }

  /// Estimates tokens for a raw chat message row.
  static int estimateMessageTokens(Map<String, dynamic> message) {
    return estimateTokens((message['message'] ?? '').toString());
  }

  /// Computes the index where the protected recent raw buffer begins.
  /// Always protects at least [profile.keepRecentRaw] newest messages, and extends
  /// backwards while total raw buffer tokens stay within [profile.rawBufferMaxTokens].
  static int computeRawBufferStartIndex(
    List<Map<String, dynamic>> allMessages,
    CompressionProfile profile,
  ) {
    if (allMessages.length <= profile.keepRecentRaw) return 0;

    var startIdx = allMessages.length;
    var bufferTokens = 0;
    var keptCount = 0;

    for (var i = allMessages.length - 1; i >= 0; i--) {
      final msgTokens = estimateMessageTokens(allMessages[i]);
      if (keptCount < profile.keepRecentRaw) {
        bufferTokens += msgTokens;
        keptCount++;
        startIdx = i;
      } else if (bufferTokens + msgTokens <= profile.rawBufferMaxTokens) {
        bufferTokens += msgTokens;
        keptCount++;
        startIdx = i;
      } else {
        break;
      }
    }
    return startIdx;
  }

  /// Pure selector: given chronological [allMessages] and [maxSummarizedMsgId],
  /// returns the oldest batch to compress based on token budgets WITHOUT touching
  /// the protected recent raw buffer.
  static List<Map<String, dynamic>> selectNextBatchToCompress({
    required List<Map<String, dynamic>> allMessages,
    required int maxSummarizedMsgId,
    required CompressionProfile profile,
  }) {
    final safeCutoffIdx = computeRawBufferStartIndex(allMessages, profile);
    if (safeCutoffIdx <= 0) return const [];

    final candidates = allMessages
        .sublist(0, safeCutoffIdx)
        .where((m) => ((m['id'] as num?)?.toInt() ?? 0) > maxSummarizedMsgId)
        .toList();
    if (candidates.isEmpty) return const [];

    final totalCandidateTokens = candidates.fold<int>(
      0,
      (sum, m) => sum + estimateMessageTokens(m),
    );
    if (totalCandidateTokens < profile.l1TriggerTokens) {
      return const [];
    }

    final batch = <Map<String, dynamic>>[];
    var batchTokens = 0;
    for (final msg in candidates) {
      final msgTokens = estimateMessageTokens(msg);
      if (batch.isNotEmpty && batchTokens + msgTokens > profile.l1BatchMaxTokens) {
        break;
      }
      batch.add(msg);
      batchTokens += msgTokens;
    }
    return batch;
  }

  /// Pure selector: returns active unmerged L1 summaries to merge into L2 once
  /// their combined token volume reaches [profile.l2TriggerTokens] (with at least
  /// [profile.l2MinSummaries] entries).
  static List<SessionSummary> selectLevel1ToMerge({
    required List<SessionSummary> activeSummaries,
    required CompressionProfile profile,
  }) {
    final l1 = activeSummaries
        .where((s) => s.level == 1 && !s.isMerged)
        .toList()
      ..sort((a, b) => a.startMsgId.compareTo(b.startMsgId));

    if (l1.length < profile.l2MinSummaries) return const [];
    final totalTokens = l1.fold<int>(
      0,
      (sum, s) => sum + estimateTokens(s.content),
    );
    if (totalTokens < profile.l2TriggerTokens) return const [];
    return l1;
  }

  /// Builds the prompt for Level 1 compression (different for Normal Chat vs Research Space).
  static String buildLevel1Prompt(
    List<Map<String, dynamic>> batch, {
    required bool isResearch,
    int? maxCharsPerMessage,
  }) {
    final limit = maxCharsPerMessage ??
        (isResearch
            ? CompressionProfile.researchSpace.l1MaxCharsPerMessage
            : CompressionProfile.normalChat.l1MaxCharsPerMessage);
    final transcript = batch.map((m) {
      final role = m['role'] == 'user' ? 'Người dùng' : 'AI';
      final id = m['id'] ?? '?';
      final text = (m['message'] ?? '').toString().trim();
      final clipped = text.length > limit ? '${text.substring(0, limit)}…' : text;
      return '[#$id] $role: $clipped';
    }).join('\n');

    if (isResearch) {
      return 'Nén đoạn hội thoại nghiên cứu sau thành bản tóm tắt CÓ CẤU TRÚC, TUYỆT ĐỐI giữ nguyên '
          'mọi con số, đơn vị tiền tệ, tên riêng, tên file/trang/sheet và quyết định đã chốt. '
          'Chỉ trả về đúng 3 dòng ngắn:\n'
          '- Số liệu & Nguồn: ...\n'
          '- Quyết định: ...\n'
          '- Chưa chốt / Lưu ý: ...\n\n'
          'Hội thoại:\n$transcript';
    }

    return 'Nén gọn đoạn trò chuyện sau thành ĐÚNG 2 vế ngắn (bỏ hết tiểu tiết, chỉ giữ nhân vật, '
        'sự vật, kết quả và sự kiện lớn):\n'
        '- Người dùng: ...\n'
        '- AI: ...\n\n'
        'Hội thoại:\n$transcript';
  }

  /// Builds the prompt for Level 2 merge compression (10 L1 -> 1 L2 for Chat; 8 L1 -> 1 L2 dedupe for Research).
  static String buildLevel2MergePrompt(
    List<SessionSummary> level1Batch, {
    required bool isResearch,
  }) {
    final joined = level1Batch
        .map((s) => '[Tin #${s.startMsgId}-#${s.endMsgId}]\n${s.content}')
        .join('\n\n');

    if (isResearch) {
      return 'Gộp và khử trùng lặp các bản tóm tắt nghiên cứu sau thành 1 bản tổng hợp. '
          'KHÔNG làm mờ số liệu hay tên file; nếu có thông tin mâu thuẫn giữa cũ và mới, '
          'ưu tiên giữ quyết định MỚI NHẤT. Trả về đúng 3 mục ngắn:\n'
          '- Số liệu & Nguồn: ...\n'
          '- Quyết định hiện tại: ...\n'
          '- Câu hỏi mở: ...\n\n'
          '$joined';
    }

    return 'Gộp các bản tóm tắt dưới đây thành 1 bản tóm tắt tổng cực gọn (tối đa 4 dòng), '
        'giữ đúng nhân vật, sự vật, kết quả và mạch sự kiện chính:\n'
        '- Người dùng: ...\n'
        '- AI: ...\n\n'
        '$joined';
  }

  /// Formats active summaries (L2 oldest first, then L1) into a compact system-context block.
  static String formatContextBlock(List<SessionSummary> activeSummaries) {
    if (activeSummaries.isEmpty) return '';
    final sorted = List<SessionSummary>.from(activeSummaries)
      ..sort((a, b) {
        if (a.level != b.level) return b.level.compareTo(a.level); // L2 first
        return a.startMsgId.compareTo(b.startMsgId);
      });

    final buf = StringBuffer('Tóm tắt lịch sử cũ của cuộc trò chuyện này:\n');
    for (final s in sorted) {
      final tag = s.level == 2 ? 'Tổng hợp xa' : 'Đoạn cũ';
      buf.writeln('[$tag #${s.startMsgId}-#${s.endMsgId}]');
      buf.writeln(s.content.trim());
    }
    return buf.toString().trim();
  }

  /// Runs rolling L1/L2 compression in the background without blocking the active reply.
  /// Pass [summarizer] to generate concise summary text using the fast/cheap AI tier.
  Future<void> maybeCompressInBackground({
    required int sessionId,
    required int? spaceId,
    required Future<String> Function(String prompt) summarizer,
    LocalDatabaseService? dbService,
  }) async {
    if (_inFlightSessions.contains(sessionId)) return;
    _inFlightSessions.add(sessionId);

    try {
      final db = dbService ?? LocalDatabaseService();
      final profile = CompressionProfile.forSpace(spaceId);
      final allMessages = await db.getChatHistory(sessionId: sessionId);
      final maxSummarizedId = await db.getMaxSummarizedMsgId(sessionId);

      // 1. Level 1 compression (protects newest keepRecentRaw messages!)
      final batch = selectNextBatchToCompress(
        allMessages: allMessages,
        maxSummarizedMsgId: maxSummarizedId,
        profile: profile,
      );
      if (batch.isNotEmpty) {
        final prompt = buildLevel1Prompt(
          batch,
          isResearch: profile.isResearch,
          maxCharsPerMessage: profile.l1MaxCharsPerMessage,
        );
        final summaryText = (await summarizer(prompt)).trim();
        if (summaryText.isNotEmpty) {
          final startId = (batch.first['id'] as num).toInt();
          final endId = (batch.last['id'] as num).toInt();
          await db.insertSessionSummary(
            SessionSummary(
              sessionId: sessionId,
              spaceId: spaceId,
              level: 1,
              startMsgId: startId,
              endMsgId: endId,
              content: summaryText,
              createdAt: DateTime.now(),
            ),
          );
        }
      }

      // 2. Level 2 merge (once enough unmerged L1 summaries accumulate)
      final active = await db.getActiveSessionSummaries(sessionId);
      final l1ToMerge = selectLevel1ToMerge(
        activeSummaries: active,
        profile: profile,
      );
      if (l1ToMerge.isNotEmpty) {
        final mergePrompt = buildLevel2MergePrompt(
          l1ToMerge,
          isResearch: profile.isResearch,
        );
        final mergedText = (await summarizer(mergePrompt)).trim();
        if (mergedText.isNotEmpty) {
          await db.insertSessionSummary(
            SessionSummary(
              sessionId: sessionId,
              spaceId: spaceId,
              level: 2,
              startMsgId: l1ToMerge.first.startMsgId,
              endMsgId: l1ToMerge.last.endMsgId,
              content: mergedText,
              createdAt: DateTime.now(),
            ),
          );
          final idsToMark = l1ToMerge.map((s) => s.id).whereType<int>().toList();
          await db.markSummariesMerged(idsToMark);
        }
      }
    } catch (_) {
      // Background compression must never crash or interrupt the user's chat.
    } finally {
      _inFlightSessions.remove(sessionId);
    }
  }
}
