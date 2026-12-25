import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import '../models/note.dart';
import 'ai_agent_tools.dart';
import 'ai_context_filter.dart';
import 'export_service.dart';
import 'local_database_service.dart';
import 'rag_index_service.dart';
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

  Future<int> createSession(String title) async {
    return await _dbService.createChatSession(title);
  }

  Future<List<Map<String, dynamic>>> getSessions() async {
    return await _dbService.getChatSessions();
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

  /// Contextual RAG Q&A returning synthesized answer + ranked citations & snippets.
  Future<({
    String answer,
    List<RagSearchHit> hits,
    int indexedNotes,
    int indexedChunks,
  })> ragQueryDetailed(String query, {int limit = 5}) async {
    final local = await ragSearchLocal(query, limit: limit);
    final top = local.hits;

    if (top.isEmpty) {
      return (
        answer:
            'Không tìm thấy ghi chú phù hợp (các ghi chú Vault/Khóa luôn được ẩn khỏi AI).',
        hits: const <RagSearchHit>[],
        indexedNotes: local.indexedNotes,
        indexedChunks: local.indexedChunks,
      );
    }

    final contextBlock = top
        .map((h) => '### [${h.note.title}]\n${h.bestChunk}')
        .join('\n\n');
    final prompt =
        'Dựa CHỈ vào các đoạn ghi chú nguồn dưới đây để trả lời ngắn gọn, rõ ràng câu hỏi của người dùng. '
        'Nếu thông tin không đủ, hãy nói rõ. Cuối câu trả lời ghi tên ghi chú nguồn đã trích dẫn.\n\n'
        'Nguồn ghi chú:\n$contextBlock\n\nCâu hỏi: $query';

    final answer = await sendMessage(prompt, mode: AiMode.chat);
    return (
      answer: answer,
      hits: top,
      indexedNotes: local.indexedNotes,
      indexedChunks: local.indexedChunks,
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

  /// Agentic Harness powered by Groq Tool Calling.
  /// Automatically decides when to search/read/create notes or calculate math
  /// without requiring the user to pick manual AI modes.
  Future<({String answer, List<Note> citations, List<String> actions})> sendAgentMessage(
    String userMessage, {
    int? sessionId,
    String? displayMessage,
    List<Map<String, String>> recentHistory = const [],
    bool Function()? shouldCancel,
  }) async {
    final apiKey = await getGroqApiKey();
    final worker = WorkerApiClient();
    final hasServerAuth = worker.isConfigured && ((await worker.getToken())?.isNotEmpty ?? false);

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
      final fullPrompt = historyText.isNotEmpty
          ? 'Lịch sử hội thoại gần đây:\n$historyText\n\nCâu hỏi mới: $userMessage'
          : userMessage;
      final res = await worker.sendAiChat(
        prompt: fullPrompt,
        systemPrompt:
            'Bạn là trợ lý AI thông minh tích hợp trong ứng dụng ghi chú bảo mật Inkveil. '
            'Trả lời ngắn gọn, tự nhiên, chính xác bằng ngôn ngữ người dùng sử dụng.',
        modelTier: 'fast',
        maxTokens: 1024,
        temperature: 0.5,
      );
      final answer = (res['reply'] ?? '').toString().trim();
      final modelName = (res['model'] ?? 'server-go').toString();
      if (saveHistory) {
        await _dbService.addChatMessage('model', answer, modelName, sessionId: sessionId);
      }
      return (answer: answer, citations: const <Note>[], actions: const <String>[]);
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

    const systemPrompt = 'Bạn là trợ lý AI thông minh tích hợp trong ứng dụng ghi chú bảo mật Inkveil. '
        'Bạn tự động hiểu ý định người dùng (trò chuyện, tóm tắt, giải bài, dịch thuật, tìm ghi chú, tạo ghi chú, tính toán) '
        'và chủ động gọi công cụ (tools) khi cần dữ liệu ghi chú hoặc cần lưu ghi chú mới. '
        'Lưu ý: các ghi chú Vault/Khóa được cô lập hoàn toàn và bạn không được phép truy cập. '
        'Luôn trả lời ngắn gọn, tự nhiên, rõ ràng bằng ngôn ngữ người dùng sử dụng.';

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
    for (var step = 0; step < 4; step++) {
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
    }

    return (
      answer: finalAnswer,
      citations: citedById.values.toList(),
      actions: actions,
    );
  }
}
