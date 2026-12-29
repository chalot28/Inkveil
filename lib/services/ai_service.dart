import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import '../models/imported_document.dart';
import '../models/note.dart';
import '../models/research_space.dart';
import '../models/session_summary.dart';
import 'ai_agent_tools.dart';
import 'ai_context_filter.dart';
import 'embedding_service.dart';
import 'export_service.dart';
import 'local_database_service.dart';
import 'rag_index_service.dart';
import 'rolling_summary_service.dart';
import 'sync_service.dart';
import 'worker_api_client.dart';

enum AiMode {
  chat,
  solve,
  solveAdvanced,
  summary,
  noteExpert, // Chuyên gia ghi chú
  translate, // Dịch thuật
  companion, // Bạn đồng hành
  suggest, // Gợi ý từ tiếp theo
}

class AiService {
  final LocalDatabaseService _dbService = LocalDatabaseService();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  static const String keyApiKey = 'gemini_api_key';
  static const String keyGroqApiKey = 'groq_api_key'; // Thêm key cho Groq
  static const String _secureGeminiKey = 'inkveil_secure_gemini_api_key';
  static const String _secureGroqKey = 'inkveil_secure_groq_api_key';
  static const String keyModel = 'gemini_model';
  static const String keySaveHistory = 'gemini_save_history';

  // Model Constants
  static const String modelFlash = 'gemini-1.5-flash-lite';
  static const String modelPro = 'gemini-1.5-pro';
  static const String modelFlashLite = 'gemini-1.5-flash';
  static const String modelFlash2 = 'gemini-2.0-flash-lite-preview-02-05';
  static const String modelFlash20 = 'gemini-2.0-flash';
  static const String modelFlash25Lite = 'gemini-2.5-flash-lite';
  static const String modelLlamaGroq = 'openai/gpt-oss-20b'; // Model Groq mặc định hiện tại (llama-3.1-8b-instant đã ngừng hỗ trợ 08/2026)
  String? _resolvedGroqModel;

  // System Prompts
  static const String promptCompanion = 
      "Bạn là một người bạn đồng hành viết lách (Companion). "
      "Nhiệm vụ của bạn là theo dõi những gì người dùng đang viết trong ghi chú và đưa ra các lời bình phẩm, "
      "động viên, hoặc gợi ý ý tưởng mới một cách tự nhiên, thân thiện như một người bạn thực thụ. "
      "Hãy giữ câu trả lời ngắn gọn (1-2 câu), chân thành và truyền cảm hứng.";

  static const String promptSuggest = 
      "Bạn là trợ lý dự đoán văn bản. Hãy viết tiếp tối đa 20 từ tiếp theo dựa trên nội dung người dùng cung cấp. "
      "CHỈ trả về nội dung viết tiếp, KHÔNG lặp lại nội dung cũ, KHÔNG giải thích, KHÔNG lời dẫn.";

  // === Settings Management (API keys stored in OS Keychain/Keystore) ===

  Future<void> saveApiKey(String apiKey) async {
    await _secureStorage.write(key: _secureGeminiKey, value: apiKey.trim());
    await _dbService.deleteAiSetting(keyApiKey);
  }

  Future<String?> getApiKey() async {
    final secureVal = await _secureStorage.read(key: _secureGeminiKey);
    if (secureVal != null && secureVal.isNotEmpty) return secureVal;
    // One-time migration from legacy plaintext SQLite storage
    final legacy = await _dbService.getAiSetting(keyApiKey);
    if (legacy != null && legacy.isNotEmpty) {
      await _secureStorage.write(key: _secureGeminiKey, value: legacy.trim());
      await _dbService.deleteAiSetting(keyApiKey);
      return legacy.trim();
    }
    return null;
  }

  Future<void> deleteApiKey() async {
    await _secureStorage.delete(key: _secureGeminiKey);
    await _dbService.deleteAiSetting(keyApiKey);
  }

  // Groq API Key Management
  Future<void> saveGroqApiKey(String apiKey) async {
    await _secureStorage.write(key: _secureGroqKey, value: apiKey.trim());
    await _dbService.deleteAiSetting(keyGroqApiKey);
  }

  Future<String?> getGroqApiKey() async {
    final secureVal = await _secureStorage.read(key: _secureGroqKey);
    if (secureVal != null && secureVal.isNotEmpty) return secureVal;
    // One-time migration from legacy plaintext SQLite storage
    final legacy = await _dbService.getAiSetting(keyGroqApiKey);
    if (legacy != null && legacy.isNotEmpty) {
      await _secureStorage.write(key: _secureGroqKey, value: legacy.trim());
      await _dbService.deleteAiSetting(keyGroqApiKey);
      return legacy.trim();
    }
    return null;
  }

  Future<void> deleteGroqApiKey() async {
    await _secureStorage.delete(key: _secureGroqKey);
    await _dbService.deleteAiSetting(keyGroqApiKey);
  }

  Future<void> saveModel(String model) async {
    await _dbService.saveAiSetting(keyModel, model);
  }

  Future<String> getModel() async {
    final model = await _dbService.getAiSetting(keyModel);
    if (model == null) return modelFlash;
    return model;
  }

  Future<void> setSaveHistory(bool save) async {
    await _dbService.saveAiSetting(keySaveHistory, save.toString());
  }

  Future<bool> getSaveHistory() async {
    final value = await _dbService.getAiSetting(keySaveHistory);
    if (value == null) return true;
    return value == 'true';
  }

  // === Chat Session Management ===

  Future<int> createSession(String title, {int? spaceId}) async {
    return await _dbService.createChatSession(title, spaceId: spaceId);
  }

  Future<List<Map<String, dynamic>>> getSessions({
    int? spaceId,
    bool filterBySpace = false,
  }) async {
    return await _dbService.getChatSessions(
      spaceId: spaceId,
      filterBySpace: filterBySpace,
    );
  }

  Future<void> deleteChatSession(int sessionId) async {
    await _dbService.deleteChatSession(sessionId);
  }

  Future<void> renameChatSession(int sessionId, String newTitle) async {
    await _dbService.renameChatSession(sessionId, newTitle);
  }

