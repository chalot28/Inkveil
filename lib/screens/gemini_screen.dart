import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/imported_document.dart';
import '../models/note.dart';
import '../models/research_space.dart';
import '../services/ai_service.dart';
import '../services/worker_api_client.dart';
import '../services/document_import_service.dart';
import '../services/document_parser_service.dart';
import '../services/local_database_service.dart';
import '../services/rag_index_service.dart';
import '../services/speech_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/research_sources_sheet.dart';
import '../widgets/typing_indicator.dart';
import '../services/auth_service.dart';
import 'document_viewer_screen.dart';
import 'quill_editor_screen.dart';

class GeminiScreen extends StatefulWidget {
  final Map<String, String>? initialNote;
  final String Function()? getLiveNoteTitle;
  final String Function()? getLiveNoteContent;
  final ValueChanged<String>? onInsertToNote;
  final ValueChanged<String>? onReplaceNote;
  final List<Map<String, dynamic>>? companionMessages;
  final ValueChanged<List<Map<String, dynamic>>>? onCompanionMessagesChanged;

  const GeminiScreen({
    super.key,
    this.initialNote,
    this.getLiveNoteTitle,
    this.getLiveNoteContent,
    this.onInsertToNote,
    this.onReplaceNote,
    this.companionMessages,
    this.onCompanionMessagesChanged,
  });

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

  // NotebookLM-style Local Document Sources (PDF, DOCX, XLSX, MD, TXT)
  final DocumentImportService _docImportService = DocumentImportService();
  List<ImportedDocument> _importedDocs = const [];
  List<DocumentChunk> _allDocChunks = const [];
  Set<int> _selectedDocIds = {};
  bool _isImportingDocs = false;
  ImportProgress _docImportProgress = const ImportProgress(0, '');
  ImportCancellationToken? _docCancelToken;
  bool _showSessionsPanel = true;
  bool _showSourcesPanel = true;

  // Research Spaces (Multi-Thread Workspaces + Self-Learning Notebook)
  List<ResearchSpace> _spaces = const [];
  int? _activeSpaceId; // null = Mặc định
  List<SpaceMemoryEntry> _spaceMemories = const [];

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

  // Model family & reasoning effort selector ("fast" | "balanced", "low" | "high" | "max")
  static const String _prefModelFamily = 'inkveil_ai_model_family';
  static const String _prefReasoningEffort = 'inkveil_ai_reasoning_effort';
  String _selectedModelFamily = 'fast';
  String _selectedReasoningEffort = 'low';
  Set<String> _allowedModelTiers = {'fast'};

  String get _resolvedModelTier {
    if (_selectedModelFamily == 'fast') return 'fast';
    if (_selectedReasoningEffort == 'max') return 'reasoning';
    return 'balanced';
  }

  String get _modelButtonLabel {
    if (_selectedModelFamily == 'fast') return 'Fast';
    switch (_selectedReasoningEffort) {
      case 'max':
        return 'Balanced · Max';
      case 'high':
        return 'Balanced · High';
      default:
        return 'Balanced · Low';
    }
  }

