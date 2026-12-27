/// A hierarchical rolling summary record stored in SQLite (`session_summaries`).
/// Original rows in `chat_history` are NEVER deleted; [startMsgId]..[endMsgId]
/// point straight back to the verbatim source messages for full recall.
class SessionSummary {
  final int? id;
  final int sessionId;
  final int? spaceId;
  final int level; // 1 = batch summary, 2 = merged/master summary
  final int startMsgId;
  final int endMsgId;
  final String content;
  final bool isMerged;
  final DateTime createdAt;

  const SessionSummary({
    this.id,
    required this.sessionId,
    this.spaceId,
    required this.level,
    required this.startMsgId,
    required this.endMsgId,
    required this.content,
    this.isMerged = false,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'session_id': sessionId,
        'space_id': spaceId,
        'level': level,
        'start_msg_id': startMsgId,
        'end_msg_id': endMsgId,
        'content': content,
        'is_merged': isMerged ? 1 : 0,
        'created_at': createdAt.toIso8601String(),
      };

  factory SessionSummary.fromMap(Map<String, dynamic> map) {
    return SessionSummary(
      id: (map['id'] as num?)?.toInt(),
      sessionId: (map['session_id'] as num).toInt(),
      spaceId: (map['space_id'] as num?)?.toInt(),
      level: (map['level'] as num?)?.toInt() ?? 1,
      startMsgId: (map['start_msg_id'] as num?)?.toInt() ?? 0,
      endMsgId: (map['end_msg_id'] as num?)?.toInt() ?? 0,
      content: (map['content'] ?? '').toString(),
      isMerged: ((map['is_merged'] as num?)?.toInt() ?? 0) == 1,
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Hybrid token-budget compression profile for Chat vs Research Space sessions.
///
/// Protects a recent verbatim tail using BOTH a minimum message guard
/// ([keepRecentRaw]) and a soft token ceiling ([rawBufferMaxTokens]), then
/// triggers L1/L2 compression based on actual estimated token volume rather
/// than brittle raw message counts.
class CompressionProfile {
  final bool isResearch;
  final int keepRecentRaw;
  final int rawBufferMaxTokens;
  final int l1TriggerTokens;
  final int l1BatchMaxTokens;
  final int l1MaxCharsPerMessage;
  final int l2TriggerTokens;
  final int l2MinSummaries;

  const CompressionProfile({
    required this.isResearch,
    required this.keepRecentRaw,
    required this.rawBufferMaxTokens,
    required this.l1TriggerTokens,
    required this.l1BatchMaxTokens,
    required this.l1MaxCharsPerMessage,
    required this.l2TriggerTokens,
    this.l2MinSummaries = 2,
  });

  /// Normal Chat: protect >= 6 newest raw (up to 1,800 tok), trigger L1 when older
  /// zone >= 1,200 tok (pack ~1,800 tok), merge L1 -> L2 when active L1 >= 1,000 tok.
  static const CompressionProfile normalChat = CompressionProfile(
    isResearch: false,
    keepRecentRaw: 6,
    rawBufferMaxTokens: 1800,
    l1TriggerTokens: 1200,
    l1BatchMaxTokens: 1800,
    l1MaxCharsPerMessage: 1200,
    l2TriggerTokens: 1000,
    l2MinSummaries: 2,
  );

  /// Research Space: protect >= 8 newest raw (up to 2,800 tok), trigger L1 when older
  /// zone >= 2,000 tok (pack ~2,800 tok, 2,400 chars/msg), merge L1 -> L2 when active L1 >= 1,500 tok.
  static const CompressionProfile researchSpace = CompressionProfile(
    isResearch: true,
    keepRecentRaw: 8,
    rawBufferMaxTokens: 2800,
    l1TriggerTokens: 2000,
    l1BatchMaxTokens: 2800,
    l1MaxCharsPerMessage: 2400,
    l2TriggerTokens: 1500,
    l2MinSummaries: 2,
  );

  static CompressionProfile forSpace(int? spaceId) =>
      spaceId == null ? normalChat : researchSpace;
}