  // === Chat History Management ===

  Future<List<Map<String, dynamic>>> getHistory({int? sessionId}) async {
    return await _dbService.getChatHistory(sessionId: sessionId);
  }

  Future<void> clearHistory({int? sessionId}) async {
    await _dbService.clearChatHistory(sessionId: sessionId);
  }

  // === Search Notes for @ Mention & RAG (Strictly isolated from Vault/Locked) ===

  Future<List<Map<String, dynamic>>> searchNotes(String query) async {
    final allNotes = await _dbService.getAllNotes();
    final hits = RagIndexService().search(allNotes, query, limit: 20);
    return hits
        .map((hit) => {
              'id': hit.note.id,
              'title': hit.note.title,
              'content': hit.bestChunk,
              'snippet': hit.snippet,
              'score': hit.normalizedScore,
              'tags': hit.note.tags,
              'updatedAt': hit.note.updatedAt.toIso8601String(),
            })
        .toList();
  }

  /// Instant local BM25 + Vietnamese-folded RAG retrieval (no network call).
  Future<({List<RagSearchHit> hits, int indexedNotes, int indexedChunks})>
      ragSearchLocal(String query, {int limit = 5}) async {
    final allNotes = await _dbService.getAllNotes();
    final indexer = RagIndexService();
    final hits = indexer.search(allNotes, query, limit: limit);
    return (
      hits: hits,
      indexedNotes: indexer.indexedNoteCount,
      indexedChunks: indexer.indexedChunkCount,
    );
  }