  Future<void> _loadModelPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedFamily = prefs.getString(_prefModelFamily) ?? 'fast';
      final savedEffort = prefs.getString(_prefReasoningEffort) ?? 'low';
      Set<String> allowed = {'fast'};
      if (WorkerApiClient().isConfigured && _authService.isLoggedIn) {
        try {
          final q = await WorkerApiClient().getAiQuota();
          final rawList = q['allowed_model_tiers'];
          if (rawList is List && rawList.isNotEmpty) {
            allowed = rawList.map((e) => e.toString().toLowerCase()).toSet();
          }
        } catch (_) {}
      }
      var family = savedFamily == 'balanced' ? 'balanced' : 'fast';
      var effort = (savedEffort == 'high' || savedEffort == 'max') ? savedEffort : 'low';
      if (family == 'balanced' && !allowed.contains('balanced')) {
        family = 'fast';
        effort = 'low';
      }
      if (effort == 'max' && !allowed.contains('reasoning')) {
        effort = allowed.contains('balanced') ? 'high' : 'low';
      }
      if (!mounted) return;
      setState(() {
        _allowedModelTiers = allowed;
        _selectedModelFamily = family;
        _selectedReasoningEffort = family == 'fast' ? 'low' : effort;
      });
    } catch (_) {}
  }

  Future<void> _saveModelPreferences(String family, String effort) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefModelFamily, family);
      await prefs.setString(_prefReasoningEffort, effort);
    } catch (_) {}
  }

  final GlobalKey _modelButtonKey = GlobalKey();
  bool _isModelMenuOpen = false;

  void _selectModel(String family, String effort) {
    final finalEffort = family == 'fast' ? 'low' : effort;
    setState(() {
      _selectedModelFamily = family;
      _selectedReasoningEffort = finalEffort;
    });
    _saveModelPreferences(family, finalEffort);
  }

  Future<void> _showModelPickerMenu() async {
    final renderBox =
        _modelButtonKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (renderBox == null || overlay == null) return;

    final canBalanced = _allowedModelTiers.contains('balanced');
    final canMax = _allowedModelTiers.contains('reasoning');
    final buttonTopLeft =
        renderBox.localToGlobal(Offset.zero, ancestor: overlay);
    final buttonSize = renderBox.size;
    const menuWidth = 224.0;
    final left = (buttonTopLeft.dx + (buttonSize.width - menuWidth) / 2)
        .clamp(12.0, overlay.size.width - menuWidth - 12.0);
    final top = buttonTopLeft.dy + buttonSize.height + 6;

    setState(() => _isModelMenuOpen = true);
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Đóng chọn model',
        barrierColor: Colors.black.withValues(alpha: 0.04),
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (ctx, _, __) {
          final cs = Theme.of(ctx).colorScheme;
          return Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: menuWidth,
                child: Material(
                  color: cs.surfaceContainerLowest,
                  elevation: 10,
                  shadowColor: Colors.black.withValues(alpha: 0.12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: () {
                            _selectModel('fast', 'low');
                            Navigator.pop(ctx);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.bolt_rounded, size: 17, color: cs.primary),
                                const SizedBox(width: 9),
                                Text(
                                  'Fast',
                                  style: Theme.of(ctx)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                const Spacer(),
                                if (_selectedModelFamily == 'fast')
                                  Icon(Icons.check_rounded, size: 17, color: cs.primary)
                                else
                                  Text(
                                    'Nhanh',
                                    style: Theme.of(ctx)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(color: cs.onSurfaceVariant),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: canBalanced
                              ? () {
                                  final nextEffort =
                                      _selectedModelFamily == 'balanced'
                                          ? _selectedReasoningEffort
                                          : 'high';
                                  _selectModel('balanced', nextEffort);
                                  Navigator.pop(ctx);
                                }
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 17,
                                  color: canBalanced ? cs.primary : cs.outline,
                                ),
                                const SizedBox(width: 9),
                                Text(
                                  'Balanced',
                                  style: Theme.of(ctx)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: canBalanced
                                            ? cs.onSurface
                                            : cs.outline,
                                      ),
                                ),
                                const Spacer(),
                                if (_selectedModelFamily == 'balanced')
                                  Icon(Icons.check_rounded, size: 17, color: cs.primary)
                                else if (!canBalanced)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.secondaryContainer,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      'Pro',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: cs.onSecondaryContainer,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (canBalanced) ...[
                          const Divider(height: 10, indent: 8, endIndent: 8),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                            child: Row(
                              children: [
                                for (final item in const [
                                  ('low', 'Low'),
                                  ('high', 'High'),
                                  ('max', 'Max'),
                                ])
                                  Expanded(
                                    child: Builder(
                                      builder: (ctx) {
                                        final effort = item.$1;
                                        final label = item.$2;
                                        final enabled = effort == 'max'
                                            ? canMax
                                            : canBalanced;
                                        final isSelected =
                                            _selectedModelFamily == 'balanced' &&
                                                _selectedReasoningEffort == effort;
                                        return Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 2),
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(999),
                                            onTap: enabled
                                                ? () {
                                                    _selectModel('balanced', effort);
                                                    Navigator.pop(ctx);
                                                  }
                                                : null,
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(vertical: 5),
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? cs.primary
                                                    : Colors.transparent,
                                                borderRadius: BorderRadius.circular(999),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    label,
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      fontWeight: FontWeight.w600,
                                                      color: isSelected
                                                          ? cs.onPrimary
                                                          : (enabled
                                                              ? cs.onSurfaceVariant
                                                              : cs.outline),
                                                    ),
                                                  ),
                                                  if (effort == 'max' && !canMax) ...[
                                                    const SizedBox(width: 2),
                                                    Icon(
                                                      Icons.lock_outline_rounded,
                                                      size: 10,
                                                      color: cs.outline,
                                                    ),
                                                  ],
                                                ],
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
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        transitionBuilder: (ctx, anim, _, child) {
          final curved = CurvedAnimation(
            parent: anim,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.04),
                end: Offset.zero,
              ).animate(curved),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                alignment: Alignment.topCenter,
                child: child,
              ),
            ),
          );
        },
      );
    } finally {
      if (mounted) setState(() => _isModelMenuOpen = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _authService.addListener(_handleAuthChange);
    _loadModelPreferences();
    _loadSpaces();
    _loadSessions();
    _refreshImportedDocs();
    _scrollController.addListener(_scrollListener);

    // Handle initial note context silently without pre-filling the input box
    if (widget.initialNote != null) {
      final rawTitle = (widget.initialNote!['title'] ?? '').toString().trim();
      final title = rawTitle.isEmpty ? 'Không có tiêu đề' : rawTitle;
      final content = (widget.initialNote!['content'] ?? '').toString();
      _mentionedNotes[title] = content;
      _selectedMode = AiMode.noteExpert;
      if (widget.companionMessages != null && widget.companionMessages!.isNotEmpty) {
        _chatHistory = List<Map<String, dynamic>>.from(widget.companionMessages!);
      }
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

  Future<void> _loadSpaces() async {
    final spaces = await LocalDatabaseService().getAllResearchSpaces();
    if (!mounted) return;
    setState(() => _spaces = spaces);
    if (_activeSpaceId != null) {
      await _loadActiveSpaceState(_activeSpaceId!);
    }
  }

  Future<void> _loadActiveSpaceState(int spaceId) async {
    final db = LocalDatabaseService();
    final docIds = await db.getDocumentIdsForSpace(spaceId);
    final memories = await db.getSpaceMemories(spaceId);
    if (!mounted) return;
    setState(() {
      _selectedDocIds = docIds;
      _spaceMemories = memories;
    });
  }

  Future<void> _selectSpace(int? spaceId) async {
    if (spaceId == _activeSpaceId) return;
    setState(() {
      _activeSpaceId = spaceId;
      _currentSessionId = null;
      _chatHistory = [];
      if (spaceId == null) {
        _spaceMemories = const [];
        _selectedDocIds = {};
      }
    });
    if (spaceId != null) {
      await _loadActiveSpaceState(spaceId);
    }
    await _loadSessions();
  }

  Future<void> _showAllSpacesDialog() async {
    final searchCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final q = RagIndexService.normalizeText(searchCtrl.text);
          final filtered = q.isEmpty
              ? _spaces
              : _spaces
                  .where((sp) => RagIndexService.normalizeText(sp.title).contains(q))
                  .toList();
          return AlertDialog(
            title: Text('Tất cả Không gian (${_spaces.length})'),
            content: SizedBox(
              width: 380,
              height: 360,
              child: Column(
                children: [
                  TextField(
                    controller: searchCtrl,
                    autofocus: true,
                    onChanged: (_) => setDlgState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Tìm nhanh không gian (không dấu OK)...',
                      prefixIcon: Icon(Icons.search_rounded, size: 18),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(child: Text('Không tìm thấy Không gian phù hợp.'))
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, idx) {
                              final sp = filtered[idx];
                              final selected = sp.id == _activeSpaceId;
                              return ListTile(
                                dense: true,
                                leading: Icon(
                                  selected ? Icons.folder_rounded : Icons.folder_outlined,
                                  color: selected
                                      ? Theme.of(ctx).colorScheme.primary
                                      : null,
                                ),
                                title: Text(
                                  sp.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                selected: selected,
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _selectSpace(sp.id);
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Đóng'),
              ),
            ],
          );
        },
      ),
    );
    searchCtrl.dispose();
  }

  Future<void> _showCreateSpaceDialog() async {
    final ctrl = TextEditingController();
    final createdTitle = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tạo Không gian nghiên cứu'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'VD: Dự án Web DVTN, Nghiên cứu thị trường...',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Tạo'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (createdTitle == null || createdTitle.isEmpty) return;

    final db = LocalDatabaseService();
    final spaceId = await db.createResearchSpace(createdTitle);
    // Automatically attach currently selected docs into the new Space
    for (final docId in _selectedDocIds) {
      await db.attachDocumentToSpace(spaceId, docId);
    }
    await _loadSpaces();
    await _selectSpace(spaceId);
  }

  Future<void> _showAddMemoryDialog() async {
    final spaceId = _activeSpaceId;
    if (spaceId == null) return;
    final topicCtrl = TextEditingController();
    final contentCtrl = TextEditingController();
    String category = 'fact';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Ghi vào Sổ tay Không gian'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: category,
                decoration: const InputDecoration(labelText: 'Loại ghi nhớ'),
                items: const [
                  DropdownMenuItem(value: 'fact', child: Text('Sự thật (VD: ai làm dự án nào)')),
                  DropdownMenuItem(value: 'lesson', child: Text('Kinh nghiệm / Lỗi cần tránh')),
                  DropdownMenuItem(value: 'decision', child: Text('Quyết định đã chốt')),
                  DropdownMenuItem(value: 'open_question', child: Text('Câu hỏi mở')),
                ],
                onChanged: (v) => setDlgState(() => category = v ?? 'fact'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: topicCtrl,
                decoration: const InputDecoration(
                  labelText: 'Chủ đề ngắn',
                  hintText: 'VD: Nhân sự - Hằng',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: contentCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Nội dung',
                  hintText: 'VD: Hằng phụ trách dự án A, báo cáo thứ 6 hàng tuần.',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );

    final topic = topicCtrl.text.trim();
    final content = contentCtrl.text.trim();
    topicCtrl.dispose();
    contentCtrl.dispose();

    if (saved == true && content.isNotEmpty) {
      await LocalDatabaseService().addSpaceMemory(
        SpaceMemoryEntry(
          spaceId: spaceId,
          sessionId: _currentSessionId,
          category: category,
          topic: topic.isEmpty ? 'Ghi nhận' : topic,
          content: content,
          createdAt: DateTime.now(),
        ),
      );
      await _loadActiveSpaceState(spaceId);
    }
  }

  Future<void> _loadSessions() async {
    final sessions = await _aiService.getSessions(
      spaceId: _activeSpaceId,
      filterBySpace: true,
    );
    if (mounted) {
      setState(() {
        _sessions = sessions;
        if (widget.companionMessages == null) {
          _currentSessionId = null;
          _chatHistory = [];
        }
      });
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
    final id = await _aiService.createSession(title, spaceId: _activeSpaceId);
    if (mounted) {
      setState(() {
        _currentSessionId = id;
        _chatHistory = [];
      });
    }
    await _refreshSessionsListOnly();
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
                          MaterialPageRoute(
                            builder: (_) => QuillEditorScreen(
                              note: hit.note,
                              initialCharOffset: hit.charOffset,
                              initialHighlightText: hit.bestChunk,
                            ),
                          ),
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
      final rawTitle = (widget.getLiveNoteTitle?.call() ??
              widget.initialNote!['title'] ??
              '')
          .trim();
      final displayTitle = rawTitle.isEmpty ? 'Không có tiêu đề' : rawTitle;
      final currentContent = widget.getLiveNoteContent?.call() ??
          (widget.initialNote!['content'] ?? '').toString();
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
      widget.onCompanionMessagesChanged?.call(
        List<Map<String, dynamic>>.from(_chatHistory),
      );
      _isLoading = true;
      _isCancelled = false;
      _selectedImage = null; // Clear image after send
    });
    _scrollToBottom();

    try {
      // Pass recent raw conversation buffer matching CompressionProfile
      // (15 newest raw for Normal Chat, 18 newest raw for Research Space).
      final keepRawCount = _activeSpaceId == null ? 15 : 18;
      final historySlice = _chatHistory
          .where((m) => (m['message']?.toString() ?? '').isNotEmpty)
          .toList();
      final recent = historySlice.length > keepRawCount
          ? historySlice.sublist(historySlice.length - keepRawCount)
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
        spaceId: _activeSpaceId,
        displayMessage: message,
        recentHistory: recentFormatted,
        selectedDocIds: _activeSpaceId == null ? const <int>{} : _selectedDocIds,
        shouldCancel: () => _isCancelled,
        modelTier: _resolvedModelTier,
      );

      if (_activeSpaceId != null) {
        final freshMemories =
            await LocalDatabaseService().getSpaceMemories(_activeSpaceId!);
        if (mounted) {
          setState(() => _spaceMemories = freshMemories);
        }
      }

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
            'raw_answer': agentRes.answer,
            'reasoning': agentRes.reasoning,
            'cited_chunks': agentRes.citedChunks,
          });
          widget.onCompanionMessagesChanged?.call(
            List<Map<String, dynamic>>.from(_chatHistory),
          );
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
        await _refreshSessionsListOnly(); // Refresh sidebar titles without wiping _chatHistory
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
    // Find the last @ in text
    final lastAtIndex = text.lastIndexOf('@');
    if (lastAtIndex == -1) {
      if (_showMentionSuggestions) {
        _hideMentionOverlay();
      }
      return;
    }

    // Check if @ is followed by search query (allow spaces for multi-word Vietnamese titles!)
    final afterAt = text.substring(lastAtIndex + 1);

    // Hide if user moved to a new line, already closed a quoted mention, or typed too long past @
    if (afterAt.contains('\n') || afterAt.startsWith('"') || afterAt.length > 40) {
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
          _mentionSuggestions = notes.take(8).toList(); // Scrollable inside maxHeight: 220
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
    if (!mounted) return;
    setState(() {
      _showMentionSuggestions = _mentionSuggestions.isNotEmpty;
    });
  }

  void _hideMentionOverlay() {
    _mentionOverlay?.remove();
    _mentionOverlay = null;
    if (!mounted) {
      _showMentionSuggestions = false;
      _mentionSuggestions = [];
      _currentMentionQuery = '';
      return;
    }
    setState(() {
      _showMentionSuggestions = false;
      _mentionSuggestions = [];
      _currentMentionQuery = '';
    });
  }

  Widget _buildInlineMentionSuggestions(ThemeData theme) {
    final cs = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Container(
        constraints: const BoxConstraints(maxHeight: 220),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.28),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.2),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 6),
            itemCount: _mentionSuggestions.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              indent: 14,
              endIndent: 14,
              color: cs.outlineVariant.withValues(alpha: 0.2),
            ),
            itemBuilder: (context, index) {
              final note = _mentionSuggestions[index];
              final title = (note['title'] ?? '').toString().trim().isEmpty
                  ? 'Không có tiêu đề'
                  : (note['title'] ?? '').toString();
              final rawContent = (note['content'] ?? '')
                  .toString()
                  .replaceAll(RegExp(r'\s+'), ' ')
                  .trim();
              final preview = rawContent.length > 60
                  ? '${rawContent.substring(0, 60)}…'
                  : rawContent;

              return InkWell(
                onTap: () => _onNoteMentionSelected(note),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                      if (preview.isNotEmpty)
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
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

  Future<void> _refreshSessionsListOnly() async {
    final sessions = await _aiService.getSessions(
      spaceId: _activeSpaceId,
      filterBySpace: true,
    );
    if (!mounted) return;
    setState(() {
      _sessions = sessions;
    });
  }

  Future<void> _refreshImportedDocs() async {
    final docs = await _docImportService.getAllDocuments();
    final chunks = await LocalDatabaseService().getAllDocumentChunks();
    if (!mounted) return;
    setState(() {
      _importedDocs = docs;
      _allDocChunks = chunks;
      _selectedDocIds = _selectedDocIds
          .where((id) => docs.any((d) => d.id == id))
          .toSet();
    });
  }

  Future<void> _openSourcesSheet() async {
    await _refreshImportedDocs();
    if (!mounted) return;
    await ResearchSourcesSheet.show(
      context,
      selectedDocIds: _selectedDocIds,
      onSelectionChanged: (next) {
        if (mounted) setState(() => _selectedDocIds = next);
      },
      onDocumentsUpdated: _refreshImportedDocs,
    );
  }

  void _showAttachmentOptions() {
    final cs = Theme.of(context).colorScheme;
    final inSpace = _activeSpaceId != null;

    Widget buildTile({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool accent = false,
    }) {
      return Expanded(
        child: Material(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              Navigator.pop(context);
              onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: accent
                          ? cs.primaryContainer
                          : cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      icon,
                      size: 22,
                      color: accent
                          ? cs.onPrimaryContainer
                          : cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: cs.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 18),
                  decoration: BoxDecoration(
                    color: cs.outlineVariant.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Row(
                  children: [
                    buildTile(
                      icon: Icons.photo_camera_rounded,
                      label: 'Camera',
                      onTap: () => _pickImage(ImageSource.camera),
                    ),
                    const SizedBox(width: 10),
                    buildTile(
                      icon: Icons.photo_library_rounded,
                      label: 'Thư viện',
                      onTap: () => _pickImage(ImageSource.gallery),
                    ),
                    if (inSpace) ...[
                      const SizedBox(width: 10),
                      buildTile(
                        icon: Icons.upload_file_rounded,
                        label: 'Tài liệu',
                        accent: true,
                        onTap: _openSourcesSheet,
                      ),
                    ],
                  ],
                ),
              ],
            ),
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
  Widget _buildMessageContent(
    String message,
    bool isUser,
    ThemeData theme, {
    List<CitedDocumentChunk> citedChunks = const [],
  }) {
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

    // Process inline [FileName · Page/Sheet] citations for AI messages so hovering
    // directly on the citation in the sentence previews the exact verbatim source excerpt.
    final inlineCiteRegex = RegExp(r'\[([^\[\]\n]+?\s*[·\-]\s*[^\[\]\n]+?)\]');
    if (!isUser && matches.isEmpty && inlineCiteRegex.hasMatch(message)) {
      return _buildRichTextWithInlineCitations(
        message,
        theme,
        citedChunks,
        inlineCiteRegex,
      );
    }

    if (matches.isEmpty) {
      // No highlights, use regular MarkdownBody inside parent SelectionArea
      return MarkdownBody(
        data: message,
        selectable: false,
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
    final isCompanion = widget.initialNote != null;
    
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: isCompanion ? Colors.transparent : null,
      drawer: isCompanion ? null : Drawer(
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

              // Standalone primary mode: Chat
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                child: _buildSpaceRow(
                  cs: theme.colorScheme,
                  icon: Icons.chat_bubble_outline_rounded,
                  selectedIcon: Icons.chat_bubble_rounded,
                  label: 'Chat',
                  selected: _activeSpaceId == null,
                  onTap: () {
                    Navigator.pop(context);
                    _selectSpace(null);
                  },
                ),
              ),

              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Divider(
                  height: 1,
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
                ),
              ),

              // Không gian nghiên cứu section (100% parity with desktop)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 10, 6),
                child: Row(
                  children: [
                    Text(
                      'Không gian nghiên cứu',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () {
                        Navigator.pop(context);
                        _showCreateSpaceDialog();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.add_rounded, size: 15, color: theme.colorScheme.primary),
                            const SizedBox(width: 2),
                            Text(
                              'Tạo',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              if (_spaces.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                  child: Text(
                    'Chưa có không gian nào',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 168),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    children: [
                      ..._spaces.take(5).map(
                        (sp) => _buildSpaceRow(
                          cs: theme.colorScheme,
                          icon: Icons.folder_outlined,
                          selectedIcon: Icons.folder_rounded,
                          label: sp.title,
                          selected: _activeSpaceId == sp.id,
                          onTap: () {
                            Navigator.pop(context);
                            _selectSpace(sp.id);
                          },
                          onDelete: sp.id == null
                              ? null
                              : () async {
                                  await LocalDatabaseService().deleteResearchSpace(sp.id!);
                                  if (_activeSpaceId == sp.id) {
                                    _activeSpaceId = null;
                                  }
                                  await _loadSpaces();
                                  await _loadSessions();
                                },
                        ),
                      ),
                      if (_spaces.length > 5)
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            Navigator.pop(context);
                            _showAllSpacesDialog();
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            child: Row(
                              children: [
                                Icon(Icons.search_rounded, size: 15, color: theme.colorScheme.primary),
                                const SizedBox(width: 8),
                                Text(
                                  'Xem tất cả (${_spaces.length})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Divider(
                  height: 1,
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
                ),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 12, 8),
                child: Row(
                  children: [
                    Text(
                      'Đoạn chat',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.pop(context);
                        _createNewSession();
                      },
                      icon: const Icon(Icons.add_rounded, size: 15),
                      label: const Text(
                        'Mới',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minimumSize: const Size(0, 30),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ],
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
              if (_activeSpaceId != null) ...[
                Divider(
                  height: 1,
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
                ),
                InkWell(
                  onTap: () {
                    Navigator.pop(context);
                    _openSpaceMemorySheet();
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 16, 12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.psychology_outlined,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Trí nhớ AI (${_spaceMemories.length})',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      appBar: isCompanion ? null : AppBar(
        automaticallyImplyLeading: false,
        title: Builder(
          builder: (context) {
            ResearchSpace? activeSpace;
            if (_activeSpaceId != null) {
              for (final sp in _spaces) {
                if (sp.id == _activeSpaceId) {
                  activeSpace = sp;
                  break;
                }
              }
            }
            final modelButton = Material(
              key: _modelButtonKey,
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _showModelPickerMenu,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Inkveil $_modelButtonLabel',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(width: 2),
                      AnimatedRotation(
                        turns: _isModelMenuOpen ? 0.5 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
            if (activeSpace == null) {
              return modelButton;
            }
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    activeSpace.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 10),
                modelButton,
              ],
            );
          },
        ),
        centerTitle: true,
        leading: (widget.initialNote == null && MediaQuery.sizeOf(context).width >= 980)
            ? IconButton(
                tooltip: _showSessionsPanel
                    ? 'Ẩn danh sách đoạn chat'
                    : 'Hiện danh sách đoạn chat',
                icon: Icon(
                  _showSessionsPanel
                      ? Icons.menu_open_rounded
                      : Icons.menu_rounded,
                  color: _showSessionsPanel
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: () {
                  setState(() => _showSessionsPanel = !_showSessionsPanel);
                },
              )
            : Padding(
                padding: const EdgeInsets.all(8.0),
                child: Container(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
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
          if (_activeSpaceId != null)
            if (widget.initialNote == null && MediaQuery.sizeOf(context).width >= 1100)
              IconButton(
                tooltip: _showSourcesPanel
                    ? 'Ẩn tài liệu Không gian'
                    : 'Hiện tài liệu Không gian',
                icon: Badge(
                  isLabelVisible: _selectedDocIds.isNotEmpty,
                  label: Text('${_selectedDocIds.length}'),
                  child: Icon(
                    _showSourcesPanel
                        ? Icons.folder_copy_rounded
                        : Icons.folder_copy_outlined,
                    color: _showSourcesPanel
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                onPressed: () {
                  setState(() => _showSourcesPanel = !_showSourcesPanel);
                },
              )
            else
              IconButton(
                tooltip: 'Tài liệu Không gian (PDF / Word / Excel)',
                icon: Badge(
                  isLabelVisible: _selectedDocIds.isNotEmpty,
                  label: Text('${_selectedDocIds.length}'),
                  child: const Icon(Icons.folder_copy_outlined),
                ),
                onPressed: _openSourcesSheet,
              ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: IconButton(
                tooltip: 'Đoạn chat mới',
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.add_rounded, size: 22),
                onPressed: _createNewSession,
              ),
            ),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final canShowSessions =
              widget.initialNote == null && constraints.maxWidth >= 980;
          final canShowSources = widget.initialNote == null &&
              _activeSpaceId != null &&
              constraints.maxWidth >= 1100;
          final showSessionsColumn = canShowSessions && _showSessionsPanel;
          final showSourcesColumn = canShowSources && _showSourcesPanel;
          final chatStack = Stack(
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
                                  SelectionArea(
                                    child: _buildMessageContent(
                                      chat['message'] ?? '',
                                      isUser,
                                      theme,
                                      citedChunks: (chat['cited_chunks'] is List<CitedDocumentChunk>)
                                          ? chat['cited_chunks'] as List<CitedDocumentChunk>
                                          : const [],
                                    ),
                                  ),
                                  if (!isUser)
                                    _buildMessageFooterBar(chat, theme),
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

              // Inline @mention suggestions docked cleanly right above the input pill
              if (_showMentionSuggestions && _mentionSuggestions.isNotEmpty)
                _buildInlineMentionSuggestions(theme),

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
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 40),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextField(
                                    controller: _textController,
                                    focusNode: _textFocusNode,
                                    onChanged: _onTextChanged,
                                    onSubmitted: (_) => _sendMessage(),
                                    maxLines: 5,
                                    minLines: 1,
                                    style: const TextStyle(fontSize: 14, height: 1.3),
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
                                        height: 1.3,
                                        color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: const EdgeInsets.fromLTRB(6, 9, 6, 11),
                                    ),
                                  ),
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
          );

          if (!canShowSessions && !canShowSources) return chatStack;

          return Row(
            children: [
              if (canShowSessions) ...[
                AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  width: showSessionsColumn ? 248 : 0,
                  child: ClipRect(
                    child: OverflowBox(
                      minWidth: 248,
                      maxWidth: 248,
                      alignment: Alignment.topRight,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: showSessionsColumn ? 1.0 : 0.0,
                        child: _buildDesktopSessionsColumn(theme),
                      ),
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  width: showSessionsColumn ? 1 : 0,
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
                ),
              ],
              Expanded(child: chatStack),
              if (canShowSources) ...[
                AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  width: showSourcesColumn ? 1 : 0,
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
                ),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  width: showSourcesColumn ? 276 : 0,
                  child: ClipRect(
                    child: OverflowBox(
                      minWidth: 276,
                      maxWidth: 276,
                      alignment: Alignment.topLeft,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: showSourcesColumn ? 1.0 : 0.0,
                        child: _buildDesktopSourcesColumn(theme),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  CitedDocumentChunk? _resolveCitedChunkFromLabel(
    String rawLabel,
    List<CitedDocumentChunk> messageChunks,
  ) {
    final normLabel = rawLabel.trim().toLowerCase();
    // 1. Exact/fuzzy match inside this message's retrieved chunks first
    for (final c in messageChunks) {
      final t = c.title.trim().toLowerCase();
      final p = c.pageOrSheet.trim().toLowerCase();
      if (normLabel.contains(t) && (normLabel.contains(p) || p.contains(normLabel.split('·').last.trim()))) {
        return c;
      }
    }
    for (final c in messageChunks) {
      if (normLabel.contains(c.title.trim().toLowerCase())) {
        return c;
      }
    }

    // 2. Fallback to all loaded local documents + SQLite chunks (works across restarts/old sessions!)
    final parts = rawLabel.split(RegExp(r'\s*[·\-]\s*'));
    final docPart = parts.first.trim().toLowerCase();
    final pagePart = parts.length > 1 ? parts.sublist(1).join(' ').trim().toLowerCase() : '';

    ImportedDocument? matchedDoc;
    for (final d in _importedDocs) {
      final dt = d.title.trim().toLowerCase();
      if (dt == docPart || dt.contains(docPart) || docPart.contains(dt)) {
        matchedDoc = d;
        break;
      }
    }
    if (matchedDoc == null || matchedDoc.id == null) return null;

    final docChunks = _allDocChunks.where((c) => c.docId == matchedDoc!.id).toList();
    if (docChunks.isEmpty) return null;

    DocumentChunk best = docChunks.first;
    if (pagePart.isNotEmpty) {
      for (final c in docChunks) {
        final cp = c.pageOrSheet.toLowerCase();
        if (cp.contains(pagePart) || pagePart.contains(cp)) {
          best = c;
          break;
        }
      }
    }

    return CitedDocumentChunk(
      docId: matchedDoc.id!,
      title: matchedDoc.title,
      filePath: matchedDoc.filePath,
      fileType: matchedDoc.fileType,
      pageOrSheet: best.pageOrSheet,
      chunkIndex: best.chunkIndex,
      exactExcerpt: best.content,
    );
  }

  List<InlineSpan> _parseBoldSpans(String segment, TextStyle baseStyle) {
    final boldRegex = RegExp(r'\*\*([^\*]+)\*\*');
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final m in boldRegex.allMatches(segment)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: segment.substring(cursor, m.start), style: baseStyle));
      }
      spans.add(
        TextSpan(
          text: m.group(1),
          style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
      cursor = m.end;
    }
    if (cursor < segment.length) {
      spans.add(TextSpan(text: segment.substring(cursor), style: baseStyle));
    }
    return spans;
  }

  Widget _buildInlineCitationPill(
    String rawLabel,
    CitedDocumentChunk? resolved,
    ThemeData theme,
  ) {
    final cs = theme.colorScheme;
    final excerpt = resolved?.exactExcerpt.trim() ?? '';
    final preview = excerpt.length > 420 ? '${excerpt.substring(0, 420)}…' : excerpt;

    final pill = Material(
      color: cs.primaryContainer.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: resolved != null ? () => _openCitedChunk(resolved) : null,
        onLongPress: (resolved != null && preview.isNotEmpty)
            ? () {
                showModalBottomSheet<void>(
                  context: context,
                  useSafeArea: true,
                  showDragHandle: true,
                  builder: (ctx) {
                    final mcs = Theme.of(ctx).colorScheme;
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 22),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${resolved.title} · ${resolved.pageOrSheet}',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: mcs.primary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 280),
                            child: SingleChildScrollView(
                              child: SelectableText(
                                resolved.exactExcerpt.trim(),
                                style: const TextStyle(fontSize: 14, height: 1.55),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                _openCitedChunk(resolved);
                              },
                              icon: const Icon(Icons.open_in_new_rounded, size: 16),
                              label: const Text('Mở tài liệu tại đúng vị trí này'),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                resolved != null
                    ? _docIconForType(resolved.fileType)
                    : Icons.link_rounded,
                size: 12,
                color: cs.onPrimaryContainer,
              ),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Text(
                  rawLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onPrimaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (resolved == null || preview.isEmpty) return pill;

    return Tooltip(
      waitDuration: const Duration(milliseconds: 120),
      preferBelow: false,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.5),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      richMessage: TextSpan(
        children: [
          TextSpan(
            text: '${resolved.title} · ${resolved.pageOrSheet}\n',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: cs.primary,
            ),
          ),
          TextSpan(
            text: '$preview\n',
            style: TextStyle(
              fontSize: 12,
              height: 1.48,
              color: cs.onSurface,
            ),
          ),
          TextSpan(
            text: 'Bấm để mở tài liệu tại đúng vị trí này',
            style: TextStyle(
              fontSize: 11,
              fontStyle: FontStyle.italic,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
      child: pill,
    );
  }

  Widget _buildRichTextWithInlineCitations(
    String message,
    ThemeData theme,
    List<CitedDocumentChunk> messageChunks,
    RegExp inlineCiteRegex,
  ) {
    final baseStyle = TextStyle(
      fontSize: 14,
      height: 1.55,
      color: theme.colorScheme.onSurfaceVariant,
    );

    // Format leading markdown bullets cleanly (`- ` or `* ` -> `• `)
    final formatted = message.replaceAllMapped(
      RegExp(r'^(\s*)[-\*]\s+', multiLine: true),
      (m) => '${m.group(1)}• ',
    );

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final m in inlineCiteRegex.allMatches(formatted)) {
      if (m.start > cursor) {
        spans.addAll(
          _parseBoldSpans(formatted.substring(cursor, m.start), baseStyle),
        );
      }
      final rawLabel = (m.group(1) ?? '').trim();
      final resolved = _resolveCitedChunkFromLabel(rawLabel, messageChunks);
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: _buildInlineCitationPill(rawLabel, resolved, theme),
          ),
        ),
      );
      cursor = m.end;
    }
    if (cursor < formatted.length) {
      spans.addAll(_parseBoldSpans(formatted.substring(cursor), baseStyle));
    }

    return Text.rich(TextSpan(children: spans));
  }

  void _openCitedChunk(CitedDocumentChunk cited) {
    ImportedDocument? doc;
    for (final d in _importedDocs) {
      if (d.id == cited.docId) {
        doc = d;
        break;
      }
    }
    doc ??= ImportedDocument(
      id: cited.docId,
      title: cited.title,
      filePath: cited.filePath,
      fileType: cited.fileType,
      fileSize: 0,
      sha256: '',
      createdAt: DateTime.now(),
    );

    int? pageNum;
    String? sheetName;
    final pageMatch = RegExp(r'Trang\s+(\d+)').firstMatch(cited.pageOrSheet);
    if (pageMatch != null) pageNum = int.tryParse(pageMatch.group(1)!);
    final sheetMatch = RegExp(r'Sheet:\s*([^\(]+)').firstMatch(cited.pageOrSheet);
    if (sheetMatch != null) sheetName = sheetMatch.group(1)?.trim();

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentViewerScreen(
          document: doc!,
          initialPage: pageNum,
          initialSheetName: sheetName,
        ),
      ),
    );
  }

  Widget _buildMessageFooterBar(Map<String, dynamic> chat, ThemeData theme) {
    final cs = theme.colorScheme;
    final rawCopyText =
        (chat['raw_answer'] ?? chat['message'] ?? '').toString().trim();
    final citedList = (chat['cited_chunks'] is List<CitedDocumentChunk>)
        ? chat['cited_chunks'] as List<CitedDocumentChunk>
        : const <CitedDocumentChunk>[];
    final reasoningText = (chat['reasoning'] ?? '').toString().trim();

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (reasoningText.isNotEmpty) ...[
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  visualDensity: VisualDensity.compact,
                  leading: Icon(
                    Icons.psychology_outlined,
                    size: 18,
                    color: cs.primary,
                  ),
                  title: Text(
                    'Quá trình suy nghĩ',
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SelectableText(
                        reasoningText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (citedList.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: List<Widget>.generate(citedList.length, (i) {
                final c = citedList[i];
                final preview = c.exactExcerpt.trim().length > 420
                    ? '${c.exactExcerpt.trim().substring(0, 420)}…'
                    : c.exactExcerpt.trim();
                return Tooltip(
                  waitDuration: const Duration(milliseconds: 180),
                  preferBelow: false,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 14,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  richMessage: TextSpan(
                    children: [
                      TextSpan(
                        text: '${c.title} · ${c.pageOrSheet}\n',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                      TextSpan(
                        text: '$preview\n',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.45,
                          color: cs.onSurface,
                        ),
                      ),
                      TextSpan(
                        text: 'Bấm để mở tài liệu',
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  child: Material(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => _openCitedChunk(c),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _docIconForType(c.fileType),
                              size: 13,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 5),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Text(
                                '[${i + 1}] ${c.label}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.onInsertToNote != null && rawCopyText.isNotEmpty)
                Tooltip(
                  message: 'Chèn vào ghi chú',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      widget.onInsertToNote!(rawCopyText);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Đã chèn nội dung vào ghi chú'),
                          duration: Duration(seconds: 2),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_circle_outline_rounded,
                            size: 14,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Chèn',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (widget.onReplaceNote != null && rawCopyText.isNotEmpty)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Thay thế nội dung ghi chú?'),
                        content: const Text(
                          'Nội dung hiện tại trong ghi chú sẽ được thay bằng bản AI viết lại (bạn vẫn có thể Hoàn tác trong trình soạn thảo).',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Hủy'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Thay thế'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      widget.onReplaceNote!(rawCopyText);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.published_with_changes_rounded,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Thay thế',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: rawCopyText));
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Đã sao chép nội dung AI'),
                      duration: Duration(seconds: 2),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.copy_rounded,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Sao chép',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSpaceRow({
    required ColorScheme cs,
    required IconData icon,
    required IconData selectedIcon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    VoidCallback? onDelete,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 3),
      decoration: BoxDecoration(
        color: selected
            ? cs.surfaceContainerHighest.withValues(alpha: 0.85)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
          child: Row(
            children: [
              Icon(
                selected ? selectedIcon : icon,
                size: 16,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? cs.onSurface : cs.onSurfaceVariant,
                  ),
                ),
              ),
              if (onDelete != null)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: onDelete,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopSessionsColumn(ThemeData theme) {
    final cs = theme.colorScheme;
    return Container(
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // === Standalone Primary Mode: Chat (pure AI chat, no documents) ===
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 4),
            child: _buildSpaceRow(
              cs: cs,
              icon: Icons.chat_bubble_outline_rounded,
              selectedIcon: Icons.chat_bubble_rounded,
              label: 'Chat',
              selected: _activeSpaceId == null,
              onTap: () => _selectSpace(null),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Divider(
              height: 1,
              color: cs.outlineVariant.withValues(alpha: 0.25),
            ),
          ),
          // === Section 1: Không gian nghiên cứu (folders only, separate from Chat) ===
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 8, 6),
            child: Row(
              children: [
                Text(
                  'Không gian nghiên cứu',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                Tooltip(
                  message: 'Tạo Không gian nghiên cứu mới',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: _showCreateSpaceDialog,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.add_rounded, size: 15, color: cs.primary),
                          const SizedBox(width: 2),
                          Text(
                            'Tạo',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_spaces.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
              child: Text(
                'Chưa có không gian nào',
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 168),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  ..._spaces.take(5).map(
                    (sp) => _buildSpaceRow(
                      cs: cs,
                      icon: Icons.folder_outlined,
                      selectedIcon: Icons.folder_rounded,
                      label: sp.title,
                      selected: _activeSpaceId == sp.id,
                      onTap: () => _selectSpace(sp.id),
                      onDelete: sp.id == null
                          ? null
                          : () async {
                              await LocalDatabaseService().deleteResearchSpace(sp.id!);
                              if (_activeSpaceId == sp.id) {
                                _activeSpaceId = null;
                              }
                              await _loadSpaces();
                              await _loadSessions();
                            },
                    ),
                  ),
                  if (_spaces.length > 5)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: _showAllSpacesDialog,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Row(
                          children: [
                            Icon(Icons.search_rounded, size: 15, color: cs.primary),
                            const SizedBox(width: 8),
                            Text(
                              'Xem tất cả (${_spaces.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: cs.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Divider(
              height: 1,
              color: cs.outlineVariant.withValues(alpha: 0.25),
            ),
          ),
          // === Section 2: Đoạn chat thuộc Không gian đang chọn ===
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 12, 8),
            child: Row(
              children: [
                Text(
                  'Đoạn chat',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 32),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  onPressed: _createNewSession,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Mới', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          Expanded(
            child: _sessions.isEmpty
                ? Center(
                    child: Text(
                      'Chưa có đoạn chat',
                      style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    itemCount: _sessions.length,
                    itemBuilder: (context, idx) {
                      final session = _sessions[idx];
                      final id = session['id'] as int;
                      final title = (session['title'] ?? 'Đoạn chat mới').toString();
                      final isSelected = id == _currentSessionId;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? cs.primaryContainer.withValues(alpha: 0.72)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => _switchSession(id),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: isSelected
                                          ? cs.onPrimaryContainer
                                          : cs.onSurface,
                                    ),
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  padding: EdgeInsets.zero,
                                  iconSize: 16,
                                  icon: Icon(
                                    Icons.more_horiz_rounded,
                                    size: 16,
                                    color: isSelected
                                        ? cs.onPrimaryContainer
                                        : cs.onSurfaceVariant,
                                  ),
                                  onSelected: (value) {
                                    if (value == 'rename') {
                                      _renameSession(id, title);
                                    } else if (value == 'delete') {
                                      _deleteSession(id);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: 'rename',
                                      child: Text('Đổi tên'),
                                    ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: Text('Xóa'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _importDocsInline() async {
    if (_isImportingDocs) return;
    final paths = await _docImportService.pickDocumentPaths();
    if (paths.isEmpty || !mounted) return;

    final token = ImportCancellationToken();
    setState(() {
      _isImportingDocs = true;
      _docCancelToken = token;
      _docImportProgress = const ImportProgress(0.05, 'Đang chuẩn bị...');
    });

    for (var i = 0; i < paths.length; i++) {
      if (token.isCancelled) break;
      try {
        final res = await _docImportService.importFile(
          sourcePath: paths[i],
          cancelToken: token,
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _docImportProgress = ImportProgress(
                p.progress,
                paths.length > 1
                    ? '[${i + 1}/${paths.length}] ${p.label}'
                    : p.label,
              );
            });
          },
        );
        if (res.document.id != null) {
          _selectedDocIds.add(res.document.id!);
          if (_activeSpaceId != null) {
            await LocalDatabaseService().attachDocumentToSpace(
              _activeSpaceId!,
              res.document.id!,
            );
          }
        }
      } on CancelledImportException {
        break;
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Lỗi nhập tài liệu: $e')),
          );
        }
      }
    }

    await _refreshImportedDocs();
    if (!mounted) return;
    setState(() {
      _isImportingDocs = false;
      _docCancelToken = null;
    });
  }

  IconData _docIconForType(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf':
        return Icons.picture_as_pdf_rounded;
      case 'docx':
        return Icons.description_rounded;
      case 'xlsx':
        return Icons.table_chart_rounded;
      default:
        return Icons.article_outlined;
    }
  }

  String _formatDocSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _openSpaceMemorySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.65,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Theme.of(ctx).colorScheme.outlineVariant.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Icon(
                    Icons.psychology_rounded,
                    size: 20,
                    color: Theme.of(ctx).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Trí nhớ AI (tự động ghi)',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _buildSpaceMemoryPanel(Theme.of(ctx).colorScheme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopSourcesColumn(ThemeData theme) {
    final cs = theme.colorScheme;
    final allSelected = _importedDocs.isNotEmpty &&
        _selectedDocIds.length == _importedDocs.length;

    return Container(
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 8, 8),
            child: Row(
              children: [
                Text(
                  'Tài liệu',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '${_selectedDocIds.length}/${_importedDocs.length}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const Spacer(),
                if (_importedDocs.isNotEmpty)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () async {
                      final db = LocalDatabaseService();
                      if (allSelected) {
                        if (_activeSpaceId != null) {
                          for (final id in _selectedDocIds.toList()) {
                            await db.detachDocumentFromSpace(_activeSpaceId!, id);
                          }
                        }
                        setState(() => _selectedDocIds.clear());
                      } else {
                        final allIds = _importedDocs
                            .map((d) => d.id)
                            .whereType<int>()
                            .toSet();
                        if (_activeSpaceId != null) {
                          for (final id in allIds) {
                            await db.attachDocumentToSpace(_activeSpaceId!, id);
                          }
                        }
                        setState(() => _selectedDocIds = allIds);
                      }
                    },
                    child: Text(
                      allSelected ? 'Bỏ chọn' : 'Chọn hết',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                onPressed: _isImportingDocs ? null : _importDocsInline,
                icon: const Icon(Icons.upload_file_rounded, size: 17),
                label: const Text('Thêm file', style: TextStyle(fontSize: 13)),
              ),
            ),
          ),
          if (_isImportingDocs)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _docImportProgress.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: () => _docCancelToken?.cancel(),
                          child: Icon(Icons.close, size: 15, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: _docImportProgress.progress.clamp(0.0, 1.0),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 10),
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.25)),
          Expanded(
            child: _importedDocs.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.folder_open_rounded,
                          size: 38,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Chưa có tài liệu',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'PDF · DOCX · XLSX · TXT · MD',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 14),
                    itemCount: _importedDocs.length,
                    itemBuilder: (context, idx) {
                      final doc = _importedDocs[idx];
                      final id = doc.id ?? -1;
                      final selected = _selectedDocIds.contains(id);
                      final unit = doc.fileType == 'xlsx'
                          ? '${doc.pageCount} sheet'
                          : '${doc.pageCount} trang';
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(
                          color: selected
                              ? cs.surfaceContainerHigh
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => DocumentViewerScreen(document: doc),
                              ),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: selected,
                                  visualDensity: VisualDensity.compact,
                                  onChanged: (v) async {
                                    setState(() {
                                      if (v == true) {
                                        _selectedDocIds.add(id);
                                      } else {
                                        _selectedDocIds.remove(id);
                                      }
                                    });
                                    if (_activeSpaceId != null && id > 0) {
                                      if (v == true) {
                                        await LocalDatabaseService().attachDocumentToSpace(
                                          _activeSpaceId!,
                                          id,
                                        );
                                      } else {
                                        await LocalDatabaseService().detachDocumentFromSpace(
                                          _activeSpaceId!,
                                          id,
                                        );
                                      }
                                    }
                                  },
                                ),
                                Icon(
                                  _docIconForType(doc.fileType),
                                  size: 17,
                                  color: cs.primary,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        doc.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        '${doc.fileType.toUpperCase()} · ${_formatDocSize(doc.fileSize)} · $unit',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: 'Xóa',
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 16,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  onPressed: () async {
                                    _selectedDocIds.remove(id);
                                    await _docImportService.deleteDocument(doc);
                                    await _refreshImportedDocs();
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_activeSpaceId != null) ...[
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.25)),
            InkWell(
              onTap: _openSpaceMemorySheet,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.psychology_outlined,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Trí nhớ AI (${_spaceMemories.length})',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSpaceMemoryPanel(ColorScheme cs) {
    if (_activeSpaceId == null) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.menu_book_rounded,
              size: 38,
              color: cs.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 10),
            Text(
              'Sổ tay Không gian',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Tạo hoặc chọn một Không gian nghiên cứu bên cột trái để AI tự ghi nhớ sự thật, bài học và liên thông giữa các đoạn chat con.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                height: 1.45,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              onPressed: _showCreateSpaceDialog,
              icon: const Icon(Icons.create_new_folder_outlined, size: 16),
              label: const Text('Tạo Không gian'),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 9),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: _showAddMemoryDialog,
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text('Ghi sự thật / Kinh nghiệm', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.25)),
        Expanded(
          child: _spaceMemories.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.auto_stories_outlined,
                        size: 36,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Sổ tay còn trống',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'AI sẽ tự ghi các sự thật bạn cung cấp (VD: ai làm dự án nào) và kinh nghiệm/lỗi cần tránh để các đoạn chat con dùng chung.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.45,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 14),
                  itemCount: _spaceMemories.length,
                  itemBuilder: (context, idx) {
                    final m = _spaceMemories[idx];
                    final badgeColor = switch (m.category) {
                      'lesson' => Colors.amber,
                      'decision' => Colors.teal,
                      'open_question' => Colors.purpleAccent,
                      _ => cs.primary,
                    };
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: badgeColor.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  m.categoryLabel,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: badgeColor,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              InkWell(
                                onTap: () async {
                                  if (m.id != null) {
                                    await LocalDatabaseService().deleteSpaceMemory(m.id!);
                                    if (_activeSpaceId != null) {
                                      await _loadActiveSpaceState(_activeSpaceId!);
                                    }
                                  }
                                },
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 15,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            m.topic,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            m.content,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.42,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildEmptyAiWorkspace(ThemeData theme) {
    final cs = theme.colorScheme;
    final inSpace = _activeSpaceId != null;

    if (widget.initialNote != null) {
      final quickActions = <({IconData icon, String label, String prompt})>[
        (
          icon: Icons.spellcheck_rounded,
          label: 'Sửa chính tả & văn phong',
          prompt:
              'Hãy sửa lỗi chính tả, ngữ pháp và làm câu chữ mạch lạc hơn cho ghi chú này. '
              'Bắt buộc giữ nguyên xuống dòng, chia tách từng ý rõ ràng (gạch đầu dòng nếu là danh sách), '
              'không gộp thành một đoạn văn dài liền nhau. Chỉ trả về phần nội dung đã chỉnh sửa.',
        ),
        (
          icon: Icons.summarize_outlined,
          label: 'Tóm tắt ý chính',
          prompt:
              'Hãy tóm tắt ngắn gọn các ý chính quan trọng nhất của ghi chú này bằng gạch đầu dòng.',
        ),
        (
          icon: Icons.checklist_rounded,
          label: 'Tách việc cần làm',
          prompt:
              'Từ nội dung ghi chú này, hãy trích xuất danh sách các việc cần làm cụ thể (checklist).',
        ),
        (
          icon: Icons.auto_fix_high_rounded,
          label: 'Viết tiếp / Mở rộng',
          prompt:
              'Dựa trên nội dung ghi chú hiện tại, hãy viết tiếp hoặc mở rộng ý tưởng sao cho tự nhiên và rõ ràng hơn.',
        ),
      ];

      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkveilAiMark(
                size: 72,
                color: cs.primary.withValues(alpha: 0.88),
              ),
              const SizedBox(height: 12),
              Text(
                'Trợ lý cho ghi chú này',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: quickActions
                    .map(
                      (item) => ActionChip(
                        avatar: Icon(item.icon, size: 16, color: cs.primary),
                        label: Text(
                          item.label,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                        onPressed: () {
                          _textController.text = item.prompt;
                          _textController.selection = TextSelection.fromPosition(
                            TextPosition(offset: item.prompt.length),
                          );
                          _textFocusNode.requestFocus();
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkveilAiMark(
              size: 124,
              color: cs.primary.withValues(alpha: 0.88),
            ),
            const SizedBox(height: 18),
            Text(
              inSpace
                  ? 'Bắt đầu nghiên cứu trong Không gian này'
                  : 'Bắt đầu trò chuyện với Inkveil AI',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              inSpace
                  ? 'Hỏi đáp trên tài liệu đã thêm hoặc liên thông với các đoạn chat con'
                  : 'Gõ @ để gắn ghi chú cụ thể vào câu hỏi',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
