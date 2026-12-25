import 'package:flutter/foundation.dart';

/// Processing state for a single hierarchical index box.
enum IndexBoxState {
  /// Cached label matches current content (0 tokens to keep).
  clean,

  /// Content changed enough or is new; waiting in Smart Flush buffer.
  dirtyWaiting,

  /// Currently being labeled in a batched AI request.
  indexing,
}

/// Tier-1 labeled box ("Hộp gán nhãn") wrapping a chunk of the original note.
///
/// The raw text (Tier-0) stays local and is only sent to the AI when dirty
/// during batch indexing or when explicitly opened by lazy retrieval.
@immutable
class IndexBox {
  final int id;
  final int startOffset;
  final int endOffset;
  final int wordCount;
  final String contentHash;
  final String rawText;
  final String label;
  final String gist;
  final List<String> tags;
  final List<String> todos;
  final bool isAiIndexed;
  final IndexBoxState state;

  const IndexBox({
    required this.id,
    required this.startOffset,
    required this.endOffset,
    required this.wordCount,
    required this.contentHash,
    required this.rawText,
    required this.label,
    required this.gist,
    this.tags = const [],
    this.todos = const [],
    this.isAiIndexed = false,
    this.state = IndexBoxState.dirtyWaiting,
  });

  IndexBox copyWith({
    int? id,
    int? startOffset,
    int? endOffset,
    int? wordCount,
    String? contentHash,
    String? rawText,
    String? label,
    String? gist,
    List<String>? tags,
    List<String>? todos,
    bool? isAiIndexed,
    IndexBoxState? state,
  }) {
    return IndexBox(
      id: id ?? this.id,
      startOffset: startOffset ?? this.startOffset,
      endOffset: endOffset ?? this.endOffset,
      wordCount: wordCount ?? this.wordCount,
      contentHash: contentHash ?? this.contentHash,
      rawText: rawText ?? this.rawText,
      label: label ?? this.label,
      gist: gist ?? this.gist,
      tags: tags ?? this.tags,
      todos: todos ?? this.todos,
      isAiIndexed: isAiIndexed ?? this.isAiIndexed,
      state: state ?? this.state,
    );
  }

  /// Compact metadata representation sent to AI router (~25-40 tokens).
  Map<String, dynamic> toCompactMetadata() => {
        'id': id,
        'label': label,
        'gist': gist,
        if (tags.isNotEmpty) 'tags': tags,
        if (todos.isNotEmpty) 'todoCount': todos.length,
      };

  Map<String, dynamic> toPersistedJson() => {
        'id': id,
        'startOffset': startOffset,
        'endOffset': endOffset,
        'wordCount': wordCount,
        'contentHash': contentHash,
        'label': label,
        'gist': gist,
        'tags': tags,
        'todos': todos,
        'isAiIndexed': isAiIndexed,
      };