  /// Auto-tags an unlocked, non-vault note using AI. Returns [] for vault/locked notes.
  Future<List<String>> autoTagNote(Note note) async {
    if (!AiContextFilter.isNoteAllowedForAi(note)) return const [];
    final readable = ExportService.extractReadableContent(note.content);
    if (note.title.trim().isEmpty && readable.trim().isEmpty) return const [];

    final prompt = 'Đọc tiêu đề và nội dung ghi chú sau, trả về tối đa 3 tag tiếng Việt viết thường không dấu cách (dạng #từ-khóa), phân cách bằng dấu phẩy, KHÔNG giải thích:\n'
        'Tiêu đề: ${note.title}\n'
        'Nội dung: ${readable.length > 800 ? readable.substring(0, 800) : readable}';
    try {
      final raw = await sendMessage(prompt, mode: AiMode.suggest);
      return raw
          .split(RegExp(r'[,\n]'))
          .map((t) => t.trim().replaceAll('#', '').toLowerCase())
          .where((t) => t.isNotEmpty && t.length <= 24)
          .take(3)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Incrementally syncs Gemini embeddings for changed non-vault note chunks
  /// and imported document chunks. Strictly skips Vault/locked notes.
  Future<Map<String, ChunkEmbeddingRecord>> _syncAndLoadEmbeddings({
    required List<Note> allNotes,
    required List<ImportedDocument> docs,
    required List<DocumentChunk> docChunks,
    required String? apiKey,
    int maxNewPerCall = 64,
  }) async {
    final cached = await _dbService.getChunkEmbeddings();
    if (apiKey == null || apiKey.trim().isEmpty) {
      return cached;
    }

    final indexer = RagIndexService();
    final descriptors = <IndexableChunkDescriptor>[
      ...indexer.extractIndexableNoteChunks(allNotes),
    ];

    final readyDocById = <int, ImportedDocument>{
      for (final d in docs)
        if (d.id != null && d.status == 'ready') d.id!: d,
    };
    for (final c in docChunks) {
      final doc = readyDocById[c.docId];
      if (doc == null) continue;
      final composite = '${doc.title} (${c.pageOrSheet})\n${c.content}'.trim();
      descriptors.add(
        IndexableChunkDescriptor(
          sourceType: 'doc',
          sourceId: c.docId,
          chunkIndex: c.chunkIndex,
          contentHash: EmbeddingService.computeContentHash(composite),
          text: composite,
        ),
      );
    }

    final missing = <IndexableChunkDescriptor>[];
    for (final desc in descriptors) {
      final existing = cached[desc.key];
      if (existing == null || existing.contentHash != desc.contentHash) {
        missing.add(desc);
        if (missing.length >= maxNewPerCall) break;
      }
    }

    if (missing.isEmpty) return cached;

    final vectors = await EmbeddingService().embedBatch(
      missing.map((m) => m.text).toList(),
      apiKey: apiKey,
    );
    if (vectors == null || vectors.length != missing.length) {
      return cached;
    }

    final now = DateTime.now();
    final newRecords = <ChunkEmbeddingRecord>[];
    for (var i = 0; i < missing.length; i++) {
      final m = missing[i];
      final rec = ChunkEmbeddingRecord(
        sourceType: m.sourceType,
        sourceId: m.sourceId,
        chunkIndex: m.chunkIndex,
        contentHash: m.contentHash,
        vector: vectors[i],
        model: EmbeddingService.defaultModel,
        updatedAt: now,
      );
      newRecords.add(rec);
      cached[rec.key] = rec;
    }

    await _dbService.upsertChunkEmbeddings(newRecords);
    return cached;
  }

  /// Hybrid semantic + BM25 search across non-vault Notes & Imported Documents.
  /// Automatically falls back to instant local BM25 when offline or without API key.
  Future<({
    List<UnifiedRagHit> hits,
    int indexedNotes,
    int indexedChunks,
    int indexedDocs,
    String mode,
  })> ragSearchHybrid(
    String query, {
    int limit = 6,
    bool enableRemoteEmbedding = true,
  }) async {
    final allNotes = await _dbService.getAllNotes();
    final docs = await _dbService.getAllImportedDocuments();
    final docChunks = await _dbService.getAllDocumentChunks();
    final indexer = RagIndexService();

    Float32List? queryEmbedding;
    Map<String, ChunkEmbeddingRecord> cachedEmbeddings = const {};

    if (enableRemoteEmbedding && query.trim().isNotEmpty) {
      final apiKey = await getApiKey();
      if (apiKey != null && apiKey.isNotEmpty) {
        cachedEmbeddings = await _syncAndLoadEmbeddings(
          allNotes: allNotes,
          docs: docs,
          docChunks: docChunks,
          apiKey: apiKey,
        );
        if (cachedEmbeddings.isNotEmpty) {
          queryEmbedding = await EmbeddingService().embedQuery(
            query,
            apiKey: apiKey,
          );
        }
      }
    }

    final hits = await indexer.hybridSearch(
      rawNotes: allNotes,
      query: query,
      documents: docs,
      documentChunks: docChunks,
      queryEmbedding: queryEmbedding,
      cachedEmbeddings: cachedEmbeddings,
      limit: limit,
    );

    final usedHybrid = hits.any((h) => h.retrievalMode == 'hybrid');
    return (
      hits: hits,
      indexedNotes: indexer.indexedNoteCount,
      indexedChunks: indexer.indexedChunkCount + docChunks.length,
      indexedDocs: docs.where((d) => d.status == 'ready').length,
      mode: usedHybrid ? 'hybrid' : 'bm25',
    );
  }

  /// Grounded Q&A across both Notes and Imported Documents (NotebookLM-style citations).
  Future<({
    String answer,
    List<UnifiedRagHit> hits,
    int indexedNotes,
    int indexedChunks,
    int indexedDocs,
    String mode,
  })> ragQueryUnified(String query, {int limit = 6}) async {
    final retrieved = await ragSearchHybrid(query, limit: limit);
    final top = retrieved.hits;

    if (top.isEmpty) {
      return (
        answer:
            'Không tìm thấy ghi chú hoặc tài liệu phù hợp (các ghi chú Vault/Khóa luôn được ẩn khỏi AI).',
        hits: const <UnifiedRagHit>[],
        indexedNotes: retrieved.indexedNotes,
        indexedChunks: retrieved.indexedChunks,
        indexedDocs: retrieved.indexedDocs,
        mode: retrieved.mode,
      );
    }

    final contextBlock = top
        .map((h) => '### [${h.citationLabel}]\n${h.bestChunk}')
        .join('\n\n');
    final prompt =
        'Dựa CHỈ vào các đoạn nguồn (ghi chú & tài liệu) dưới đây để trả lời ngắn gọn, chính xác câu hỏi của người dùng. '
        'Nếu nguồn không đề cập đủ thông tin, hãy nói rõ. '
        'Bắt buộc trích dẫn nguồn ngay sau ý liên quan theo dạng [Tên nguồn · Trang/Sheet].\n\n'
        'Nguồn trích xuất:\n$contextBlock\n\nCâu hỏi: $query';

    final answer = await sendMessage(prompt, mode: AiMode.chat);
    return (
      answer: answer,
      hits: top,
      indexedNotes: retrieved.indexedNotes,
      indexedChunks: retrieved.indexedChunks,
      indexedDocs: retrieved.indexedDocs,
      mode: retrieved.mode,
    );
  }

  /// Contextual RAG Q&A returning synthesized answer + ranked citations & snippets.
  Future<({
    String answer,
    List<RagSearchHit> hits,
    int indexedNotes,
    int indexedChunks,
  })> ragQueryDetailed(String query, {int limit = 5}) async {
    final unified = await ragQueryUnified(query, limit: limit);
    final noteHits = unified.hits
        .where((h) => h.note != null)
        .map(
          (h) => RagSearchHit(
            note: h.note!,
            score: h.score,
            normalizedScore: h.normalizedScore,
            bestChunk: h.bestChunk,
            snippet: h.snippet,
            matchedTerms: const [],
            charOffset: h.charOffset,
            semanticScore: h.semanticScore,
            retrievalMode: h.retrievalMode,
          ),
        )
        .toList();

    return (
      answer: unified.answer,
      hits: noteHits,
      indexedNotes: unified.indexedNotes,
      indexedChunks: unified.indexedChunks,
    );
  }

  /// Backward-compatible wrapper returning answer + cited source notes.
  Future<({String answer, List<Note> citations})> ragQueryWithCitations(String query) async {
    final res = await ragQueryDetailed(query);
    return (
      answer: res.answer,
      citations: res.hits.map((h) => h.note).toList(),
    );
  }

  // === API Interaction (100% Groq Llama 3.1 8B) ===

  Future<String?> _discoverActiveGroqModel(String apiKey) async {
    try {
      final res = await http.get(
        Uri.parse('https://api.groq.com/openai/v1/models'),
        headers: {'Authorization': 'Bearer $apiKey'},
      );
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      final list = data['data'] as List<dynamic>?;
      if (list == null || list.isEmpty) return null;

      final candidates = list
          .map((e) => e['id']?.toString() ?? '')
          .where((id) =>
              id.isNotEmpty &&
              !id.contains('whisper') &&
              !id.contains('tts') &&
              !id.contains('guard') &&
              !id.contains('playai'))
          .toList();

      if (candidates.isEmpty) return null;
      // Prefer fast general chat models if present
      for (final preferred in ['openai/gpt-oss-20b', 'llama-3', 'qwen', 'gemma']) {
        final match = candidates.where((id) => id.contains(preferred)).toList();
        if (match.isNotEmpty) return match.first;
      }
      return candidates.first;
    } catch (_) {
      return null;
    }
  }

  Future<String> sendMessageGroq(
    String message, {
    String systemPrompt = "",
    int maxTokens = 1024,
    double temperature = 0.6,
    bool jsonMode = false,
    String modelTier = 'fast',
  }) async {
    // 1. Prefer Go server AI proxy whenever user is signed in (no API key needed)
    final worker = WorkerApiClient();
    if (worker.isConfigured) {
      final token = await worker.getToken();
      if (token != null && token.isNotEmpty) {
        final res = await worker.sendAiChat(
          prompt: message,
          systemPrompt: systemPrompt,
          temperature: temperature,
          maxTokens: maxTokens,
          jsonMode: jsonMode,
          modelTier: modelTier,
        );
        return (res['reply'] ?? '').toString();
      }
    }

    // 2. Fallback to optional BYOK Groq API key (for offline/unauthenticated dev use)
    final apiKey = await getGroqApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw Exception('Vui lòng đăng nhập tài khoản Inkveil để dùng AI từ máy chủ.');
    }

    final activeModel = _resolvedGroqModel ?? modelLlamaGroq;
    final url = Uri.parse('https://api.groq.com/openai/v1/chat/completions');

    Future<http.Response> postWithModel(
      String modelId, {
      required bool useJsonMode,
      bool useLowReasoning = true,
    }) {
      final isReasoningModel = modelId.startsWith('openai/gpt-oss');
      return http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          "model": modelId,
          "messages": [
            if (systemPrompt.isNotEmpty) {"role": "system", "content": systemPrompt},
            {"role": "user", "content": message}
          ],
          "temperature": temperature,
          "max_tokens": maxTokens,
          if (useJsonMode) "response_format": {"type": "json_object"},
          if (useJsonMode && isReasoningModel && useLowReasoning)
            "reasoning_effort": "medium",
        }),
      );
    }

    var response = await postWithModel(activeModel, useJsonMode: jsonMode);

    // Graceful fallback if a model rejects reasoning_effort, response_format, or strict json validation (HTTP 400)
    if (jsonMode && response.statusCode == 400 && response.body.contains('reasoning_effort')) {
      response = await postWithModel(
        activeModel,
        useJsonMode: jsonMode,
        useLowReasoning: false,
      );
    }
    if (jsonMode &&
        response.statusCode == 400 &&
        (response.body.contains('response_format') ||
            response.body.contains('json_validate_failed'))) {
      response = await postWithModel(
        activeModel,
        useJsonMode: false,
        useLowReasoning: false,
      );
    }

    // Auto-discover an active Groq model if the current one was deprecated/not found (404)
    if (response.statusCode == 404 && response.body.contains('model_not_found')) {
      final fallbackModel = await _discoverActiveGroqModel(apiKey);
      if (fallbackModel != null && fallbackModel != activeModel) {
        _resolvedGroqModel = fallbackModel;
        response = await postWithModel(fallbackModel, useJsonMode: jsonMode);
        if (jsonMode &&
            response.statusCode == 400 &&
            (response.body.contains('response_format') ||
                response.body.contains('json_validate_failed'))) {
          response = await postWithModel(
            fallbackModel,
            useJsonMode: false,
            useLowReasoning: false,
          );
        }
      }
    }

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      return data['choices'][0]['message']['content'] as String;
    } else {
      throw Exception('Groq API Error: ${response.statusCode} - ${response.body}');
    }
  }

  Future<String> sendMessage(
    String message, {
    AiMode mode = AiMode.chat,
    String? imagePath,
    int? sessionId,
    String? displayMessage,
    String? targetLanguage,
    bool Function()? shouldCancel,
  }) async {
    final saveHistory = await getSaveHistory();
    if (saveHistory && mode != AiMode.suggest) {
      await _dbService.addChatMessage(
        'user',
        displayMessage ?? message,
        modelLlamaGroq,
        sessionId: sessionId,
        imagePath: imagePath,
      );
    }

    String systemPrompt = '';
    int maxTokens = 1024;

    switch (mode) {
      case AiMode.companion:
        systemPrompt = promptCompanion;
        maxTokens = 150;
      case AiMode.suggest:
        systemPrompt = promptSuggest;
        maxTokens = 80;
      case AiMode.translate:
        systemPrompt =
            "Bạn là một chuyên gia dịch thuật. Hãy dịch sang ngôn ngữ: ${targetLanguage ?? 'Tiếng Việt'}. Chỉ trả về kết quả dịch.";
      case AiMode.summary:
        systemPrompt = "Hãy tóm tắt ngắn gọn, rõ ràng bằng tiếng Việt dưới dạng gạch đầu dòng.";
      case AiMode.noteExpert:
        systemPrompt = "Bạn là trợ lý ghi chú thông minh, trả lời súc tích, thực tế bằng tiếng Việt.";
      case AiMode.solve:
      case AiMode.solveAdvanced:
        systemPrompt = "Hãy giải quyết vấn đề từng bước rõ ràng, chính xác.";
      case AiMode.chat:
        systemPrompt = "Bạn là trợ lý AI của Inkveil, trả lời tự nhiên, ngắn gọn và chính xác.";
    }

    final aiResponse = await sendMessageGroq(
      message,
      systemPrompt: systemPrompt,
      maxTokens: maxTokens,
    );

    if (shouldCancel?.call() == true) throw Exception('Cancelled');

    if (saveHistory && mode != AiMode.suggest) {
      await _dbService.addChatMessage('model', aiResponse, modelLlamaGroq, sessionId: sessionId);
    }
    return aiResponse;
  }

  /// Agentic Harness powered by Tool Calling (notes + local documents).
  /// Instead of spoon-feeding fixed chunks, the agent autonomously calls
  /// `list_documents`, `search_documents`, `read_document_section`, and note tools.
  Future<({
    String answer,
    String reasoning,
    List<Note> citations,
    List<String> docCitations,
    List<CitedDocumentChunk> citedChunks,
    List<String> actions,
  })> sendAgentMessage(
    String userMessage, {
    int? sessionId,
    int? spaceId,
    String? displayMessage,
    List<Map<String, String>> recentHistory = const [],
    Set<int>? selectedDocIds,
    bool Function()? shouldCancel,
    String modelTier = 'fast',
  }) async {
    final apiKey = await getGroqApiKey();
    final worker = WorkerApiClient();
    final hasServerAuth = worker.isConfigured && ((await worker.getToken())?.isNotEmpty ?? false);

    // Load scoped imported documents for agentic research
    final allDocs = await _dbService.getAllImportedDocuments();
    final scopedDocs = selectedDocIds == null
        ? allDocs.where((d) => d.status == 'ready').toList()
        : allDocs
            .where((d) => d.id != null && d.status == 'ready' && selectedDocIds.contains(d.id))
            .toList();
    final scopedDocIdSet = scopedDocs.map((d) => d.id!).toSet();
    final allDocChunks = scopedDocIdSet.isEmpty
        ? const <DocumentChunk>[]
        : (await _dbService.getAllDocumentChunks())
            .where((c) => scopedDocIdSet.contains(c.docId))
            .toList();

    // Load Research Space Notebook (facts + lessons) & sibling threads when inside a Space
    final spaceMemories = spaceId != null
        ? await _dbService.getSpaceMemories(spaceId)
        : <SpaceMemoryEntry>[];
    final siblingMessages = spaceId != null
        ? await _dbService.getSiblingThreadMessages(
            spaceId: spaceId,
            excludeSessionId: sessionId,
          )
        : const <Map<String, dynamic>>[];
    final activeSummaries = sessionId != null
        ? await _dbService.getActiveSessionSummaries(sessionId)
        : const <SessionSummary>[];
    final summaryContextBlock =
        RollingSummaryService.formatContextBlock(activeSummaries);

    void scheduleRollingSummary() {
      if (sessionId == null) return;
      unawaited(
        RollingSummaryService().maybeCompressInBackground(
          sessionId: sessionId,
          spaceId: spaceId,
          dbService: _dbService,
          summarizer: (prompt) => sendMessageGroq(
            prompt,
            systemPrompt:
                'Bạn là bộ nén ngữ cảnh ngắn gọn, chính xác tuyệt đối. Không bình luận thêm, chỉ trả về bản tóm tắt đúng định dạng được yêu cầu.',
            modelTier: 'fast',
            maxTokens: 256,
            temperature: 0.2,
          ),
        ),
      );
    }

    // If user is signed in without a BYOK key, route Agent chat through Go server
    if ((apiKey == null || apiKey.isEmpty) && hasServerAuth) {
      final saveHistory = await getSaveHistory();
      if (saveHistory) {
        await _dbService.addChatMessage(
          'user',
          displayMessage ?? userMessage,
          'server-go',
          sessionId: sessionId,
        );
      }
      final historyText = recentHistory
          .where((m) => (m['message'] ?? '').isNotEmpty)
          .map((m) => '${m['role'] == 'model' ? 'Trợ lý' : 'Người dùng'}: ${m['message']}')
          .join('\n');

      // On server-go proxy (non-tool-calling), auto-retrieve top chunks from scoped docs
      final docCitations = <String>[];
      final citedChunksMap = <String, CitedDocumentChunk>{};
      final actions = <String>[];
      final docById = <int, ImportedDocument>{
        for (final d in scopedDocs)
          if (d.id != null) d.id!: d,
      };
      final chunkLookup = <String, DocumentChunk>{
        for (final c in allDocChunks) '${c.docId}:${c.chunkIndex}': c,
      };
      var enrichedUserMsg = userMessage;
      final contextSections = <String>[];

      // 1. Cross-thread Space Notebook (facts + lessons/mistakes)
      if (spaceId != null && spaceMemories.isNotEmpty) {
        final memHits = AiAgentTools.executeSearchSpaceMemory(
          query: displayMessage ?? userMessage,
          memories: spaceMemories,
          limit: 6,
        );
        final lessons = spaceMemories.where((m) => m.category == 'lesson').take(3).toList();
        final memList = (memHits['memories'] as List?) ?? const [];
        if (memList.isNotEmpty || lessons.isNotEmpty) {
          final lines = <String>[];
          for (final l in lessons) {
            lines.add('- [Kinh nghiệm] ${l.topic}: ${l.content}');
          }
          for (final m in memList) {
            final map = m as Map<String, dynamic>;
            lines.add('- [${map['category']}] ${map['topic']}: ${map['content']}');
          }
          contextSections.add('Sổ tay Kinh nghiệm & Sự thật của Không gian:\n${lines.toSet().join('\n')}');
          actions.add('Tra Sổ tay Không gian (${lines.toSet().length} mục)');
        }
      }

      // 2. Sibling chat threads inside the same Space
      if (spaceId != null && siblingMessages.isNotEmpty) {
        final threadHits = AiAgentTools.executeSearchSpaceThreads(
          query: displayMessage ?? userMessage,
          siblingMessages: siblingMessages,
          limit: 5,
        );
        final tResults = (threadHits['results'] as List?) ?? const [];
        if (tResults.isNotEmpty) {
          final lines = tResults.map((r) {
            final map = r as Map<String, dynamic>;
            return '- [Thread: ${map['session_title']}] (${map['role']}): ${map['snippet']}';
          }).join('\n');
          contextSections.add('Thông tin liên quan từ các đoạn chat con khác cùng Không gian:\n$lines');
          actions.add('Rà các chat con (${tResults.length} đoạn)');
        }
      }

      // 3. Scoped local documents
      if (scopedDocs.isNotEmpty && allDocChunks.isNotEmpty) {
        final searchOut = AiAgentTools.executeSearchDocuments(
          query: displayMessage ?? userMessage,
          documents: scopedDocs,
          allChunks: allDocChunks,
          limit: 8,
        );
        final results = (searchOut['results'] as List?) ?? const [];
        if (results.isNotEmpty) {
          actions.add('Tìm trong ${scopedDocs.length} tài liệu (${results.length} đoạn)');
          final block = results.map((r) {
            final map = r as Map<String, dynamic>;
            final cite = (map['citation'] ?? '').toString();
            if (cite.isNotEmpty && !docCitations.contains(cite)) {
              docCitations.add(cite);
            }
            final docId = (map['doc_id'] as num?)?.toInt();
            final chunkIdx = (map['chunk_index'] as num?)?.toInt() ?? 0;
            final docObj = docId != null ? docById[docId] : null;
            final rawChunk = docId != null ? chunkLookup['$docId:$chunkIdx'] : null;
            if (docObj != null && rawChunk != null) {
              final cited = CitedDocumentChunk(
                docId: docObj.id!,
                title: docObj.title,
                filePath: docObj.filePath,
                fileType: docObj.fileType,
                pageOrSheet: rawChunk.pageOrSheet,
                chunkIndex: rawChunk.chunkIndex,
                exactExcerpt: rawChunk.content,
              );
              citedChunksMap[cited.uniqueKey] = cited;
            }
            return '### [$cite]\n${rawChunk?.content ?? map['snippet']}';
          }).join('\n\n');
          contextSections.add('Nguồn trích xuất từ tài liệu đang chọn:\n$block');
        }
      }

      if (contextSections.isNotEmpty) {
        enrichedUserMsg = '${contextSections.join('\n\n')}\n\nCâu hỏi: $userMessage';
      }

      final promptParts = <String>[];
      if (summaryContextBlock.isNotEmpty) promptParts.add(summaryContextBlock);
      if (historyText.isNotEmpty) {
        promptParts.add('Lịch sử hội thoại gần đây:\n$historyText');
      }
      promptParts.add(enrichedUserMsg);
      final fullPrompt = promptParts.join('\n\n');
      final res = await worker.sendAiChat(
        prompt: fullPrompt,
        systemPrompt:
            'Bạn là trợ lý AI thông minh tích hợp trong ứng dụng ghi chú bảo mật Inkveil. '
            'Nếu có nguồn tài liệu trích xuất, hãy ưu tiên dựa vào đó và ghi rõ trích dẫn [Tên file · Trang/Sheet]. '
            'Trả lời ngắn gọn, tự nhiên, chính xác bằng ngôn ngữ người dùng sử dụng.',
        modelTier: modelTier,
        maxTokens: modelTier == 'reasoning'
            ? 2048
            : (modelTier == 'balanced' ? 1536 : 1024),
        temperature: 0.5,
      );
      final answer = (res['reply'] ?? '').toString().trim();
      final reasoning = (res['reasoning'] ?? '').toString().trim();
      final modelName = 'inkveil-$modelTier';
      if (saveHistory) {
        await _dbService.addChatMessage('model', answer, modelName, sessionId: sessionId);
        scheduleRollingSummary();
      }
      return (
        answer: answer,
        reasoning: reasoning,
        citations: const <Note>[],
        docCitations: docCitations,
        citedChunks: citedChunksMap.values.toList(),
        actions: actions,
      );
    }

    if (apiKey == null || apiKey.isEmpty) {
      throw Exception('Vui lòng đăng nhập tài khoản Inkveil để dùng AI từ máy chủ.');
    }

    final saveHistory = await getSaveHistory();
    if (saveHistory) {
      await _dbService.addChatMessage(
        'user',
        displayMessage ?? userMessage,
        _resolvedGroqModel ?? modelLlamaGroq,
        sessionId: sessionId,
      );
    }

    final docHint = scopedDocs.isEmpty
        ? ''
        : ' Người dùng hiện đang chọn ${scopedDocs.length} tài liệu nguồn (${scopedDocs.map((d) => d.title).take(5).join(', ')}). '
            'Khi câu hỏi liên quan đến tài liệu, hãy chủ động gọi list_documents, search_documents (thử nhiều từ khóa khác nhau nếu lần đầu chưa khớp) và read_document_section để đọc sâu rồi trích dẫn rõ [Tên file · Trang/Sheet].';

    final spaceHint = spaceId == null
        ? ''
        : ' Bạn đang làm việc trong một Không gian nghiên cứu xuyên suốt có Sổ tay Kinh nghiệm (${spaceMemories.length} mục) và các đoạn chat con liên thông. '
            'QUY TRÌNH NGHIÊN CỨU BẮT BUỘC: '
            '(1) Tra search_space_memory để kiểm tra sự thật đã chốt và kinh nghiệm/lỗi từng gặp. '
            '(2) Nếu cần đối chiếu lại chi tiết nguyên văn từ tin nhắn cũ (kể cả đã bị tóm tắt), hãy gọi search_chat_history và read_chat_history_range — toàn bộ tin nhắn gốc luôn được giữ lại. '
            '(3) Nếu tài liệu thiếu thông tin, BẮT BUỘC gọi search_space_threads để rà các đoạn chat con khác xem người dùng từng nhắc tới chưa (VD: ai phụ trách dự án nào) trước khi nói "chưa có thông tin". '
            '(4) Khi người dùng cung cấp sự thật mới, chốt quyết định, hoặc bạn rút ra bài học/lỗi cần tránh khi tìm kiếm, hãy tự gọi record_space_memory để ghi vào Sổ tay cho các đoạn chat sau dùng lại.';

    final systemPrompt =
        'Bạn là trợ lý nghiên cứu AI xuyên suốt tích hợp trong ứng dụng ghi chú bảo mật Inkveil. '
        'Bạn tự động hiểu ý định người dùng (trò chuyện, nghiên cứu, tóm tắt, giải bài, dịch thuật, tìm ghi chú, tìm tài liệu, tạo ghi chú, tính toán) '
        'và chủ động gọi công cụ (tools) khi cần dữ liệu thay vì đoán.$docHint$spaceHint '
        'Lưu ý: các ghi chú Vault/Khóa được cô lập hoàn toàn và bạn không được phép truy cập. '
        'Luôn trả lời ngắn gọn, tự nhiên, rõ ràng bằng ngôn ngữ người dùng sử dụng.'
        '${summaryContextBlock.isEmpty ? '' : '\n\n$summaryContextBlock'}';

    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': systemPrompt},
      ...recentHistory
          .where((m) => (m['message'] ?? '').isNotEmpty)
          .map((m) => {
                'role': m['role'] == 'model' ? 'assistant' : 'user',
                'content': m['message'],
              }),
      {'role': 'user', 'content': userMessage},
    ];

    final citedById = <int, Note>{};
    final docCitations = <String>{};
    final citedChunksMap = <String, CitedDocumentChunk>{};
    final docById = <int, ImportedDocument>{
      for (final d in scopedDocs)
        if (d.id != null) d.id!: d,
    };
    final chunkLookup = <String, DocumentChunk>{
      for (final c in allDocChunks) '${c.docId}:${c.chunkIndex}': c,
    };
    final actions = <String>[];
    final activeModelInit = _resolvedGroqModel ?? modelLlamaGroq;
    var activeModel = activeModelInit;
    final url = Uri.parse('https://api.groq.com/openai/v1/chat/completions');

    Future<http.Response> callGroq(String modelId, {bool withTools = true}) {
      return http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode({
          'model': modelId,
          'messages': messages,
          if (withTools) 'tools': AiAgentTools.toolDefinitions,
          if (withTools) 'tool_choice': 'auto',
          'temperature': 0.5,
          'max_tokens': 1024,
        }),
      );
    }

    String finalAnswer = '';
    for (var step = 0; step < 6; step++) {
      if (shouldCancel?.call() == true) throw Exception('Cancelled');

      var res = await callGroq(activeModel, withTools: true);
      if (res.statusCode == 404 && res.body.contains('model_not_found')) {
        final fallback = await _discoverActiveGroqModel(apiKey);
        if (fallback != null && fallback != activeModel) {
          activeModel = fallback;
          _resolvedGroqModel = fallback;
          res = await callGroq(activeModel, withTools: true);
        }
      }
      // Graceful fallback if model does not support tool calling
      if (res.statusCode == 400 && res.body.toLowerCase().contains('tool')) {
        res = await callGroq(activeModel, withTools: false);
      }
      if (res.statusCode != 200) {
        throw Exception('Groq API Error: ${res.statusCode} - ${res.body}');
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final choiceMsg = (data['choices'] as List).first['message'] as Map<String, dynamic>;
      final toolCalls = choiceMsg['tool_calls'] as List<dynamic>?;

      if (toolCalls == null || toolCalls.isEmpty) {
        finalAnswer = (choiceMsg['content'] ?? '').toString().trim();
        break;
      }

      messages.add({
        'role': 'assistant',
        'content': choiceMsg['content'],
        'tool_calls': toolCalls,
      });

      final allNotes = await _dbService.getAllNotes();

      for (final rawCall in toolCalls) {
        final call = rawCall as Map<String, dynamic>;
        final callId = call['id']?.toString() ?? 'call';
        final fn = call['function'] as Map<String, dynamic>;
        final name = fn['name']?.toString() ?? '';
        Map<String, dynamic> args = {};
        try {
          final parsed = jsonDecode(fn['arguments']?.toString() ?? '{}');
          if (parsed is Map<String, dynamic>) args = parsed;
        } catch (_) {}

        Map<String, dynamic> toolOutput;
        switch (name) {
          case 'search_notes':
            final query = args['query']?.toString() ?? '';
            toolOutput = AiAgentTools.executeSearchNotes(query, allNotes);
            actions.add('Tìm ghi chú: "$query" (${toolOutput['count']})');
            for (final item in (toolOutput['results'] as List)) {
              final id = item['id'] as int?;
              if (id != null) {
                for (final n in allNotes) {
                  if (n.id == id) citedById[id] = n;
                }
              }
            }
          case 'list_recent_notes':
            final limit = (args['limit'] as num?)?.toInt() ?? 10;
            toolOutput = AiAgentTools.executeListRecentNotes(allNotes, limit: limit);
            actions.add('Xem ${toolOutput['count']} ghi chú gần đây');
          case 'read_note':
            final noteId = (args['note_id'] as num?)?.toInt() ?? -1;
            toolOutput = AiAgentTools.executeReadNote(noteId, allNotes);
            if (toolOutput['error'] == null) {
              for (final n in allNotes) {
                if (n.id == noteId) {
                  citedById[noteId] = n;
                  actions.add('Đọc ghi chú: "${n.title}"');
                }
              }
            }
          case 'create_note':
            final title = args['title']?.toString().trim() ?? 'Ghi chú mới';
            final content = args['content']?.toString() ?? '';
            final tags = (args['tags'] as List?)
                    ?.map((e) => e.toString().trim().replaceAll('#', '').toLowerCase())
                    .where((e) => e.isNotEmpty)
                    .toList() ??
                const <String>[];
            final now = DateTime.now();
            final newNote = Note(
              title: title,
              content: jsonEncode([
                {'insert': '$content\n'}
              ]),
              tags: tags,
              createdAt: now,
              updatedAt: now,
            );
            final saved = await SyncService().saveNote(newNote, isNew: true, waitForSync: false);
            if (saved.success) {
              final noteWithId = newNote.copyWith(id: saved.id);
              if (saved.id != null) citedById[saved.id!] = noteWithId;
              actions.add('Đã tạo ghi chú: "$title"');
              toolOutput = {'status': 'created', 'id': saved.id, 'title': title};
            } else {
              toolOutput = {'error': 'Không thể lưu ghi chú mới.'};
            }
          case 'calculate_math':
            final expr = args['expression']?.toString() ?? '';
            toolOutput = AiAgentTools.executeCalculateMath(expr);
            if (toolOutput['result'] != null) {
              actions.add('Tính: $expr = ${toolOutput['result']}');
            }
          case 'list_documents':
            toolOutput = AiAgentTools.executeListDocuments(scopedDocs, allDocChunks);
            actions.add('Xem danh sách ${toolOutput['count']} tài liệu');
          case 'search_documents':
            final query = args['query']?.toString() ?? '';
            final docId = (args['doc_id'] as num?)?.toInt();
            final limit = (args['limit'] as num?)?.toInt() ?? 8;
            toolOutput = AiAgentTools.executeSearchDocuments(
              query: query,
              documents: scopedDocs,
              allChunks: allDocChunks,
              docId: docId,
              limit: limit,
            );
            actions.add('Tìm tài liệu: "$query" (${toolOutput['count']})');
            for (final item in (toolOutput['results'] as List)) {
              final m = item as Map<String, dynamic>;
              final cite = m['citation']?.toString();
              if (cite != null && cite.isNotEmpty) docCitations.add(cite);
              final hitDocId = (m['doc_id'] as num?)?.toInt();
              final hitChunkIdx = (m['chunk_index'] as num?)?.toInt() ?? 0;
              final docObj = hitDocId != null ? docById[hitDocId] : null;
              final rawChunk = hitDocId != null ? chunkLookup['$hitDocId:$hitChunkIdx'] : null;
              if (docObj != null && rawChunk != null) {
                final cited = CitedDocumentChunk(
                  docId: docObj.id!,
                  title: docObj.title,
                  filePath: docObj.filePath,
                  fileType: docObj.fileType,
                  pageOrSheet: rawChunk.pageOrSheet,
                  chunkIndex: rawChunk.chunkIndex,
                  exactExcerpt: rawChunk.content,
                );
                citedChunksMap[cited.uniqueKey] = cited;
              }
            }
          case 'read_document_section':
            final docId = (args['doc_id'] as num?)?.toInt() ?? -1;
            final startChunk = (args['start_chunk'] as num?)?.toInt() ?? 0;
            final count = (args['count'] as num?)?.toInt() ?? 3;
            toolOutput = AiAgentTools.executeReadDocumentSection(
              docId: docId,
              documents: scopedDocs,
              allChunks: allDocChunks,
              startChunk: startChunk,
              count: count,
            );
            if (toolOutput['error'] == null) {
              final title = toolOutput['title']?.toString() ?? 'Tài liệu #$docId';
              final docObj = docById[docId];
              final sections = (toolOutput['sections'] as List?) ?? const [];
              for (final sec in sections) {
                final s = sec as Map<String, dynamic>;
                final page = s['page_or_sheet']?.toString() ?? '';
                final cIdx = (s['chunk_index'] as num?)?.toInt() ?? 0;
                final content = s['content']?.toString() ?? '';
                if (page.isNotEmpty) docCitations.add('$title · $page');
                if (docObj != null && content.isNotEmpty) {
                  final cited = CitedDocumentChunk(
                    docId: docObj.id!,
                    title: docObj.title,
                    filePath: docObj.filePath,
                    fileType: docObj.fileType,
                    pageOrSheet: page,
                    chunkIndex: cIdx,
                    exactExcerpt: content,
                  );
                  citedChunksMap[cited.uniqueKey] = cited;
                }
              }
              actions.add('Đọc "$title" (đoạn $startChunk)');
            }
          case 'search_space_memory':
            if (spaceId == null) {
              toolOutput = {'count': 0, 'memories': const [], 'note': 'Đang ở Chat chung (chưa chọn Không gian nghiên cứu).'};
            } else {
              final query = args['query']?.toString() ?? '';
              final category = args['category']?.toString();
              toolOutput = AiAgentTools.executeSearchSpaceMemory(
                query: query,
                memories: spaceMemories,
                category: category,
              );
              actions.add('Tra Sổ tay: "$query" (${toolOutput['count']})');
            }
          case 'record_space_memory':
            if (spaceId == null) {
              toolOutput = {'error': 'Chưa ở trong Không gian nghiên cứu nào để ghi Sổ tay.'};
            } else {
              final category = args['category']?.toString() ?? 'fact';
              final topic = args['topic']?.toString().trim() ?? 'Ghi nhận';
              final content = args['content']?.toString().trim() ?? '';
              if (content.isEmpty) {
                toolOutput = {'error': 'Nội dung ghi nhớ trống.'};
              } else {
                final entry = SpaceMemoryEntry(
                  spaceId: spaceId,
                  sessionId: sessionId,
                  category: category,
                  topic: topic,
                  content: content,
                  createdAt: DateTime.now(),
                );
                final memId = await _dbService.addSpaceMemory(entry);
                spaceMemories.insert(0, SpaceMemoryEntry(
                  id: memId,
                  spaceId: spaceId,
                  sessionId: sessionId,
                  category: category,
                  topic: topic,
                  content: content,
                  createdAt: entry.createdAt,
                ));
                actions.add('Ghi Sổ tay [$category]: $topic');
                toolOutput = {'status': 'saved', 'id': memId, 'category': category, 'topic': topic};
              }
            }
          case 'search_space_threads':
            if (spaceId == null) {
              toolOutput = {'count': 0, 'results': const []};
            } else {
              final query = args['query']?.toString() ?? '';
              final limit = (args['limit'] as num?)?.toInt() ?? 6;
              toolOutput = AiAgentTools.executeSearchSpaceThreads(
                query: query,
                siblingMessages: siblingMessages,
                limit: limit,
              );
              actions.add('Rà các chat con: "$query" (${toolOutput['count']})');
            }
          case 'search_chat_history':
            if (sessionId == null) {
              toolOutput = {'count': 0, 'results': const []};
            } else {
              final query = args['query']?.toString() ?? '';
              final limit = (args['limit'] as num?)?.toInt() ?? 8;
              final allMsgs = await _dbService.getChatHistory(sessionId: sessionId);
              toolOutput = AiAgentTools.executeSearchChatHistory(
                query: query,
                allSessionMessages: allMsgs,
                limit: limit,
              );
              actions.add('Tìm tin cũ: "$query" (${toolOutput['count']})');
            }
          case 'read_chat_history_range':
            if (sessionId == null) {
              toolOutput = {'count': 0, 'messages': const []};
            } else {
              final startMsgId = (args['start_msg_id'] as num?)?.toInt() ?? 0;
              final count = (args['count'] as num?)?.toInt() ?? 6;
              final rows = await _dbService.getChatMessagesRange(
                sessionId: sessionId,
                startMsgId: startMsgId,
                count: count,
              );
              toolOutput = {
                'count': rows.length,
                'messages': rows
                    .map((m) => {
                          'msg_id': m['id'],
                          'role': m['role'],
                          'message': m['message'],
                          'timestamp': m['timestamp'],
                        })
                    .toList(),
              };
              actions.add('Đọc lại tin gốc từ #$startMsgId (${rows.length})');
            }
          default:
            toolOutput = {'error': 'Tool không tồn tại: $name'};
        }

        messages.add({
          'role': 'tool',
          'tool_call_id': callId,
          'content': jsonEncode(toolOutput),
        });
      }
    }

    if (finalAnswer.isEmpty) {
      finalAnswer = 'Đã xử lý xong yêu cầu của bạn.';
    }

    if (saveHistory) {
      await _dbService.addChatMessage('model', finalAnswer, activeModel, sessionId: sessionId);
      scheduleRollingSummary();
    }

    return (
      answer: finalAnswer,
      reasoning: '',
      citations: citedById.values.toList(),
      docCitations: docCitations.toList(),
      citedChunks: citedChunksMap.values.toList(),
      actions: actions,
    );
  }
}
