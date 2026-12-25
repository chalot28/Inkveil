import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/live_index_models.dart';
import 'ai_service.dart';
import 'live_index_prompt_loader.dart';
import 'local_database_service.dart';

/// Hierarchical Live Indexer with Smart Flush & Multi-box Batching.
///
/// Key cost-saving mechanisms:
/// - **Tier-0 local chunking + FNV-1a hash cache**: unchanged boxes cost 0 tokens.
/// - **Diff threshold**: minor typo/punctuation tweaks (< 22% delta) never re-index.
/// - **Smart Flush**: waits for >= 120 dirty words + natural pause (5s) + cooldown (25s),
///   with a 500-word hard cap so non-stop dictation still stays live.
/// - **Multi-box batching**: labels up to 6 dirty boxes in ONE API request (1 system prompt).
/// - **Tier-2 super-boxes**: groups >12 boxes into chapter maps for 500k-word notes.
/// - **Lazy retrieval**: answers questions by filtering labels locally (0 token) and
///   opening only the top 3–5 relevant raw boxes.
class LiveIndexService {
  LiveIndexService({
    AiService? aiService,
    LocalDatabaseService? dbService,
  })  : _aiService = aiService ?? AiService(),
        _dbService = dbService ?? LocalDatabaseService();

  // === Smart Flush Tuning Constants ===
  static const int targetBoxWords = 320;
  static const int maxBoxWords = 480;
  static const int minBatchWords = 120;
  static const int maxBufferWords = 500;
  // Keep batches small (2–3 blocks) so fast models maintain high plan/todo recall
  // and never drop trailing blocks or truncate JSON.
  static const int maxBoxesPerBatch = 2;
  static const int maxTodosPerBox = 40;
  static const int maxExistingPlansContext = 60;
  static const int superBoxTriggerCount = 12;
  static const int superBoxGroupSize = 10;
  static const double diffThresholdRatio = 0.22;
  static const Duration pauseDebounce = Duration(seconds: 5);
  static const Duration minAutoCooldown = Duration(seconds: 25);

  final AiService _aiService;
  final LocalDatabaseService _dbService;

  final ValueNotifier<LiveIndexSnapshot> snapshot =
      ValueNotifier<LiveIndexSnapshot>(const LiveIndexSnapshot());

  String? _noteId;
  bool _aiBlocked = false;
  bool _disposed = false;
  bool _autoMode = true;
  bool _isIndexing = false;
  bool _flushQueuedAfterCooldown = false;

  String _lastRawDoc = '';
  List<IndexBox> _boxes = [];
  Map<String, IndexBox> _hashCache = {};
  Set<String> _completedTodoKeys = {};
  String _globalSummary = '';
  int _aiCallCount = 0;
  int _tokensUsed = 0;
  int _tokensSaved = 0;
  int _lastEmittedWords = -1;
  int _lastEmittedBoxCount = -1;
  DateTime? _lastAiCallAt;
  DateTime? _lastUpdated;

  Timer? _debounceTimer;
  Timer? _cooldownTimer;

  static final RegExp _wordRegex = RegExp(r'\S+');
  static final RegExp _todoLineRegex = RegExp(
    r'^\s*(?:[-*•]\s*)?(?:\[\s?\]|☐)\s+(.+)$',
  );
  static final RegExp _actionKeywordRegex = RegExp(
    r'(?:cần làm|phải làm|nhớ làm|deadline|hạn chót|phụ trách|giao cho|todo|action item|việc cần|kiểm tra lại|gửi cho|liên hệ|hoàn thành trước|kế hoạch|dự định|mục tiêu|đề nghị|bước tiếp theo|sắp tới|tiếp theo sẽ|cần phải|đừng quên|nhớ phải|cần mua|cần chuẩn bị|sẽ làm|nên làm)\s*[:\-–]?\s*([^.!?\n,;]{6,90})',
    caseSensitive: false,
  );
  static final RegExp _headingRegex = RegExp(r'^\s{0,3}#{1,4}\s+(.+)$');

  /// Initializes the service for a specific note and loads any cached index.
  Future<void> attachNote({
    required String? noteId,
    required String initialText,
    required bool aiBlocked,
  }) async {
    _noteId = noteId;
    _aiBlocked = aiBlocked;
    _debounceTimer?.cancel();
    _cooldownTimer?.cancel();
    _boxes = [];
    _hashCache = {};
    _completedTodoKeys = {};
    _globalSummary = '';
    _aiCallCount = 0;
    _tokensUsed = 0;
    _tokensSaved = 0;
    _lastEmittedWords = -1;
    _lastEmittedBoxCount = -1;
    _lastUpdated = null;
    _lastRawDoc = initialText;

    if (noteId != null && noteId.isNotEmpty) {
      await _loadCache(noteId);
    }

    _recomputeLocalIndex(initialText, triggerAutoFlush: false);
  }

  /// Toggle between automatic Smart Flush and manual-only indexing.
  void setAutoMode(bool enabled) {
    _autoMode = enabled;
    _emitSnapshot(
      statusMessage: enabled
          ? (_dirtyWords > 0
              ? 'Tự động: đang gom $_dirtyWords/$minBatchWords từ...'
              : 'Sẵn sàng (tự động tiết kiệm)')
          : 'Thủ công (0 token cho tới khi bấm)',
    );
    if (!enabled) {
      _debounceTimer?.cancel();
      _cooldownTimer?.cancel();
    } else if (_dirtyWords >= minBatchWords && !_aiBlocked) {
      _scheduleAutoFlush(immediateIfHardCap: true);
    }
  }

  /// Called on every editor text change. Runs 0-token local chunking & preview
  /// immediately, then schedules Smart Flush only when semantic thresholds match.
  void onContentChanged(String plainText) {
    if (_disposed) return;
    if (plainText == _lastRawDoc) return;
    _lastRawDoc = plainText;

    _recomputeLocalIndex(plainText, triggerAutoFlush: _autoMode && !_aiBlocked);
  }