  factory IndexBox.fromPersistedJson(Map<String, dynamic> json) {
    return IndexBox(
      id: (json['id'] as num?)?.toInt() ?? 0,
      startOffset: (json['startOffset'] as num?)?.toInt() ?? 0,
      endOffset: (json['endOffset'] as num?)?.toInt() ?? 0,
      wordCount: (json['wordCount'] as num?)?.toInt() ?? 0,
      contentHash: json['contentHash']?.toString() ?? '',
      rawText: '',
      label: json['label']?.toString() ?? 'Mục chưa đặt tên',
      gist: json['gist']?.toString() ?? '',
      tags: (json['tags'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      todos: (json['todos'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      isAiIndexed: json['isAiIndexed'] == true,
      state: IndexBoxState.clean,
    );
  }
}

/// Tier-2 chapter / meta-box grouping consecutive Tier-1 boxes for huge notes
/// (e.g. 500,000 words -> ~1,100 Tier-1 boxes -> ~75 Tier-2 super-boxes).
@immutable
class IndexSuperBox {
  final int id;
  final String label;
  final String gist;
  final List<int> boxIds;
  final List<String> tags;
  final int startOffset;
  final int endOffset;
  final int totalWords;
  final int todoCount;

  const IndexSuperBox({
    required this.id,
    required this.label,
    required this.gist,
    required this.boxIds,
    required this.tags,
    required this.startOffset,
    required this.endOffset,
    required this.totalWords,
    required this.todoCount,
  });
}

/// Action item linked directly to its originating Tier-1 box and text offset.
@immutable
class IndexedTodoItem {
  final String text;
  final int boxId;
  final int startOffset;
  final int endOffset;
  final bool fromAi;
  final bool isCompleted;

  const IndexedTodoItem({
    required this.text,
    required this.boxId,
    required this.startOffset,
    required this.endOffset,
    this.fromAi = false,
    this.isCompleted = false,
  });
}

/// Result returned from a lazy box-routed query ("chui vào đúng hộp").
@immutable
class LazyBoxQueryResult {
  final String answer;
  final List<IndexBox> openedBoxes;
  final int totalBoxes;
  final int estimatedTokensUsed;
  final int estimatedTokensSaved;

  const LazyBoxQueryResult({
    required this.answer,
    required this.openedBoxes,
    required this.totalBoxes,
    required this.estimatedTokensUsed,
    required this.estimatedTokensSaved,
  });

  int get savedPercent {
    final total = estimatedTokensUsed + estimatedTokensSaved;
    if (total <= 0) return 0;
    return ((estimatedTokensSaved / total) * 100).clamp(0, 99).round();
  }
}

/// Observable snapshot pushed to the UI whenever local preview or AI index updates.
@immutable
class LiveIndexSnapshot {
  final List<IndexBox> boxes;
  final List<IndexSuperBox> superBoxes;
  final String globalSummary;
  final List<IndexedTodoItem> todos;
  final int totalWords;
  final int dirtyWordCount;
  final int dirtyBoxCount;
  final int minBatchWords;
  final int aiCallCount;
  final int estimatedTokensUsed;
  final int estimatedTokensSaved;
  final bool isIndexing;
  final bool autoMode;
  final DateTime? lastUpdated;
  final String? statusMessage;
  final String? errorMessage;

  const LiveIndexSnapshot({
    this.boxes = const [],
    this.superBoxes = const [],
    this.globalSummary = '',
    this.todos = const [],
    this.totalWords = 0,
    this.dirtyWordCount = 0,
    this.dirtyBoxCount = 0,
    this.minBatchWords = 120,
    this.aiCallCount = 0,
    this.estimatedTokensUsed = 0,
    this.estimatedTokensSaved = 0,
    this.isIndexing = false,
    this.autoMode = true,
    this.lastUpdated,
    this.statusMessage,
    this.errorMessage,
  });

  int get savedPercent {
    final total = estimatedTokensUsed + estimatedTokensSaved;
    if (total <= 0) return 0;
    return ((estimatedTokensSaved / total) * 100).clamp(0, 99).round();
  }

  int get aiIndexedCount => boxes.where((b) => b.isAiIndexed).length;

  LiveIndexSnapshot copyWith({
    List<IndexBox>? boxes,
    List<IndexSuperBox>? superBoxes,
    String? globalSummary,
    List<IndexedTodoItem>? todos,
    int? totalWords,
    int? dirtyWordCount,
    int? dirtyBoxCount,
    int? minBatchWords,
    int? aiCallCount,
    int? estimatedTokensUsed,
    int? estimatedTokensSaved,
    bool? isIndexing,
    bool? autoMode,
    DateTime? lastUpdated,
    String? statusMessage,
    String? errorMessage,
    bool clearError = false,
  }) {
    return LiveIndexSnapshot(
      boxes: boxes ?? this.boxes,
      superBoxes: superBoxes ?? this.superBoxes,
      globalSummary: globalSummary ?? this.globalSummary,
      todos: todos ?? this.todos,
      totalWords: totalWords ?? this.totalWords,
      dirtyWordCount: dirtyWordCount ?? this.dirtyWordCount,
      dirtyBoxCount: dirtyBoxCount ?? this.dirtyBoxCount,
      minBatchWords: minBatchWords ?? this.minBatchWords,
      aiCallCount: aiCallCount ?? this.aiCallCount,
      estimatedTokensUsed: estimatedTokensUsed ?? this.estimatedTokensUsed,
      estimatedTokensSaved: estimatedTokensSaved ?? this.estimatedTokensSaved,
      isIndexing: isIndexing ?? this.isIndexing,
      autoMode: autoMode ?? this.autoMode,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      statusMessage: statusMessage ?? this.statusMessage,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
