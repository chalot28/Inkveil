import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../models/note.dart';
import '../services/ai_service.dart';
import '../services/local_database_service.dart';
import '../services/rag_index_service.dart';
import '../services/speech_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/typing_indicator.dart';
import '../services/auth_service.dart';
import 'quill_editor_screen.dart';

class GeminiScreen extends StatefulWidget {
  final Map<String, String>? initialNote;
  const GeminiScreen({super.key, this.initialNote});

  @override
  State<GeminiScreen> createState() => _GeminiScreenState();
}

class _GeminiScreenState extends State<GeminiScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _textController = TextEditingController();
  final AiService _aiService = AiService();
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _picker = ImagePicker();
  final AuthService _authService = AuthService();
  final SpeechService _speechService = SpeechService();
  bool _isListening = false;
  String _voiceBaseText = '';

  List<Map<String, dynamic>> _chatHistory = [];
  List<Map<String, dynamic>> _sessions = [];
  int? _currentSessionId;
  bool _isLoading = false;
  bool _isCancelled = false;
  AiMode _selectedMode = AiMode.chat;
  XFile? _selectedImage;
  bool _showScrollToBottom = false;

  // Translation Support
  final List<String> _languages = [
    'Tiếng Việt', 'English', '中文 (Tiếng Trung)', '日本語 (Tiếng Nhật)', 
    '한국어 (Tiếng Hàn)', 'Français', 'Deutsch', 'Español', 'Русский', 'Tiếng Thái'
  ];
  String _targetLanguage = 'Tiếng Việt';

  // @ Mention support
  final FocusNode _textFocusNode = FocusNode();
  OverlayEntry? _mentionOverlay;
  List<Map<String, dynamic>> _mentionSuggestions = [];
  bool _showMentionSuggestions = false;
  String _currentMentionQuery = '';
  
  // Store note content by title for @ mentions
  final Map<String, String> _mentionedNotes = {};
  final Map<String, int> _mentionedNoteIds = {}; // Map Title -> ID for applying suggestions

  @override
  void initState() {
    super.initState();
    _authService.addListener(_handleAuthChange);
    _loadSessions();
    _scrollController.addListener(_scrollListener);

    // Handle initial note context silently without pre-filling the input box
    if (widget.initialNote != null) {
      final rawTitle = (widget.initialNote!['title'] ?? '').toString().trim();
      final title = rawTitle.isEmpty ? 'Không có tiêu đề' : rawTitle;
      final content = (widget.initialNote!['content'] ?? '').toString();
      _mentionedNotes[title] = content;
      _selectedMode = AiMode.noteExpert;
    }
  }

  void _handleAuthChange() {
    _currentSessionId = null;
    _chatHistory = [];
    _loadSessions();
  }

  void _scrollListener() {
    if (_scrollController.hasClients) {
      bool show = _scrollController.offset < _scrollController.position.maxScrollExtent - 300;
      if (show != _showScrollToBottom) {
        setState(() => _showScrollToBottom = show);
      }
    }
  }

  Future<void> _loadSessions() async {
    final sessions = await _aiService.getSessions();
    if (mounted) {
      setState(() {
        _sessions = sessions;
      });
      
      if (_sessions.isNotEmpty) {
        // If we have sessions, select the most recent one (first one)
        _switchSession(_sessions.first['id']);
      } else {
        // No sessions, create a default one or just stay in empty state?
        // Let's create a new one automatically to start fresh
        _createNewSession();
      }
    }
  }

  Future<void> _createNewSession() async {
    // Check if current session is empty
    if (_chatHistory.isEmpty && _currentSessionId != null) {
      // Already in a new/empty session
      if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
        Navigator.pop(context); // Close drawer logic
      }
      AppSnackBar.info(context, 'Đang ở cuộc trò chuyện mới');
      return;
    }

    // Generate a default title
    const title = 'Đoạn chat mới';
    final id = await _aiService.createSession(title);
    
    // Reload sessions and switch to new one
    await _loadSessions(); 
  }

  Future<void> _switchSession(int sessionId) async {
    setState(() {
      _currentSessionId = sessionId;
      _chatHistory = []; // Clear current view while loading
      _isLoading = true;
    });
    
    // Close drawer if open
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.pop(context);
    }
    
    await _loadHistory(sessionId);
    
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
    }
  }

  Future<void> _deleteSession(int sessionId) async {
    // Goal 3 & 4: Delete session images along with data
    final history = await _aiService.getHistory(sessionId: sessionId);
    for (var msg in history) {
      if (msg['image_path'] != null) {
        try {
          final file = File(msg['image_path']);
          if (await file.exists()) {
            await file.delete();
             print('🗑️ Deleted session image: ${msg['image_path']}');
          }
        } catch (e) {
          print('⚠️ Error deleting session image: $e');
        }
      }
    }
    await _aiService.deleteChatSession(sessionId);
    
    if (mounted) {
      // Refresh sessions
      final sessions = await _aiService.getSessions();
      setState(() {
        _sessions = sessions;
      });
      
      if (_currentSessionId == sessionId) {
        if (_sessions.isNotEmpty) {
          _switchSession(_sessions.first['id']);
        } else {
          _createNewSession();
        }
      }
    }
  }

  Future<void> _renameSession(int sessionId, String currentTitle) async {
    final controller = TextEditingController(text: currentTitle);
    
    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Đổi tên đoạn chat'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'Nhập tên mới'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () async {
              if (controller.text.trim().isNotEmpty) {
                await _aiService.renameChatSession(sessionId, controller.text.trim());
                Navigator.pop(context);
                _loadSessions(); // Refresh list
              }
            },
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadHistory(int sessionId) async {
    final history = await _aiService.getHistory(sessionId: sessionId);
    if (mounted) {
      setState(() {
        _chatHistory = List<Map<String, dynamic>>.from(history);
      });
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? image = await _picker.pickImage(source: source);
      if (image != null) {
        setState(() {
          _selectedImage = image;
          // Auto switch to solve mode if image is picked
          if (_selectedMode == AiMode.chat) {
            _selectedMode = AiMode.solve;
          }
        });
      }
    } catch (e) {
      AppSnackBar.error(context, 'Lỗi chọn ảnh: $e');
    }
  }

  void _cancelGeneration() {
    setState(() {
      _isCancelled = true;
      _isLoading = false;
    });
  }

  Future<String?> _saveImageToAppStorage(String tempPath) async {
    try {
      final appDir = await getApplicationSupportDirectory();
      final chatImagesDir = Directory(p.join(appDir.path, 'chat_images'));
      if (!await chatImagesDir.exists()) {
        await chatImagesDir.create(recursive: true);
      }

      final fileName = 'chat_img_${DateTime.now().millisecondsSinceEpoch}${p.extension(tempPath)}';
      final newPath = p.join(chatImagesDir.path, fileName);
      
      await File(tempPath).copy(newPath);
      return newPath;
    } catch (e) {
      print('Error saving image: $e');
      return null;
    }
  }

  Future<void> _openRagCitationSheet() async {
    final queryController = TextEditingController();
    final isWide = MediaQuery.of(context).size.width >= 720;

    // Pre-load local index stats so the modal opens immediately with rich context
    final initialLocal = await _aiService.ragSearchLocal('', limit: 4);
    if (!mounted) {
      queryController.dispose();
      return;
    }

    String? answer;
    List<RagSearchHit> hits = initialLocal.hits;
    bool searching = false;
    bool hasSubmittedAi = false;

    const quickPrompts = [
      'Tóm tắt gần đây',
      'Việc cần làm',
      'Ý tưởng chính',
    ];

    Widget buildRagContent(BuildContext ctx, StateSetter setSheetState) {
      final theme = Theme.of(ctx);
      final cs = theme.colorScheme;

      Future<void> runLocalPreview(String q) async {
        final local = await _aiService.ragSearchLocal(q, limit: 5);
        if (!ctx.mounted) return;
        setSheetState(() {
          hits = local.hits;
        });
      }

      Future<void> runAiQuery([String? overrideQuery]) async {
        final q = (overrideQuery ?? queryController.text).trim();
        if (q.isEmpty || searching) return;
        if (overrideQuery != null) {
          queryController.text = q;
          queryController.selection = TextSelection.fromPosition(
            TextPosition(offset: q.length),
          );
        }
        setSheetState(() {
          searching = true;
          hasSubmittedAi = true;
          answer = null;
        });
        try {
          final res = await _aiService.ragQueryDetailed(q, limit: 5);
          if (!ctx.mounted) return;
          setSheetState(() {
            answer = res.answer;
            hits = res.hits;
            searching = false;
          });
        } catch (e) {
          if (!ctx.mounted) return;
          setSheetState(() {
            answer = 'Lỗi RAG: $e';
            searching = false;
          });
        }
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isWide)
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: cs.outlineVariant.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          // Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: InkveilAiMark(
                  size: 26,
                  color: cs.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Hỏi ghi chú',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Đóng',
                icon: const Icon(Icons.close_rounded),
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Search Bar (Spotlight pill style)
          Container(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.35)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                const SizedBox(width: 10),
                Icon(Icons.search_rounded, size: 20, color: cs.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: queryController,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (val) => runLocalPreview(val),
                    onSubmitted: (_) => runAiQuery(),
                    decoration: InputDecoration(
                      hintText: 'Tìm hoặc hỏi ghi chú...',
                      hintStyle: TextStyle(color: cs.onSurfaceVariant.withValues(alpha: 0.75), fontSize: 14),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
                if (queryController.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.clear_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      queryController.clear();
                      setSheetState(() {
                        answer = null;
                        hasSubmittedAi = false;
                      });
                      runLocalPreview('');
                    },
                  ),
                FilledButton.icon(
                  onPressed: searching ? null : () => runAiQuery(),
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                  icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                  label: const Text('Hỏi'),
                ),
              ],
            ),
          ),
          // Quick suggestion chips
          if (!hasSubmittedAi && queryController.text.isEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: quickPrompts
                  .map(
                    (p) => ActionChip(
                      avatar: Icon(Icons.bolt_rounded, size: 15, color: cs.primary),
                      label: Text(p, style: const TextStyle(fontSize: 12)),
                      shape: const StadiumBorder(),
                      side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
                      onPressed: () => runAiQuery(p),
                    ),
                  )
                  .toList(),
            ),
          ],
          if (searching) ...[
            const SizedBox(height: 22),
            Center(
              child: Column(
                children: [
                  const M3ELoadingIndicator(size: 36, contained: true),
                  const SizedBox(height: 8),
                  Text(
                    'Đang trả lời...',
                    style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
          // Answer Card
          if (answer != null) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: cs.primary.withValues(alpha: 0.18)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tips_and_updates_outlined, size: 16, color: cs.primary),
                      const SizedBox(width: 6),
                      Text(
                        'Câu trả lời AI',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Sao chép',
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: answer!));
                          AppSnackBar.success(context, 'Đã sao chép câu trả lời');
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Flexible(
                    child: SingleChildScrollView(
                      child: MarkdownBody(
                        data: answer!,
                        selectable: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          // Ranked Citation Cards with Snippets
          if (hits.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              queryController.text.trim().isEmpty ? 'Gần đây' : 'Kết quả',
              style: theme.textTheme.labelMedium?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: hits.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (_, idx) {
                  final hit = hits[idx];
                  final title = hit.note.title.trim().isEmpty
                      ? 'Không có tiêu đề'
                      : hit.note.title;
                  final pct = (hit.normalizedScore * 100).round();
                  return Material(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => QuillEditorScreen(note: hit.note)),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.article_outlined, size: 18, color: cs.primary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (queryController.text.trim().isNotEmpty)
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: cs.primaryContainer.withValues(alpha: 0.75),
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: Text(
                                            '$pct%',
                                            style: theme.textTheme.labelSmall?.copyWith(
                                              color: cs.onPrimaryContainer,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (hit.snippet.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      hit.snippet,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ] else if (queryController.text.trim().isNotEmpty && !searching) ...[
            const SizedBox(height: 14),
            Center(
              child: Text(
                'Không tìm thấy ghi chú phù hợp với "${queryController.text.trim()}".',
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ],
      );
    }

    if (isWide) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final cs = Theme.of(ctx).colorScheme;
            return Dialog(
              backgroundColor: cs.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.35)),
              ),
              insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: SingleChildScrollView(
                    child: buildRagContent(ctx, setSheetState),
                  ),
                ),
              ),
            );
          },
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheetState) => SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: buildRagContent(ctx, setSheetState),
              ),
            ),
          ),
        ),
      );
    }

    queryController.dispose();
  }

  Future<void> _sendMessage() async {
    final message = _textController.text.trim();
    if (message.isEmpty && _selectedImage == null) return;

    // Ensure we have a session
    if (_currentSessionId == null) {
      await _createNewSession();
    }

    final tempImagePath = _selectedImage?.path;
    String? imagePath = tempImagePath;
    
    // Save image to stable storage if exists
    if (tempImagePath != null) {
      final stablePath = await _saveImageToAppStorage(tempImagePath);
      if (stablePath != null) {
        imagePath = stablePath;
        // Goal 1: Clear Cache immediately after copying
        try {
          final tempFile = File(tempImagePath);
          if (await tempFile.exists()) {
            await tempFile.delete();
            print('🗑️ Deleted temp cache image: $tempImagePath');
          }
        } catch (e) {
          print('⚠️ Error deleting temp image: $e');
        }
      }
    }

    final mode = _selectedMode;
    
    // Process @ mentions: replace @"note_title" with actual note content
    String processedMessage = message;
    final mentionPattern = RegExp(r'@"([^"]+)"');
    final matches = mentionPattern.allMatches(message);
    
    for (final match in matches) {
      final noteTitle = match.group(1);
      if (noteTitle != null && _mentionedNotes.containsKey(noteTitle)) {
        final noteContent = _mentionedNotes[noteTitle]!;
        // Replace @"title" with the actual content for AI processing
        processedMessage = processedMessage.replaceFirst(
          match.group(0)!,
          '\n\n--- Nội dung ghi chú "$noteTitle" ---\n$noteContent\n--- Kết thúc ghi chú ---\n\n'
        );
      }
    }

    // Automatically attach the currently open note context when invoked from
    // an editor split-view so the user doesn't need to @mention or prefill.
    if (widget.initialNote != null) {
      final rawTitle = (widget.initialNote!['title'] ?? '').toString().trim();
      final displayTitle = rawTitle.isEmpty ? 'Không có tiêu đề' : rawTitle;
      final currentContent = (widget.initialNote!['content'] ?? '').toString();
      final alreadyMentioned = message.contains('@"$displayTitle"');
      if (!alreadyMentioned &&
          (rawTitle.isNotEmpty || currentContent.trim().isNotEmpty)) {
        processedMessage =
            '--- Ngữ cảnh ghi chú đang mở: "$displayTitle" ---\n$currentContent\n--- Kết thúc ghi chú ---\n\n$processedMessage';
      }
    }

    _textController.clear();
    setState(() {
      _chatHistory.add({
        'role': 'user',
        'message': message.isEmpty ? "[Hình ảnh]" : message, // Display original message with @"title"
        'image_path': imagePath,
      });
      _isLoading = true;
      _isCancelled = false;
      _selectedImage = null; // Clear image after send
    });
    _scrollToBottom();

    try {
      // Pass recent conversation context into the Agentic Harness (Groq Tool Calling)
      final historySlice = _chatHistory
          .where((m) => (m['message']?.toString() ?? '').isNotEmpty)
          .toList();
      final recent = historySlice.length > 8
          ? historySlice.sublist(historySlice.length - 8)
          : historySlice;
      final recentFormatted = recent
          .map((m) => {
                'role': (m['role'] ?? 'user').toString(),
                'message': (m['message'] ?? '').toString(),
              })
          .toList();

      final agentRes = await _aiService.sendAgentMessage(
        processedMessage,
        sessionId: _currentSessionId,
        displayMessage: message,
        recentHistory: recentFormatted,
        shouldCancel: () => _isCancelled,
      );

      final footerParts = <String>[];
      if (agentRes.actions.isNotEmpty) {
        footerParts.add('\n\n---\n_Đã thực hiện: ${agentRes.actions.join(' • ')}_');
      }
      if (agentRes.citations.isNotEmpty) {
        final citedNames = agentRes.citations.map((n) => '`${n.title}`').join(', ');
        footerParts.add('\n_Nguồn: $citedNames _');
      }
      final fullMessage = '${agentRes.answer}${footerParts.join()}';

      if (mounted) {
        setState(() {
          _chatHistory.add({
            'role': 'model',
            'message': fullMessage,
          });
        });
      }

      // Auto rename session if it's "Đoạn chat mới" using the first user message
      // Find current session title to match default
      final currentSession = _sessions.firstWhere((s) => s['id'] == _currentSessionId, orElse: () => {});
      final currentTitle = currentSession['title'] as String?;
      
      if ((currentTitle == 'Đoạn chat mới' || currentTitle == 'Đoạn chat cũ') && message.isNotEmpty) {
        // Generate a title from the user message (max 50 chars for better context)
        String newTitle = message.split('\n').first.trim();
        if (newTitle.length > 50) {
          newTitle = '${newTitle.substring(0, 50).trim()}...';
        }
        
        // Capitalize first letter
        if (newTitle.isNotEmpty) {
          newTitle = newTitle[0].toUpperCase() + newTitle.substring(1);
        }

        await _aiService.renameChatSession(_currentSessionId!, newTitle);
         _loadSessions(); // Refresh UI title silently
      }

    } catch (e) {
      if (e.toString().contains('Cancelled by user')) {
        return; // Ignore cancellation error
      }
      if (mounted) {
        AppSnackBar.error(context, 'Lỗi: $e');
        setState(() {
           _chatHistory.add({
            'role': 'model',
            'message': 'Đã xảy ra lỗi khi kết nối với Inkveil AI.',
          });
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
        _scrollToBottom();
      }
    }
  }

  @override
  void dispose() {
    _speechService.cancel();
    _authService.removeListener(_handleAuthChange);
    _scrollController.removeListener(_scrollListener);
    _textController.dispose();
    _scrollController.dispose();
    _textFocusNode.dispose();
    _mentionOverlay?.remove();
    _mentionOverlay = null;
    super.dispose();
  }

  Future<void> _toggleVoiceInput() async {
    if (_isListening) {
      final linuxTranscript = await _speechService.stopListening();
      if (!mounted) return;
      setState(() => _isListening = false);
      if (linuxTranscript != null && linuxTranscript.trim().isNotEmpty) {
        final sep = _voiceBaseText.trim().isEmpty ? '' : ' ';
        final updated = '${_voiceBaseText.trim()}$sep${linuxTranscript.trim()}';
        _textController.text = updated;
        _textController.selection = TextSelection.fromPosition(
          TextPosition(offset: updated.length),
        );
      }
      return;
    }

    _voiceBaseText = _textController.text;
    setState(() => _isListening = true);

    final err = await _speechService.startListening(
      onResult: (words, isFinal) {
        if (!mounted) return;
        final trimmed = words.trim();
        if (trimmed.isNotEmpty) {
          final sep = _voiceBaseText.trim().isEmpty ? '' : ' ';
          final updated = '${_voiceBaseText.trim()}$sep$trimmed';
          _textController.text = updated;
          _textController.selection = TextSelection.fromPosition(
            TextPosition(offset: updated.length),
          );
        }
        if (isFinal) {
          setState(() => _isListening = false);
        }
      },
    );

    if (err != null && mounted) {
      setState(() => _isListening = false);
      AppSnackBar.error(context, err);
    }
  }

  // === @ Mention Handling ===

  void _onTextChanged(String text) {
    // Only show suggestions for summary and noteExpert modes
    if (_selectedMode != AiMode.summary && 
        _selectedMode != AiMode.noteExpert) {
      if (_showMentionSuggestions) {
        _hideMentionOverlay();
      }
      return;
    }

    // Find the last @ in text
    final lastAtIndex = text.lastIndexOf('@');
    if (lastAtIndex == -1) {
      if (_showMentionSuggestions) {
        _hideMentionOverlay();
      }
      return;
    }

    // Check if @ is followed by search query
    final afterAt = text.substring(lastAtIndex + 1);
    
    // If there's a space after @, hide suggestions
    if (afterAt.contains(' ')) {
      if (_showMentionSuggestions) {
        _hideMentionOverlay();
      }
      return;
    }

    // Search notes with the query after @
    _searchNotesForMention(afterAt);
  }

  Future<void> _searchNotesForMention(String query) async {
    try {
      final notes = await _aiService.searchNotes(query);
      
      if (mounted) {
        setState(() {
          _mentionSuggestions = notes.take(5).toList(); // Limit to 5 suggestions
          _currentMentionQuery = query;
        });

        if (_mentionSuggestions.isNotEmpty) {
          _showMentionOverlay();
        } else {
          _hideMentionOverlay();
        }
      }
    } catch (e) {
      // Silently fail - don't interrupt user typing
    }
  }

  void _showMentionOverlay() {
    if (_mentionOverlay != null || !mounted) return;

    _showMentionSuggestions = true;

    _mentionOverlay = OverlayEntry(
      builder: (context) => Positioned(
        bottom: MediaQuery.of(context).viewInsets.bottom + 240, // Higher above keyboard to avoid blocking input
        left: 16,
        right: 16,
        child: Material(
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(maxHeight: 200),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _mentionSuggestions.length,
              separatorBuilder: (context, index) => Divider(
                height: 1,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              itemBuilder: (context, index) {
                final note = _mentionSuggestions[index];
                final title = note['title'] ?? 'Không có tiêu đề';
                final content = note['content'] ?? '';
                final preview = content.length > 50 
                    ? '${content.substring(0, 50)}...' 
                    : content;

                return ListTile(
                  dense: true,
                  leading: Icon(
                    Icons.note_outlined,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: preview.isNotEmpty
                      ? Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        )
                      : null,
                  onTap: () => _onNoteMentionSelected(note),
                );
              },
            ),
          ),
        ),
      ),
    );

    Overlay.of(context).insert(_mentionOverlay!);
  }

  void _hideMentionOverlay() {
    _mentionOverlay?.remove();
    _mentionOverlay = null;
    _showMentionSuggestions = false;
    setState(() {
      _mentionSuggestions = [];
      _currentMentionQuery = '';
    });
  }

  void _onNoteMentionSelected(Map<String, dynamic> note) {
    final text = _textController.text;
    final lastAtIndex = text.lastIndexOf('@');
    
    if (lastAtIndex != -1) {
      final noteTitle = note['title'] ?? 'Không có tiêu đề';
      final noteContent = note['content'] ?? '';
      
      // Store note content for later processing when sending message
      _mentionedNotes[noteTitle] = noteContent;
      if (note['id'] != null) {
        _mentionedNoteIds[noteTitle] = note['id'] as int;
      }
      
      // Replace @query with just @"note_title" - don't insert the content
      final beforeAt = text.substring(0, lastAtIndex);
      final afterAtQuery = text.substring(lastAtIndex);
      final spaceIndex = afterAtQuery.indexOf(' ');
      final afterMention = spaceIndex != -1 ? afterAtQuery.substring(spaceIndex) : '';
      
      final newText = '$beforeAt@"$noteTitle"$afterMention';
      
      _textController.text = newText;
      _textController.selection = TextSelection.fromPosition(
        TextPosition(offset: (beforeAt.length + noteTitle.length + 3).toInt()), // +3 for @""
      );
    }

    _hideMentionOverlay();
    _textFocusNode.requestFocus();
  }

  void _showAttachmentOptions() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Wrap(
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library),
                title: const Text('Thư viện'),
                onTap: () {
                  Navigator.pop(context);
                  _pickImage(ImageSource.gallery);
                },
              ),
              ListTile(
                leading: const Icon(Icons.camera_alt),
                title: const Text('Camera'),
                onTap: () {
                  Navigator.pop(context);
                  _pickImage(ImageSource.camera);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  void _showModeSelection() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Text('Chọn chế độ AI', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
              ),
              _buildModeItem(AiMode.chat, 'Trò chuyện', Icons.chat_bubble_outline),
              _buildModeItem(AiMode.solve, 'Giải bài', Icons.calculate_outlined),
              _buildModeItem(AiMode.solveAdvanced, 'Giải bài chuyên sâu', Icons.school_outlined),
              _buildModeItem(AiMode.summary, 'Tóm tắt ghi chú', Icons.summarize_outlined),
              _buildModeItem(AiMode.noteExpert, 'Chuyên gia Ghi chú', Icons.psychology_outlined),
              _buildModeItem(AiMode.translate, 'Dịch thuật', Icons.translate_outlined),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );
  }

  Widget _buildModeItem(AiMode mode, String title, IconData icon) {
    bool isSelected = _selectedMode == mode;
    return ListTile(
      leading: Icon(icon, color: isSelected ? Theme.of(context).colorScheme.primary : null),
      title: Text(title, style: TextStyle(
        color: isSelected ? Theme.of(context).colorScheme.primary : null,
        fontWeight: isSelected ? FontWeight.bold : null,
      )),
      trailing: isSelected ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
      onTap: () {
        setState(() => _selectedMode = mode);
        Navigator.pop(context);
      },
    );
  }

  String _getModeName(AiMode mode) {
    switch (mode) {
      case AiMode.chat: return 'Trò chuyện';
      case AiMode.solve: return 'Giải bài';
      case AiMode.solveAdvanced: return 'Giải bài chuyên sâu';
      case AiMode.summary: return 'Tóm tắt';
      case AiMode.noteExpert: return 'Chuyên gia Ghi chú';
      case AiMode.translate: return 'Dịch thuật';
      case AiMode.companion: return 'Bạn đồng hành';
      case AiMode.suggest: return 'Gợi ý từ';
    }
  }

  IconData _getModeIcon(AiMode mode) {
    switch (mode) {
      case AiMode.chat: return Icons.chat_bubble_outline;
      case AiMode.solve: return Icons.calculate_outlined;
      case AiMode.solveAdvanced: return Icons.school_outlined;
      case AiMode.summary: return Icons.summarize_outlined;
      case AiMode.noteExpert: return Icons.psychology_outlined;
      case AiMode.translate: return Icons.translate_outlined;
      case AiMode.companion: return Icons.auto_awesome;
      case AiMode.suggest: return Icons.lightbulb_outline;
    }
  }

  // === Smart Edit Logic ===

  Future<void> _applySuggestion(int noteId, String original, String replacement) async {
    try {
      final noteService = LocalDatabaseService();
      final note = await noteService.getNoteById(noteId);
      
      if (note == null) {
        AppSnackBar.error(context, 'Không tìm thấy ghi chú gốc!');
        return;
      }

      if (note.content == null) return;

      // Perform replacement
      // Use replaceFirst to change only the targeted instance
      // We assume the AI provides enough context or the user applies linearly.
      // Ideally, specific indices would be better, but text matching is safer for "fuzzy" AI context.
      
      if (!note.content!.contains(original)) {
        AppSnackBar.error(context, 'Không tìm thấy đoạn văn bản gốc trong ghi chú. Có thể ghi chú đã thay đổi.');
        return;
      }

      final newContent = note.content!.replaceFirst(original, replacement);
      
      // Update note
      final updatedNote = note.copyWith(
        content: newContent,
        updatedAt: DateTime.now(),
      );
      
      await noteService.upsertNote(updatedNote, isSynced: false);
      
      AppSnackBar.success(context, 'Đã áp dụng sửa đổi thành công!');
      
      // Update local cache if needed, though mentions are only for sending
      if (_mentionedNotes.containsKey(note.title)) {
        _mentionedNotes[note.title] = newContent;
      }

    } catch (e) {
      AppSnackBar.error(context, 'Lỗi khi áp dụng: $e');
    }
  }

  Widget _buildSuggestionCard(dynamic suggestion, ThemeData theme) {
    if (suggestion is! Map) return const SizedBox.shrink();
    
    final original = suggestion['original'] ?? '';
    final replacement = suggestion['replacement'] ?? '';
    final reason = suggestion['reason'] ?? '';
    final type = suggestion['type'] ?? 'improvement';
    final isCritical = type == 'critical';

    // Try to find target note ID
    // We use the most recently mentioned note as the target context
    // This assumes the AI conversation is about the last mentioned note
    final int? targetNoteId = _mentionedNoteIds.isNotEmpty ? _mentionedNoteIds.values.last : null;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: theme.colorScheme.surface,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isCritical ? theme.colorScheme.error : theme.colorScheme.primary.withOpacity(0.3),
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isCritical ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                  size: 16,
                  color: isCritical ? theme.colorScheme.error : theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    reason,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isCritical ? theme.colorScheme.error : theme.colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 16),
            const Text('Gốc:', style: TextStyle(fontSize: 12, color: Colors.grey)),
            Text(
              original,
              style: TextStyle(
                color: theme.colorScheme.onSurface,
                decoration: TextDecoration.lineThrough,
                decorationColor: Colors.red.withOpacity(0.5),
                decorationThickness: 2,
              ),
            ),
            const SizedBox(height: 8),
            const Text('Đề xuất:', style: TextStyle(fontSize: 12, color: Colors.grey)),
            Text(
              replacement,
              style: TextStyle(
                color: Colors.green[700],
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: targetNoteId == null 
                    ? null 
                    : () => _applySuggestion(targetNoteId, original, replacement),
                icon: const Icon(Icons.check, size: 16),
                label: const Text('Áp dụng'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: theme.colorScheme.primaryContainer,
                  foregroundColor: theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Helper method to build text with highlight support for ==text==
  Widget _buildMessageContent(String message, bool isUser, ThemeData theme) {
    // 1. Try to parse as JSON for Smart Suggestions (Only for Model)
    if (!isUser && message.trim().startsWith('[') && message.trim().endsWith(']')) {
      try {
        // Clean markdown code blocks if present (sometimes AI wraps JSON in ```json ... ```)
        String cleanJson = message;
        if (cleanJson.contains('```json')) {
          cleanJson = cleanJson.replaceAll('```json', '').replaceAll('```', '');
        } else if (cleanJson.contains('```')) {
          cleanJson = cleanJson.replaceAll('```', '');
        }
        
        final List<dynamic> suggestions = jsonDecode(cleanJson);
        if (suggestions.isNotEmpty && suggestions[0] is Map) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '🔎 Đã phân tích và tìm thấy ${suggestions.length} đề xuất sửa đổi:',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 12),
              ...suggestions.map((s) => _buildSuggestionCard(s, theme)).toList(),
            ],
          );
        }
      } catch (e) {
        // Not legitimate JSON or error parsing, fall through to normal text
      }
    }

    // Process ==text== highlighting
    final pattern = RegExp(r'==([^=]+)==');
    final matches = pattern.allMatches(message);
    
    if (matches.isEmpty) {
      // No highlights, use regular MarkdownBody
      return MarkdownBody(
        data: message,
        selectable: true,
        styleSheet: MarkdownStyleSheet(
          p: TextStyle(
            color: isUser
                ? theme.colorScheme.onPrimaryContainer
                : theme.colorScheme.onSurfaceVariant,
          ),
          code: TextStyle(
            backgroundColor: isUser 
               ? Colors.black.withOpacity(0.1) 
               : Colors.white.withOpacity(0.1),
            fontFamily: 'monospace',
          ),
          codeblockDecoration: BoxDecoration(
            color: isUser
                ? Colors.black.withOpacity(0.1)
                : Colors.black.withOpacity(0.05),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      );
    }
    
    // Has highlights - need custom rendering
    final List<TextSpan> spans = [];
    int lastIndex = 0;
    
    for (final match in matches) {
      // Add text before highlight
      if (match.start > lastIndex) {
        final beforeText = message.substring(lastIndex, match.start);
        spans.add(TextSpan(
          text: beforeText,
          style: TextStyle(
            color: isUser
                ? theme.colorScheme.onPrimaryContainer
                : theme.colorScheme.onSurfaceVariant,
          ),
        ));
      }
      
      // Add highlighted text
      final highlightedText = match.group(1) ?? '';
      spans.add(TextSpan(
        text: highlightedText,
        style: TextStyle(
          backgroundColor: theme.colorScheme.primary.withOpacity(0.3),
          color: isUser
              ? theme.colorScheme.onPrimaryContainer
              : theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ));
      
      lastIndex = match.end;
    }
    
    // Add remaining text
    if (lastIndex < message.length) {
      final remainingText = message.substring(lastIndex);
      spans.add(TextSpan(
        text: remainingText,
        style: TextStyle(
          color: isUser
              ? theme.colorScheme.onPrimaryContainer
              : theme.colorScheme.onSurfaceVariant,
        ),
      ));
    }
    
    return SelectableText.rich(
      TextSpan(children: spans),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return Scaffold(
      key: _scaffoldKey,
      drawer: Drawer(
        backgroundColor: theme.colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Compact M3E header (replaces oversized legacy DrawerHeader)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
                child: Row(
                  children: [
                    Text(
                      'Lịch sử',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Đóng',
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                child: FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(context); // Close drawer
                    _createNewSession();
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text(
                    'Cuộc trò chuyện mới',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                    shape: const StadiumBorder(),
                    backgroundColor: theme.colorScheme.primaryContainer,
                    foregroundColor: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),

              if (_sessions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 2, 18, 6),
                  child: Text(
                    'Gần đây',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
                    ),
                  ),
                ),

              Expanded(
                child: _sessions.isEmpty
                    ? Center(
                        child: Text(
                          'Chưa có cuộc trò chuyện nào',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
                        itemCount: _sessions.length,
                        itemBuilder: (context, index) {
                          final session = _sessions[index];
                          final isSelected = session['id'] == _currentSessionId;

                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Dismissible(
                                key: Key('session_${session['id']}'),
                                direction: DismissDirection.endToStart,
                                background: Container(
                                  alignment: Alignment.centerRight,
                                  padding: const EdgeInsets.only(right: 16),
                                  color: theme.colorScheme.errorContainer,
                                  child: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 19,
                                    color: theme.colorScheme.onErrorContainer,
                                  ),
                                ),
                                confirmDismiss: (direction) async {
                                  return await showDialog(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                      title: const Text('Xóa cuộc trò chuyện?'),
                                      content: const Text(
                                        'Bạn có chắc muốn xóa cuộc hội thoại này không?',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(context, false),
                                          child: const Text('Hủy'),
                                        ),
                                        TextButton(
                                          onPressed: () => Navigator.pop(context, true),
                                          child: const Text('Xóa'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                                onDismissed: (direction) {
                                  _deleteSession(session['id']);
                                },
                                child: Material(
                                  color: isSelected
                                      ? theme.colorScheme.primaryContainer.withValues(alpha: 0.65)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(14),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: () {
                                      if (!isSelected) {
                                        _switchSession(session['id']);
                                      } else {
                                        Navigator.pop(context);
                                      }
                                    },
                                    onLongPress: () {
                                      _renameSession(session['id'], session['title']);
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                                      child: Row(
                                        children: [
                                          Icon(
                                            isSelected
                                                ? Icons.chat_bubble_rounded
                                                : Icons.chat_bubble_outline_rounded,
                                            size: 16,
                                            color: isSelected
                                                ? theme.colorScheme.onPrimaryContainer
                                                : theme.colorScheme.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              session['title'] ?? 'Đoạn chat',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: isSelected
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: isSelected
                                                    ? theme.colorScheme.onPrimaryContainer
                                                    : theme.colorScheme.onSurface,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: 'Xóa',
                                            icon: Icon(
                                              Icons.delete_outline_rounded,
                                              size: 17,
                                              color: theme.colorScheme.onSurfaceVariant
                                                  .withValues(alpha: 0.65),
                                            ),
                                            visualDensity: VisualDensity.compact,
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 30,
                                              minHeight: 30,
                                            ),
                                            onPressed: () {
                                              showDialog(
                                                context: context,
                                                builder: (context) => AlertDialog(
                                                  title: const Text('Xóa cuộc trò chuyện?'),
                                                  content: const Text(
                                                    'Bạn có chắc muốn xóa cuộc hội thoại này không? Hành động này không thể hoàn tác.',
                                                  ),
                                                  actions: [
                                                    TextButton(
                                                      onPressed: () => Navigator.pop(context),
                                                      child: const Text('Hủy'),
                                                    ),
                                                    TextButton(
                                                      onPressed: () {
                                                        Navigator.pop(context);
                                                        _deleteSession(session['id']);
                                                      },
                                                      child: Text(
                                                        'Xóa',
                                                        style: TextStyle(
                                                          color: theme.colorScheme.error,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: Column(
          children: [
            const Text('Inkveil AI'),
            Text('Trợ lý ghi chú thông minh', style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary)),
          ],
        ),
        centerTitle: true,
        leading: Padding(
          padding: const EdgeInsets.all(8.0),
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceVariant,
              shape: BoxShape.circle,
            ),
            child: IconButton(
              icon: const Icon(Icons.menu),
              onPressed: () {
                 _scaffoldKey.currentState?.openDrawer();
              },
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Hỏi kho ghi chú (RAG có trích dẫn)',
            icon: const Icon(Icons.manage_search),
            onPressed: _openRagCitationSheet,
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              // Chat Area
              Expanded(
                child: _chatHistory.isEmpty
                    ? _buildEmptyAiWorkspace(theme)
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.only(left: 16, right: 16, top: 16, bottom: 8),
                        itemCount: _chatHistory.length + (_isLoading ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == _chatHistory.length) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8.0),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.surfaceVariant,
                                    borderRadius: const BorderRadius.only(
                                      topLeft: Radius.circular(20),
                                      topRight: Radius.circular(20),
                                      bottomLeft: Radius.zero,
                                      bottomRight: Radius.circular(20),
                                    ),
                                  ),
                                  child: TypingIndicator(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            );
                          }

                          final chat = _chatHistory[index];
                          final isUser = chat['role'] == 'user';

                          return Align(
                            alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              constraints: BoxConstraints(
                                maxWidth: MediaQuery.of(context).size.width * 0.85,
                              ),
                              decoration: BoxDecoration(
                                color: isUser
                                    ? theme.colorScheme.primaryContainer
                                    : theme.colorScheme.surfaceVariant,
                                borderRadius: BorderRadius.only(
                                  topLeft: const Radius.circular(20),
                                  topRight: const Radius.circular(20),
                                  bottomLeft: isUser ? const Radius.circular(20) : Radius.zero,
                                  bottomRight: isUser ? Radius.zero : const Radius.circular(20),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (chat['image_path'] != null && File(chat['image_path']).existsSync())
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8.0),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(maxHeight: 200),
                                          child: Image.file(
                                            File(chat['image_path']),
                                            fit: BoxFit.cover,
                                          ),
                                        ),
                                      ),
                                    ),
                                  _buildMessageContent(
                                    chat['message'] ?? '',
                                    isUser,
                                    theme,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
              
              // Image Preview
              if (_selectedImage != null)
                Container(
                  height: 100,
                  padding: const EdgeInsets.all(8),
                  alignment: Alignment.centerLeft,
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(File(_selectedImage!.path), height: 80, width: 80, fit: BoxFit.cover),
                      ),
                      Positioned(
                        top: 0,
                        right: 0,
                        child: InkWell(
                          onTap: () => setState(() => _selectedImage = null),
                          child: Container(
                            decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                            child: const Icon(Icons.close, color: Colors.white, size: 20),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),



              // Language Selector for Translate Mode
              if (_selectedMode == AiMode.translate)
                Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant.withOpacity(0.5))),
                  ),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: _languages.length,
                    separatorBuilder: (context, index) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final lang = _languages[index];
                      final isSelected = lang == _targetLanguage;
                      return ChoiceChip(
                        label: Text(lang),
                        selected: isSelected,
                        onSelected: (selected) {
                          if (selected) setState(() => _targetLanguage = lang);
                        },
                        selectedColor: theme.colorScheme.primaryContainer,
                        labelStyle: TextStyle(
                          color: isSelected ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurface,
                          fontWeight: isSelected ? FontWeight.bold : null,
                        ),
                        showCheckmark: false,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        visualDensity: VisualDensity.compact,
                      );
                    },
                  ),
                ),

              // Attached active note context chip (when opened from editor)
              if (widget.initialNote != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.description_outlined,
                            size: 14,
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Ngữ cảnh: ${(widget.initialNote!['title'] ?? '').toString().trim().isEmpty ? 'Không có tiêu đề' : widget.initialNote!['title']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: theme.colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // Floating M3E Composer Pill
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        constraints: const BoxConstraints(minHeight: 54),
                        padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: _isListening
                                ? Colors.redAccent.withValues(alpha: 0.75)
                                : theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
                            width: _isListening ? 1.4 : 0.8,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: theme.brightness == Brightness.dark ? 0.28 : 0.06,
                              ),
                              offset: const Offset(0, 4),
                              blurRadius: 16,
                              spreadRadius: -2,
                            ),
                          ],
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            // Add Button (Attachments)
                            SizedBox(
                              width: 40,
                              height: 40,
                              child: IconButton(
                                onPressed: _showAttachmentOptions,
                                tooltip: 'Thêm ảnh',
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  Icons.add_rounded,
                                  size: 22,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),

                            // Text Input
                            Expanded(
                              child: TextField(
                                controller: _textController,
                                focusNode: _textFocusNode,
                                onChanged: _onTextChanged,
                                onSubmitted: (_) => _sendMessage(),
                                maxLines: 5,
                                minLines: 1,
                                style: const TextStyle(fontSize: 14, height: 1.35),
                                textAlignVertical: TextAlignVertical.center,
                                decoration: InputDecoration(
                                  hintText: _isListening
                                      ? 'Đang nghe... hãy nói'
                                      : widget.initialNote != null
                                          ? 'Hỏi về ghi chú...'
                                          : _selectedMode == AiMode.chat
                                              ? 'Hỏi Inkveil AI...'
                                              : (_selectedMode == AiMode.summary ||
                                                      _selectedMode == AiMode.noteExpert)
                                                  ? 'Nhập yêu cầu hoặc gõ @ để chọn ghi chú...'
                                                  : _selectedMode == AiMode.translate
                                                      ? 'Nhập văn bản cần dịch sang $_targetLanguage...'
                                                      : 'Nhập yêu cầu ${_getModeName(_selectedMode).toLowerCase()}...',
                                  hintMaxLines: 1,
                                  hintStyle: TextStyle(
                                    fontSize: 14,
                                    color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  border: InputBorder.none,
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                                ),
                              ),
                            ),

                            // Voice Mic Button
                            SizedBox(
                              width: 40,
                              height: 40,
                              child: IconButton(
                                onPressed: _toggleVoiceInput,
                                tooltip: _isListening ? 'Dừng ghi âm' : 'Nói để nhập',
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  _isListening ? Icons.stop_rounded : Icons.mic_none_rounded,
                                  color: _isListening
                                      ? Colors.redAccent
                                      : theme.colorScheme.onSurfaceVariant,
                                  size: 20,
                                ),
                              ),
                            ),

                            const SizedBox(width: 2),

                            // Filled Circular Send / Stop Button
                            SizedBox(
                              width: 40,
                              height: 40,
                              child: IconButton.filled(
                                onPressed: _isLoading ? _cancelGeneration : _sendMessage,
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  _isLoading ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                                  size: 20,
                                ),
                                tooltip: _isLoading ? 'Dừng' : 'Gửi',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),

          // Scroll to Bottom Button (Centered with better hit testing)
          if (_showScrollToBottom)
            Positioned(
              left: 0,
              right: 0,
              bottom: 85 + MediaQuery.of(context).padding.bottom,
              child: Center(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _scrollToBottom,
                    borderRadius: BorderRadius.circular(30),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface.withOpacity(0.9),
                        shape: BoxShape.circle,
                        border: Border.all(color: theme.colorScheme.primary.withOpacity(0.2)),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.15),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.keyboard_double_arrow_down,
                        color: theme.colorScheme.primary,
                        size: 28,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyAiWorkspace(ThemeData theme) {
    final cs = theme.colorScheme;

    void applyPrompt(AiMode mode, String prompt) {
      setState(() {
        _selectedMode = mode;
        _textController.text = prompt;
        _textController.selection = TextSelection.fromPosition(
          TextPosition(offset: prompt.length),
        );
      });
      _textFocusNode.requestFocus();
    }

    final actions = <({IconData icon, String title, String subtitle, VoidCallback onTap})>[
      (
        icon: Icons.summarize_outlined,
        title: 'Tóm tắt ghi chú',
        subtitle: 'Rút gọn các ý chính quan trọng',
        onTap: () => applyPrompt(AiMode.summary, 'Tóm tắt những ý chính trong ghi chú của tôi: '),
      ),
      (
        icon: Icons.manage_search_rounded,
        title: 'Hỏi kho ghi chú',
        subtitle: 'Tìm nhanh bằng RAG có trích dẫn',
        onTap: _openRagCitationSheet,
      ),
      (
        icon: Icons.checklist_rounded,
        title: 'Lập kế hoạch',
        subtitle: 'Biến ý tưởng thành việc cần làm',
        onTap: () => applyPrompt(
          AiMode.noteExpert,
          'Chuyển nội dung sau thành kế hoạch và checklist cụ thể: ',
        ),
      ),
      (
        icon: Icons.translate_rounded,
        title: 'Dịch thuật',
        subtitle: 'Dịch mượt giữ nguyên ngữ cảnh',
        onTap: () => applyPrompt(AiMode.translate, ''),
      ),
      (
        icon: Icons.calculate_outlined,
        title: 'Giải bài & phân tích',
        subtitle: 'Trình bày lời giải từng bước',
        onTap: () => applyPrompt(AiMode.solve, ''),
      ),
      (
        icon: Icons.auto_fix_high_rounded,
        title: 'Biên tập ghi chú',
        subtitle: 'Chỉnh sửa rõ ràng, mạch lạc hơn',
        onTap: () => applyPrompt(
          AiMode.noteExpert,
          'Viết lại nội dung sau cho rõ ràng và chuyên nghiệp hơn: ',
        ),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 680;
        final cardWidth = isWide ? 220.0 : (constraints.maxWidth - 44).clamp(140.0, 260.0);

        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  InkveilAiMark(
                    size: isWide ? 82 : 64,
                    color: cs.primary.withValues(alpha: 0.82),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Bắt đầu ${_getModeName(_selectedMode).toLowerCase()} với Inkveil AI',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Chọn nhanh tác vụ bên dưới hoặc gõ @ để gắn ghi chú cụ thể',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.center,
                    children: actions.map((a) {
                      return SizedBox(
                        width: isWide ? cardWidth : (constraints.maxWidth >= 340 ? (constraints.maxWidth - 52) / 2 : constraints.maxWidth - 40),
                        child: Material(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(18),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(18),
                            onTap: a.onTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: cs.primaryContainer.withValues(alpha: 0.7),
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: Icon(a.icon, size: 18, color: cs.onPrimaryContainer),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    a.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    a.subtitle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      height: 1.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.shield_outlined,
                        size: 14,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Veil Keep và ghi chú có khóa luôn được cô lập khỏi AI',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