  /// Update AI block status dynamically (Zero-Knowledge safety).
  void setAiBlocked(bool blocked) {
    _aiBlocked = blocked;
    if (blocked) {
      _debounceTimer?.cancel();
      _cooldownTimer?.cancel();
      _emitSnapshot(statusMessage: 'Zero-Knowledge: tắt AI');
    } else {
      _emitSnapshot(statusMessage: 'Sẵn sàng');
    }
  }

  /// Toggles completion state of an indexed todo item and persists it locally.
  Future<void> toggleTodoCompleted(String todoText) async {
    final key = _todoCompletionKey(todoText);
    if (key.isEmpty) return;
    if (_completedTodoKeys.contains(key)) {
      _completedTodoKeys.remove(key);
    } else {
      _completedTodoKeys.add(key);
    }
    _emitSnapshot();
    await _saveCache();
  }

  /// Manually flush dirty boxes immediately (bypassing minBatch/cooldown).
  /// Pass [forceAll] to re-index all boxes even if already cached.
  Future<void> flushNow({bool forceAll = false}) async {
    if (_disposed || _aiBlocked || _isIndexing) return;

    if (forceAll) {
      _boxes = _boxes
          .map((b) => b.copyWith(state: IndexBoxState.dirtyWaiting))
          .toList();
    }

    var dirty = _boxes
        .where((b) =>
            (b.state != IndexBoxState.clean || !b.isAiIndexed) &&
            b.rawText.trim().isNotEmpty)
        .toList();

    if (dirty.isEmpty) {
      if (_boxes.isNotEmpty) {
        // Still allow a lightweight summary refresh if no global summary exists yet
        if (_globalSummary.trim().isEmpty) {
          await _runBatchIndexing(_boxes.take(maxBoxesPerBatch).toList());
        } else {
          _emitSnapshot(statusMessage: 'Tất cả hộp đã được lập chỉ mục');
        }
      }
      return;
    }

    _debounceTimer?.cancel();
    _cooldownTimer?.cancel();

    // When user explicitly requests a full refresh, process every batch sequentially
    // instead of stopping after the first 2 boxes.
    if (forceAll) {
      while (!_disposed && !_aiBlocked) {
        dirty = _boxes
            .where((b) =>
                b.state != IndexBoxState.clean && b.rawText.trim().isNotEmpty)
            .toList();
        if (dirty.isEmpty) break;
        final prevRemaining = dirty.length;
        await _runBatchIndexing(dirty);
        final nextRemaining = _boxes
            .where((b) =>
                b.state != IndexBoxState.clean && b.rawText.trim().isNotEmpty)
            .length;
        // Stop safely if a batch failed to make progress (API error / malformed JSON)
        if (nextRemaining >= prevRemaining) break;
      }
      return;
    }

    await _runBatchIndexing(dirty);
  }

  /// Lazy Retrieval ("chui vào đúng hộp"):
  /// 1. Filter locally over Tier-1 labels/tags/gists/todos (0 token).
  /// 2. Open ONLY the top 3–5 relevant raw boxes.
  /// 3. Send only those boxes to Groq to synthesize the answer/plan.
  Future<LazyBoxQueryResult> queryByLazyBoxes(String question) async {
    final trimmed = question.trim();
    if (_aiBlocked) {
      throw Exception('Ghi chú đang bật Zero-Knowledge, không thể gọi AI.');
    }
    if (trimmed.isEmpty) {
      throw Exception('Hãy nhập câu hỏi hoặc yêu cầu.');
    }
    if (_boxes.isEmpty) {
      return const LazyBoxQueryResult(
        answer: 'Ghi chú chưa có nội dung để lập chỉ mục.',
        openedBoxes: [],
        totalBoxes: 0,
        estimatedTokensUsed: 0,
        estimatedTokensSaved: 0,
      );
    }

    final ranked = _rankBoxesLocally(trimmed, _boxes);
    final opened = ranked.take(4).toList();
    final promptCfg = await LiveIndexPromptLoader.load('lazyQuery');

    // Compact Tier-2 or Tier-1 index map (zero raw prose from unopened boxes)
    final indexMap = _boxes.length > superBoxTriggerCount
        ? _buildSuperBoxes(_boxes)
            .take(30)
            .map((s) => {
                  'chapter': s.id + 1,
                  'label': s.label,
                  'gist': s.gist,
                  'words': s.totalWords,
                })
            .toList()
        : _boxes
            .take(30)
            .map((b) => {
                  'id': b.id + 1,
                  'label': b.label,
                  'gist': b.gist,
                  if (b.tags.isNotEmpty) 'tags': b.tags,
                })
            .toList();

    final existingPlans = _collectDeduplicatedPlans(limit: maxExistingPlansContext);

    final openedBlocks = opened
        .map((b) => {
              'id': b.id + 1,
              'label': b.label,
              'text': b.rawText.length > 2600
                  ? '${b.rawText.substring(0, 2600)}...'
                  : b.rawText,
            })
        .toList();

    final userPrompt = jsonEncode({
      'indexMap': indexMap,
      if (existingPlans.isNotEmpty) 'existingPlans': existingPlans,
      'openedBlocks': openedBlocks,
      'question': trimmed,
    });

    final usedEstimate = _estimateTokens(promptCfg.system) + _estimateTokens(userPrompt);
    final naiveEstimate = _estimateTokens(_lastRawDoc) + _estimateTokens(promptCfg.system) + 120;
    final savedEstimate = (naiveEstimate - usedEstimate).clamp(0, naiveEstimate);

    final answer = await _aiService.sendMessageGroq(
      userPrompt,
      systemPrompt: promptCfg.system,
      maxTokens: promptCfg.maxTokens,
      temperature: promptCfg.temperature,
    );

    _aiCallCount += 1;
    _tokensUsed += usedEstimate;
    _tokensSaved += savedEstimate;
    _emitSnapshot(statusMessage: 'Đã mở ${opened.length}/${_boxes.length} hộp');

    return LazyBoxQueryResult(
      answer: answer.trim(),
      openedBoxes: opened,
      totalBoxes: _boxes.length,
      estimatedTokensUsed: usedEstimate,
      estimatedTokensSaved: savedEstimate,
    );
  }

  /// Disposes timers and notifiers cleanly.
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _cooldownTimer?.cancel();
    snapshot.dispose();
  }

  // === Internal Logic ===

  int get _dirtyWords => _boxes
      .where((b) => b.state != IndexBoxState.clean)
      .fold<int>(0, (sum, b) => sum + b.wordCount);

  void _recomputeLocalIndex(String plainText, {required bool triggerAutoFlush}) {
    final chunks = _chunkDocument(plainText);
    final nextBoxes = <IndexBox>[];

    for (var i = 0; i < chunks.length; i++) {
      final chunk = chunks[i];
      final hash = _fnv1aHash(_normalizeForHash(chunk.text));
      final exactHit = _hashCache[hash];

      if (exactHit != null && exactHit.isAiIndexed) {
        nextBoxes.add(
          exactHit.copyWith(
            id: i,
            startOffset: chunk.start,
            endOffset: chunk.end,
            wordCount: chunk.wordCount,
            rawText: chunk.text,
            state: IndexBoxState.clean,
          ),
        );
        continue;
      }

      // Preserve an in-flight indexing box so concurrent typing/dictation never
      // wipes its state or causes the UI to flicker.
      final previous = i < _boxes.length ? _boxes[i] : null;
      if (previous != null && previous.state == IndexBoxState.indexing) {
        nextBoxes.add(
          previous.copyWith(
            id: i,
            startOffset: chunk.start,
            endOffset: chunk.end,
            wordCount: chunk.wordCount,
            rawText: chunk.text,
          ),
        );
        continue;
      }

      // Check existing box at same slot (or nearest AI-indexed box) for minor
      // shift/edit (< 22% delta -> keep its AI label, 0 tokens!).
      IndexBox? reusable;
      if (previous != null && previous.isAiIndexed) {
        if (_estimateDiffRatio(previous.rawText, chunk.text) < diffThresholdRatio) {
          reusable = previous;
        }
      }
      if (reusable == null) {
        for (final candidate in _boxes) {
          if (!candidate.isAiIndexed) continue;
          if ((candidate.startOffset - chunk.start).abs() > 1400) continue;
          if (_estimateDiffRatio(candidate.rawText, chunk.text) < diffThresholdRatio) {
            reusable = candidate;
            break;
          }
        }
      }
      if (reusable != null) {
        final updated = reusable.copyWith(
          id: i,
          startOffset: chunk.start,
          endOffset: chunk.end,
          wordCount: chunk.wordCount,
          rawText: chunk.text,
          contentHash: hash,
          state: IndexBoxState.clean,
        );
        _hashCache[hash] = updated;
        nextBoxes.add(updated);
        continue;
      }

      // Build instant 0-token local preview while waiting for Smart Flush
      final preview = _buildLocalPreview(
        id: i,
        startOffset: chunk.start,
        endOffset: chunk.end,
        wordCount: chunk.wordCount,
        hash: hash,
        rawText: chunk.text,
      );
      nextBoxes.add(preview);
    }

    _boxes = nextBoxes;
    final totalWordsNow = _boxes.fold<int>(0, (sum, b) => sum + b.wordCount);
    final dirtyWords = _dirtyWords;

    String status;
    if (_aiBlocked) {
      status = 'Zero-Knowledge: tắt AI';
    } else if (_isIndexing) {
      status = 'Đang dán nhãn hộp...';
    } else if (_boxes.isEmpty) {
      status = 'Chưa có nội dung';
    } else if (dirtyWords == 0) {
      status = 'Đã đồng bộ chỉ mục (0 token chờ)';
    } else if (!_autoMode) {
      status = 'Chờ bấm cập nhật ($dirtyWords từ mới)';
    } else if (dirtyWords < minBatchWords) {
      status = 'Đang gom $dirtyWords/$minBatchWords từ...';
    } else {
      status = 'Sẵn sàng chốt lô ($dirtyWords từ)';
    }

    // Throttle noisy UI rebuilds during rapid typing/dictation so cards stay steady.
    final significantChange =
        _boxes.length != _lastEmittedBoxCount ||
        (totalWordsNow - _lastEmittedWords).abs() >= 12 ||
        dirtyWords == 0 ||
        _boxes.isEmpty;
    if (significantChange) {
      _lastEmittedWords = totalWordsNow;
      _lastEmittedBoxCount = _boxes.length;
      _emitSnapshot(statusMessage: status);
    }

    if (triggerAutoFlush && dirtyWords > 0) {
      _scheduleAutoFlush(immediateIfHardCap: dirtyWords >= maxBufferWords);
    }
  }

  void _scheduleAutoFlush({required bool immediateIfHardCap}) {
    final dirtyWords = _dirtyWords;
    if (dirtyWords < minBatchWords && !immediateIfHardCap) return;

    final now = DateTime.now();
    final elapsed = _lastAiCallAt == null
        ? minAutoCooldown
        : now.difference(_lastAiCallAt!);

    if (immediateIfHardCap && elapsed >= minAutoCooldown && !_isIndexing) {
      _debounceTimer?.cancel();
      unawaited(flushNow());
      return;
    }

    // Cooldown gate to prevent spamming API when user types/dictates quickly
    if (elapsed < minAutoCooldown) {
      if (!_flushQueuedAfterCooldown) {
        _flushQueuedAfterCooldown = true;
        final wait = minAutoCooldown - elapsed;
        _cooldownTimer?.cancel();
        _cooldownTimer = Timer(wait, () {
          _flushQueuedAfterCooldown = false;
          if (_disposed || !_autoMode || _aiBlocked) return;
          if (_dirtyWords >= minBatchWords) {
            unawaited(flushNow());
          }
        });
      }
      return;
    }

    // Natural pause debounce (5s after user stops typing/speaking)
    _debounceTimer?.cancel();
    _debounceTimer = Timer(pauseDebounce, () {
      if (_disposed || !_autoMode || _aiBlocked || _isIndexing) return;
      if (_dirtyWords >= minBatchWords) {
        unawaited(flushNow());
      }
    });
  }

  Future<void> _runBatchIndexing(List<IndexBox> dirtyQueue) async {
    if (dirtyQueue.isEmpty) return;

    final batch = dirtyQueue.take(maxBoxesPerBatch).toList();
    final batchIds = batch.map((b) => b.id).toSet();

    _isIndexing = true;
    _lastAiCallAt = DateTime.now();
    _boxes = _boxes
        .map((b) => batchIds.contains(b.id)
            ? b.copyWith(state: IndexBoxState.indexing)
            : b)
        .toList();
    _emitSnapshot(
      statusMessage: 'Đang dán nhãn lô ${batch.length} hộp...',
      clearError: true,
    );

    try {
      final batchCfg = await LiveIndexPromptLoader.load('batchIndex');

      // Strict incremental payload:
      // 1) previousSummary (1-2 sentences)
      // 2) recentContext (compact label + gist of prior indexed boxes ONLY)
      // 3) existingPlans (deduped plans already extracted)
      // 4) newBlocks (ONLY new/dirty blocks + tiny 120-char overlap tail for continuity)
      final newBlocks = batch.map((b) {
        final prevIdx = b.id - 1;
        String? overlapTail;
        if (prevIdx >= 0 && prevIdx < _boxes.length) {
          final prevText = _boxes[prevIdx].rawText.trim();
          if (prevText.isNotEmpty) {
            overlapTail = prevText.length > 120
                ? prevText.substring(prevText.length - 120)
                : prevText;
          }
        }
        final snippet = b.rawText.length > 4500
            ? '${b.rawText.substring(0, 4500)}...'
            : b.rawText;
        return {
          'id': b.id,
          if (overlapTail != null) 'overlapTail': overlapTail,
          'text': snippet,
        };
      }).toList();

      final recentContext = _boxes
          .where((b) => b.isAiIndexed && !batchIds.contains(b.id))
          .toList()
          .reversed
          .take(12)
          .toList()
          .reversed
          .map((b) => {
                'id': b.id,
                'label': b.label,
                'gist': b.gist,
              })
          .toList();

      final existingPlans = _collectDeduplicatedPlans(
        excludeBoxIds: batchIds,
        limit: maxExistingPlansContext,
      );

      final userPrompt = jsonEncode({
        if (_globalSummary.trim().isNotEmpty) 'previousSummary': _globalSummary.trim(),
        if (recentContext.isNotEmpty) 'recentContext': recentContext,
        if (existingPlans.isNotEmpty) 'existingPlans': existingPlans,
        'newBlocks': newBlocks,
      });

      final usedEstimate = _estimateTokens(batchCfg.system) + _estimateTokens(userPrompt);
      final naiveEstimate = _estimateTokens(_lastRawDoc) + _estimateTokens(batchCfg.system) + 120;
      final savedEstimate = (naiveEstimate - usedEstimate).clamp(0, naiveEstimate);

      final rawResponse = await _aiService.sendMessageGroq(
        userPrompt,
        systemPrompt: batchCfg.system,
        maxTokens: batchCfg.maxTokens,
        temperature: batchCfg.temperature,
        jsonMode: true,
      );

      if (_disposed) return;

      var parsed = _validateParsedIndex(_extractJsonObject(rawResponse), batch);
      var usedRaw = rawResponse;

      // Single deterministic JSON repair retry if output was malformed or incomplete
      if (parsed == null) {
        final preview = rawResponse.replaceAll(RegExp(r'\s+'), ' ').trim();
        debugPrint(
          'LiveIndexService primary parse failed (len=${rawResponse.length}). Raw: ${preview.length > 350 ? preview.substring(0, 350) : preview}',
        );
        final repairCfg = await LiveIndexPromptLoader.load('repairJson');
        final repairedRaw = await _aiService.sendMessageGroq(
          rawResponse,
          systemPrompt: repairCfg.system,
          maxTokens: repairCfg.maxTokens,
          temperature: repairCfg.temperature,
          jsonMode: true,
        );
        if (_disposed) return;
        parsed = _validateParsedIndex(_extractJsonObject(repairedRaw), batch);
        if (parsed == null) usedRaw = repairedRaw;
      }

      final parsedBoxes = <int, Map<String, dynamic>>{};

      if (parsed != null) {
        final summary = parsed['summary']?.toString().trim();
        if (summary != null && summary.isNotEmpty) {
          _globalSummary = summary;
        }
        final list = _extractBoxList(parsed);
        if (list != null) {
          for (var idx = 0; idx < list.length; idx++) {
            final item = list[idx];
            if (item is! Map<String, dynamic>) continue;
            final id = _parseBoxId(item['id']);
            if (id != null && batchIds.contains(id)) {
              parsedBoxes[id] = item;
            } else if (idx < batch.length) {
              // Model re-indexed IDs (e.g. returned 0,1 instead of 2,3):
              // map safely by position so valid extracted data is never discarded!
              final targetId = batch[idx].id;
              parsedBoxes.putIfAbsent(targetId, () => item);
            }
          }
        }
      }

      // Apply AI labels back onto matching boxes, dedupe todos, and populate hash cache.
      // CRITICAL: Never mark a block clean if the AI omitted it—keep it dirtyWaiting
      // so the next run/manual click retries it instead of silently staying local!
      var appliedCount = 0;
      _boxes = _boxes.map((b) {
        if (!batchIds.contains(b.id)) return b;
        final data = parsedBoxes[b.id];
        if (data == null) {
          return b.copyWith(state: IndexBoxState.dirtyWaiting);
        }
        appliedCount++;

        final label = (data['label']?.toString().trim().isNotEmpty ?? false)
            ? data['label'].toString().trim()
            : b.label;
        final gist = (data['gist']?.toString().trim().isNotEmpty ?? false)
            ? data['gist'].toString().trim()
            : b.gist;
        final aiTags = (data['tags'] as List?)
                ?.map((e) => e.toString().trim().replaceAll('#', '').toLowerCase())
                .where((e) => e.isNotEmpty && e.length <= 22)
                .take(3)
                .toList() ??
            b.tags;
        final aiTodos = (data['todos'] as List?)
                ?.map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .take(maxTodosPerBox)
                .toList() ??
            const <String>[];

        final mergedTodos = _dedupeTodos(
          aiTodos.isNotEmpty ? aiTodos : b.todos,
          existingAgainst: existingPlans,
        );

        final indexed = b.copyWith(
          label: label,
          gist: gist,
          tags: aiTags,
          todos: mergedTodos,
          isAiIndexed: true,
          state: IndexBoxState.clean,
        );
        _hashCache[indexed.contentHash] = indexed;
        return indexed;
      }).toList();

      _aiCallCount += 1;
      _tokensUsed += usedEstimate;
      _tokensSaved += savedEstimate;
      _lastUpdated = DateTime.now();

      await _saveCache();

      final aiDone = _boxes.where((b) => b.isAiIndexed).length;
      final remainingDirty = _boxes
          .where((b) => !b.isAiIndexed && b.rawText.trim().isNotEmpty)
          .length;

      final rawSnippet = usedRaw.replaceAll(RegExp(r'\s+'), ' ').trim();
      final shortRaw = rawSnippet.isEmpty
          ? 'rỗng'
          : (rawSnippet.length > 90 ? '${rawSnippet.substring(0, 90)}…' : rawSnippet);

      _emitSnapshot(
        statusMessage: remainingDirty > 0
            ? 'Đã AI $aiDone/${_boxes.length} hộp (bấm Cập nhật xử lý tiếp)'
            : 'Đã AI đủ $aiDone/${_boxes.length} hộp',
        errorMessage: appliedCount == 0
            ? 'AI trả về thiếu dữ liệu hộp ($shortRaw).'
            : null,
        clearError: appliedCount > 0,
      );
    } catch (e) {
      // Fall back safely to local preview without losing user data
      _boxes = _boxes
          .map((b) => batchIds.contains(b.id)
              ? b.copyWith(state: IndexBoxState.dirtyWaiting)
              : b)
          .toList();
      _emitSnapshot(
        statusMessage: 'Đang dùng chỉ mục local (0 token)',
        errorMessage: _friendlyError(e),
      );
    } finally {
      _isIndexing = false;
      if (!_disposed) {
        _emitSnapshot();
      }
    }
  }

  void _emitSnapshot({String? statusMessage, String? errorMessage, bool clearError = false}) {
    if (_disposed) return;

    final totalWords = _boxes.fold<int>(0, (sum, b) => sum + b.wordCount);
    final dirtyBoxes = _boxes.where((b) => b.state != IndexBoxState.clean).toList();
    final dirtyWords = dirtyBoxes.fold<int>(0, (sum, b) => sum + b.wordCount);

    final todos = <IndexedTodoItem>[];
    for (final box in _boxes) {
      for (final t in box.todos) {
        final range = _resolveTodoLineOffset(box, t);
        todos.add(
          IndexedTodoItem(
            text: t,
            boxId: box.id,
            startOffset: range.start,
            endOffset: range.end,
            fromAi: box.isAiIndexed,
            isCompleted: _completedTodoKeys.contains(_todoCompletionKey(t)),
          ),
        );
      }
    }

    final superBoxes = _boxes.length > superBoxTriggerCount
        ? _buildSuperBoxes(_boxes)
        : const <IndexSuperBox>[];

    final prev = snapshot.value;
    snapshot.value = prev.copyWith(
      boxes: List.unmodifiable(_boxes),
      superBoxes: List.unmodifiable(superBoxes),
      globalSummary: _globalSummary,
      todos: List.unmodifiable(todos),
      totalWords: totalWords,
      dirtyWordCount: dirtyWords,
      dirtyBoxCount: dirtyBoxes.length,
      minBatchWords: minBatchWords,
      aiCallCount: _aiCallCount,
      estimatedTokensUsed: _tokensUsed,
      estimatedTokensSaved: _tokensSaved,
      isIndexing: _isIndexing,
      autoMode: _autoMode,
      lastUpdated: _lastUpdated,
      statusMessage: statusMessage ?? prev.statusMessage,
      errorMessage: errorMessage,
      clearError: clearError,
    );
  }

  // === Tier-0 Chunker ===

  List<({int start, int end, String text, int wordCount})> _chunkDocument(String raw) {
    final trimmed = raw.trimRight();
    if (trimmed.trim().isEmpty) return const [];

    final paragraphs = <_Span>[];
    var cursor = 0;
    final len = trimmed.length;

    while (cursor < len) {
      final nextBreak = trimmed.indexOf('\n', cursor);
      final lineEnd = nextBreak == -1 ? len : nextBreak;
      final line = trimmed.substring(cursor, lineEnd);
      if (line.trim().isNotEmpty) {
        paragraphs.add(_Span(cursor, lineEnd, line, _countWords(line)));
      }
      cursor = nextBreak == -1 ? len : nextBreak + 1;
    }

    if (paragraphs.isEmpty) return const [];

    final chunks = <({int start, int end, String text, int wordCount})>[];
    var chunkStart = paragraphs.first.start;
    var chunkEnd = paragraphs.first.end;
    var chunkWords = 0;
    final buffer = StringBuffer();

    void flushChunk() {
      final text = buffer.toString().trim();
      if (text.isNotEmpty) {
        chunks.add((
          start: chunkStart,
          end: chunkEnd,
          text: text,
          wordCount: _countWords(text),
        ));
      }
      buffer.clear();
      chunkWords = 0;
    }

    for (final p in paragraphs) {
      // Split very long single-paragraph transcripts (e.g. continuous voice dictation
      // with no newlines) into clean word-boundary segments so boxes stay ~targetBoxWords.
      if (p.wordCount > maxBoxWords) {
        if (buffer.isNotEmpty) {
          flushChunk();
        }
        final wordMatches = _wordRegex.allMatches(p.text).toList();
        var wStart = 0;
        while (wStart < wordMatches.length) {
          final wEnd = (wStart + targetBoxWords < wordMatches.length)
              ? wStart + targetBoxWords
              : wordMatches.length;
          final charStart = p.start + wordMatches[wStart].start;
          final charEnd = p.start + wordMatches[wEnd - 1].end;
          final slice = p.text.substring(
            wordMatches[wStart].start,
            wordMatches[wEnd - 1].end,
          );
          chunks.add((
            start: charStart,
            end: charEnd,
            text: slice,
            wordCount: wEnd - wStart,
          ));
          wStart = wEnd;
        }
        continue;
      }

      final isHeading = _headingRegex.hasMatch(p.text);
      final shouldBreakBeforeHeading =
          isHeading && chunkWords >= (minBatchWords * 0.6);
      final wouldExceedMax =
          chunkWords > 0 && (chunkWords + p.wordCount > maxBoxWords);
      final reachedTarget =
          chunkWords >= targetBoxWords && p.wordCount >= 18;

      if (buffer.isNotEmpty &&
          (shouldBreakBeforeHeading || wouldExceedMax || reachedTarget)) {
        flushChunk();
        chunkStart = p.start;
      }

      if (buffer.isEmpty) {
        chunkStart = p.start;
      } else {
        buffer.write('\n');
      }
      buffer.write(p.text);
      chunkEnd = p.end;
      chunkWords += p.wordCount;
    }

    if (buffer.isNotEmpty) {
      flushChunk();
    }

    return chunks;
  }

  // === Tier-1 Local Preview (0 Token) ===

  IndexBox _buildLocalPreview({
    required int id,
    required int startOffset,
    required int endOffset,
    required int wordCount,
    required String hash,
    required String rawText,
  }) {
    final lines = rawText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    String label = 'Đoạn ${id + 1}';
    String gist = '';
    final tags = <String>{};
    final todos = <String>{};

    for (final line in lines) {
      final headingMatch = _headingRegex.firstMatch(line);
      if (headingMatch != null && label == 'Đoạn ${id + 1}') {
        label = _truncateWords(headingMatch.group(1)!.trim(), 7);
        continue;
      }

      final todoMatch = _todoLineRegex.firstMatch(line);
      if (todoMatch != null) {
        final t = todoMatch.group(1)!.trim();
        if (t.isNotEmpty) {
          todos.add(t);
          tags.add('todo');
        }
        continue;
      }

      for (final actionMatch in _actionKeywordRegex.allMatches(line)) {
        final t = actionMatch.group(1)?.trim() ?? '';
        if (t.length >= 6) {
          todos.add(_truncateChars(t, 90));
          tags.add('kế-hoạch');
          if (todos.length >= 8) break;
        }
      }
    }

    if (label == 'Đoạn ${id + 1}' && lines.isNotEmpty) {
      label = _truncateWords(lines.first.replaceAll(RegExp(r'^[-*•#\s]+'), ''), 6);
    }

    final firstProse = lines.firstWhere(
      (l) => !_headingRegex.hasMatch(l),
      orElse: () => lines.isNotEmpty ? lines.first : '',
    );
    gist = _truncateChars(firstProse, 110);

    return IndexBox(
      id: id,
      startOffset: startOffset,
      endOffset: endOffset,
      wordCount: wordCount,
      contentHash: hash,
      rawText: rawText,
      label: label.isEmpty ? 'Đoạn ${id + 1}' : label,
      gist: gist,
      tags: tags.take(3).toList(),
      todos: todos.take(8).toList(),
      isAiIndexed: false,
      state: IndexBoxState.dirtyWaiting,
    );
  }

  // === Tier-2 Super-Box Builder ===

  List<IndexSuperBox> _buildSuperBoxes(List<IndexBox> boxes) {
    final result = <IndexSuperBox>[];
    for (var i = 0; i < boxes.length; i += superBoxGroupSize) {
      final group = boxes.skip(i).take(superBoxGroupSize).toList();
      if (group.isEmpty) continue;
      final tags = <String>{};
      var words = 0;
      var todoCount = 0;
      for (final b in group) {
        tags.addAll(b.tags);
        words += b.wordCount;
        todoCount += b.todos.length;
      }
      final chapterIdx = i ~/ superBoxGroupSize;
      result.add(
        IndexSuperBox(
          id: chapterIdx,
          label: 'Mục ${group.first.id + 1}–${group.last.id + 1}: ${group.first.label}',
          gist: group.map((b) => b.label).take(3).join(' · '),
          boxIds: group.map((b) => b.id).toList(),
          tags: tags.take(4).toList(),
          startOffset: group.first.startOffset,
          endOffset: group.last.endOffset,
          totalWords: words,
          todoCount: todoCount,
        ),
      );
    }
    return result;
  }

  // === Local Lazy Ranker (0 Token) ===

  List<IndexBox> _rankBoxesLocally(String query, List<IndexBox> boxes) {
    final qFolded = _foldVietnamese(query).trim();
    final qTokens = qFolded
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 2)
        .toSet();

    if (qTokens.isEmpty) {
      return boxes.take(4).toList();
    }

    final scored = boxes.map((b) {
      final labelText = _foldVietnamese(b.label);
      final tagsText = _foldVietnamese(b.tags.join(' '));
      final bodyMetaText = _foldVietnamese('${b.gist} ${b.todos.join(' ')}');
      var score = 0;

      if (qFolded.length >= 4) {
        if (labelText.contains(qFolded)) score += 8;
        if (bodyMetaText.contains(qFolded)) score += 5;
      }

      for (final token in qTokens) {
        if (labelText.contains(token)) score += 4;
        if (tagsText.contains(token)) score += 3;
        if (bodyMetaText.contains(token)) score += 2;
      }
      // Small boost for boxes with todos when user asks about action plans
      if (b.todos.isNotEmpty &&
          (qTokens.contains('lam') ||
              qTokens.contains('ke') ||
              qTokens.contains('hoach') ||
              qTokens.contains('todo'))) {
        score += 2;
      }
      return (box: b, score: score);
    }).toList();

    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      if (cmp != 0) return cmp;
      return a.box.id.compareTo(b.box.id);
    });

    final matches = scored.where((e) => e.score > 0).map((e) => e.box).toList();
    if (matches.isNotEmpty) return matches;
    // Fallback: spread across start, middle, and end so summary covers whole note
    if (boxes.length <= 4) return boxes;
    return [
      boxes.first,
      boxes[boxes.length ~/ 3],
      boxes[(boxes.length * 2) ~/ 3],
      boxes.last,
    ];
  }

  // === Cache Persistence (reusing existing local SQLite ai_settings table) ===

  String get _cacheKey => 'live_index_${_noteId ?? ''}';

  Future<void> _loadCache(String noteId) async {
    try {
      final raw = await _dbService.getAiSetting('live_index_$noteId');
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) return;
      _globalSummary = data['summary']?.toString() ?? '';
      _aiCallCount = (data['aiCallCount'] as num?)?.toInt() ?? 0;
      _tokensUsed = (data['tokensUsed'] as num?)?.toInt() ?? 0;
      _tokensSaved = (data['tokensSaved'] as num?)?.toInt() ?? 0;
      final completedList = data['completedTodos'];
      if (completedList is List) {
        _completedTodoKeys = completedList
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet();
      }
      final list = data['boxes'];
      if (list is List) {
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final box = IndexBox.fromPersistedJson(item);
            if (box.contentHash.isNotEmpty) {
              _hashCache[box.contentHash] = box;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('LiveIndexService loadCache error: $e');
    }
  }

  Future<void> _saveCache() async {
    if (_noteId == null || _noteId!.isEmpty) return;
    try {
      final payload = jsonEncode({
        'summary': _globalSummary,
        'aiCallCount': _aiCallCount,
        'tokensUsed': _tokensUsed,
        'tokensSaved': _tokensSaved,
        'completedTodos': _completedTodoKeys.toList(),
        'boxes': _boxes.where((b) => b.isAiIndexed).map((b) => b.toPersistedJson()).toList(),
      });
      await _dbService.saveAiSetting(_cacheKey, payload);
    } catch (e) {
      debugPrint('LiveIndexService saveCache error: $e');
    }
  }

  // === Small Pure Helpers ===

  static int _countWords(String text) => _wordRegex.allMatches(text).length;

  static int _estimateTokens(String text) => (text.length / 3.4).ceil();

  static String _normalizeForHash(String text) =>
      text.trim().replaceAll(RegExp(r'\s+'), ' ');

  static String _fnv1aHash(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static double _estimateDiffRatio(String a, String b) {
    if (a == b) return 0.0;
    final lenA = a.length;
    final lenB = b.length;
    final maxLen = lenA > lenB ? lenA : lenB;
    if (maxLen == 0) return 0.0;
    final lengthDelta = (lenA - lenB).abs() / maxLen;
    if (lengthDelta >= diffThresholdRatio) return lengthDelta;

    final setA = a.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();
    final setB = b.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();
    if (setA.isEmpty && setB.isEmpty) return 0.0;
    final intersection = setA.intersection(setB).length;
    final union = setA.union(setB).length;
    final jaccardDiff = 1.0 - (intersection / union);
    return jaccardDiff > lengthDelta ? jaccardDiff : lengthDelta;
  }

  static int? _parseBoxId(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  static List<dynamic>? _extractBoxList(Map<String, dynamic> parsed) {
    final direct = parsed['boxes'] ?? parsed['blocks'] ?? parsed['items'] ?? parsed['results'];
    if (direct is List) return direct;
    // Handle single-box object returned at root level
    if (parsed.containsKey('label') || parsed.containsKey('gist') || parsed.containsKey('todos')) {
      return [parsed];
    }
    return null;
  }

  static Map<String, dynamic>? _validateParsedIndex(
    Map<String, dynamic>? parsed,
    List<IndexBox> batch,
  ) {
    if (parsed == null) return null;
    final list = _extractBoxList(parsed);
    if (list == null || list.isEmpty) return null;
    final hasValidObject = list.any((item) => item is Map<String, dynamic>);
    return hasValidObject ? parsed : null;
  }

  List<String> _collectDeduplicatedPlans({
    Set<int> excludeBoxIds = const {},
    int limit = maxExistingPlansContext,
  }) {
    final collected = <String>[];
    for (final b in _boxes) {
      if (excludeBoxIds.contains(b.id)) continue;
      for (final t in b.todos) {
        if (!_isNearDuplicateTodo(t, collected)) {
          collected.add(t);
          if (collected.length >= limit) return collected;
        }
      }
    }
    return collected;
  }

  static List<String> _dedupeTodos(
    List<String> candidates, {
    List<String> existingAgainst = const [],
  }) {
    final result = <String>[];
    for (final item in candidates) {
      final clean = item.trim();
      if (clean.length < 4) continue;
      if (_isNearDuplicateTodo(clean, existingAgainst)) continue;
      if (_isNearDuplicateTodo(clean, result)) continue;
      result.add(clean);
      if (result.length >= maxTodosPerBox) break;
    }
    return result;
  }

  static String _todoCompletionKey(String text) =>
      _foldVietnamese(text).replaceAll(RegExp(r'\s+'), ' ').trim();

  static ({int start, int end}) _resolveTodoLineOffset(IndexBox box, String todoText) {
    final raw = box.rawText;
    if (raw.isEmpty) return (start: box.startOffset, end: box.endOffset);

    final todoTokens = _foldVietnamese(todoText)
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.length >= 2)
        .toSet();
    if (todoTokens.isEmpty) return (start: box.startOffset, end: box.endOffset);

    var bestScore = 0.0;
    var bestStart = box.startOffset;
    var bestEnd = box.endOffset;
    var cursor = 0;

    while (cursor < raw.length) {
      final nl = raw.indexOf('\n', cursor);
      final lineEnd = nl == -1 ? raw.length : nl;
      final line = raw.substring(cursor, lineEnd);
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        final lineTokens = _foldVietnamese(trimmed)
            .split(RegExp(r'[^a-z0-9]+'))
            .where((t) => t.length >= 2)
            .toSet();
        if (lineTokens.isNotEmpty) {
          final inter = todoTokens.intersection(lineTokens).length;
          if (inter > 0) {
            // Favor lines where most todo words appear (handles typo fixes cleanly)
            final recall = inter / todoTokens.length;
            final precision = inter / lineTokens.length;
            final score = (recall * 0.7) + (precision * 0.3);
            if (score > bestScore) {
              bestScore = score;
              final leadingSpaces = line.indexOf(trimmed);
              bestStart = box.startOffset + cursor + (leadingSpaces >= 0 ? leadingSpaces : 0);
              bestEnd = bestStart + trimmed.length;
            }
          }
        }
      }
      cursor = nl == -1 ? raw.length : nl + 1;
    }

    if (bestScore >= 0.25) {
      return (start: bestStart, end: bestEnd);
    }
    return (start: box.startOffset, end: box.endOffset);
  }

  static bool _isNearDuplicateTodo(String candidate, List<String> pool) {
    final normC = _foldVietnamese(candidate);
    final tokensC = normC.split(RegExp(r'[^a-z0-9]+')).where((t) => t.length >= 2).toSet();
    if (tokensC.isEmpty) return true;
    for (final existing in pool) {
      final normE = _foldVietnamese(existing);
      if (normC == normE) return true;
      final tokensE = normE.split(RegExp(r'[^a-z0-9]+')).where((t) => t.length >= 2).toSet();
      if (tokensE.isEmpty) continue;
      final inter = tokensC.intersection(tokensE).length;
      final union = tokensC.union(tokensE).length;
      if (union > 0 && (inter / union) >= 0.72) return true;
    }
    return false;
  }

  static Map<String, dynamic>? _extractJsonObject(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'```json', caseSensitive: false), '')
        .replaceAll('```', '')
        .trim();
    final start = cleaned.indexOf('{');
    final end = cleaned.lastIndexOf('}');
    if (start == -1 || end == -1 || end <= start) return null;
    try {
      final decoded = jsonDecode(cleaned.substring(start, end + 1));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      return null;
    }
    return null;
  }

  static String _truncateWords(String text, int maxWords) {
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length <= maxWords) return words.join(' ');
    return '${words.take(maxWords).join(' ')}…';
  }

  static String _truncateChars(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars).trimRight()}…';
  }

  static String _foldVietnamese(String input) {
    var s = input.toLowerCase();
    const groups = <String, String>{
      'a': 'àáạảãâầấậẩẫăằắặẳẵ',
      'e': 'èéẹẻẽêềếệểễ',
      'i': 'ìíịỉĩ',
      'o': 'òóọỏõôồốộổỗơờớợởỡ',
      'u': 'ùúụủũưừứựửữ',
      'y': 'ỳýỵỷỹ',
      'd': 'đ',
    };
    groups.forEach((ascii, chars) {
      for (final rune in chars.runes) {
        s = s.replaceAll(String.fromCharCode(rune), ascii);
      }
    });
    return s;
  }

  static String _friendlyError(Object e) {
    final msg = e.toString();
    debugPrint('LiveIndexService error: $msg');
    if (msg.contains('API Key') || msg.contains('apiKey')) {
      return 'Chưa cấu hình Groq API Key — đang dùng chỉ mục local.';
    }
    if (msg.contains('Unable to load asset') || msg.contains('live_index_prompts.json')) {
      return 'Chưa nạp file prompt JSON — hãy tắt mở lại app (full restart).';
    }
    if (msg.contains('429') || msg.contains('rate_limit')) {
      return 'Groq chạm giới hạn tốc độ (429) — đợi vài giây rồi bấm Cập nhật.';
    }
    if (msg.contains('400')) {
      return 'Lỗi định dạng request AI (400) — đang giữ chỉ mục local.';
    }
    return 'Không gọi được AI lúc này — đang giữ chỉ mục local.';
  }
}

class _Span {
  final int start;
  final int end;
  final String text;
  final int wordCount;

  const _Span(this.start, this.end, this.text, this.wordCount);
}
