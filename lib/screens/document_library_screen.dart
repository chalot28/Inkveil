import 'package:flutter/material.dart';
import '../models/imported_document.dart';
import '../models/note.dart';
import '../services/ai_service.dart';
import '../services/document_import_service.dart';
import '../services/document_parser_service.dart';
import '../services/local_database_service.dart';
import '../services/rag_index_service.dart';
import '../theme/m3e_tokens.dart';
import 'document_viewer_screen.dart';
import 'quill_editor_screen.dart';

class _ResearchMessage {
  final String role; // 'user' or 'assistant'
  final String text;
  final List<UnifiedRagHit> hits;
  final String mode; // 'bm25' or 'hybrid'
  final bool isDeepResearch;
  final Note? savedNote;

  const _ResearchMessage({
    required this.role,
    required this.text,
    this.hits = const [],
    this.mode = 'bm25',
    this.isDeepResearch = false,
    this.savedNote,
  });

  _ResearchMessage copyWith({Note? savedNote}) => _ResearchMessage(
        role: role,
        text: text,
        hits: hits,
        mode: mode,
        isDeepResearch: isDeepResearch,
        savedNote: savedNote ?? this.savedNote,
      );
}

/// Material 3 Expressive (M3E) NotebookLM-style Research Studio:
/// - Left Pane: Local Sources (PDF / DOCX / XLSX / MD / TXT) with multi-select scoping
/// - Center Pane: Multi-thread Research Chat with Quick Q&A & Autonomous Deep Research
/// - Right Pane: Auto-Note Studio (notes saved from insights or distilled from full threads)
class DocumentLibraryScreen extends StatefulWidget {
  const DocumentLibraryScreen({super.key});

  @override
  State<DocumentLibraryScreen> createState() => _DocumentLibraryScreenState();
}

class _DocumentLibraryScreenState extends State<DocumentLibraryScreen> {
  static const String _sessionPrefix = '[NC] ';

  final DocumentImportService _importService = DocumentImportService();
  final LocalDatabaseService _db = LocalDatabaseService();
  final AiService _aiService = AiService();
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();

  // Sources
  List<ImportedDocument> _documents = const [];
  final Set<int> _selectedDocIds = {};
  bool _includePersonalNotes = true;
  bool _loadingDocs = true;

  // Import state
  bool _isImporting = false;
  ImportProgress _importProgress = const ImportProgress(0, '');
  ImportCancellationToken? _cancelToken;

  // Multi-thread research sessions
  List<Map<String, dynamic>> _sessions = const [];
  int? _activeSessionId;
  List<_ResearchMessage> _messages = const [];
  bool _isAsking = false;
  bool _deepResearchMode = false;
  bool _autoSaveResearchNote = true;

  // Saved research notes (Studio panel)
  List<Note> _researchNotes = const [];

  // Mobile tab (0 = Nguồn, 1 = Nghiên cứu, 2 = Ghi chú)
  int _mobileTab = 1;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _queryController.dispose();
    _chatScrollController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _loadDocuments(),
      _loadResearchSessions(),
      _loadResearchNotes(),
    ]);
  }

  Future<void> _loadDocuments() async {
    final docs = await _importService.getAllDocuments();
    if (!mounted) return;
    setState(() {
      _documents = docs;
      _loadingDocs = false;
      // Default select all ready docs if none selected yet
      if (_selectedDocIds.isEmpty) {
        for (final d in docs) {
          if (d.id != null) _selectedDocIds.add(d.id!);
        }
      }
    });
  }

  Future<void> _loadResearchNotes() async {
    final all = await _db.getAllNotes();
    final filtered = all
        .where((n) =>
            n.tags.any((t) => t.toLowerCase() == 'nghien-cuu') ||
            n.title.startsWith('[Nghiên cứu]'))
        .toList();
    if (!mounted) return;
    setState(() => _researchNotes = filtered);
  }

  Future<void> _loadResearchSessions() async {
    final allSessions = await _db.getChatSessions();
    final research = allSessions
        .where((s) => (s['title'] ?? '').toString().startsWith(_sessionPrefix))
        .toList();

    if (research.isEmpty) {
      final id = await _db.createChatSession('${_sessionPrefix}Chủ đề nghiên cứu 1');
      final fresh = await _db.getChatSessions();
      final list = fresh
          .where((s) => (s['title'] ?? '').toString().startsWith(_sessionPrefix))
          .toList();
      if (!mounted) return;
      setState(() {
        _sessions = list;
        _activeSessionId = id;
        _messages = const [];
      });
      return;
    }

    final activeId = _activeSessionId ?? (research.first['id'] as int);
    if (!mounted) return;
    setState(() {
      _sessions = research;
      _activeSessionId = activeId;
    });
    await _loadMessagesForSession(activeId);
  }

  Future<void> _loadMessagesForSession(int sessionId) async {
    final rows = await _db.getChatHistory(sessionId: sessionId);
    final loaded = rows.map((r) {
      final model = (r['model_used'] ?? '').toString();
      return _ResearchMessage(
        role: (r['role'] ?? 'assistant').toString(),
        text: (r['message'] ?? '').toString(),
        isDeepResearch: model.contains('deep'),
        mode: model.contains('hybrid') ? 'hybrid' : 'bm25',
      );
    }).toList();
    if (!mounted) return;
    setState(() => _messages = loaded);
    _scrollToBottom();
  }

  Future<void> _createNewThread() async {
    final nextNum = _sessions.length + 1;
    final id = await _db.createChatSession('${_sessionPrefix}Chủ đề $nextNum');
    await _loadResearchSessions();
    if (!mounted) return;
    setState(() {
      _activeSessionId = id;
      _messages = const [];
      _mobileTab = 1;
    });
  }

  Future<void> _selectThread(int sessionId) async {
    if (sessionId == _activeSessionId) return;
    setState(() {
      _activeSessionId = sessionId;
      _messages = const [];
    });
    await _loadMessagesForSession(sessionId);
  }

  Future<void> _deleteThread(int sessionId) async {
    await _db.deleteChatSession(sessionId);
    if (_activeSessionId == sessionId) {
      _activeSessionId = null;
    }
    await _loadResearchSessions();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScrollController.hasClients) {
        _chatScrollController.animateTo(
          _chatScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _handleImport() async {
    if (_isImporting) return;
    final paths = await _importService.pickDocumentPaths();
    if (paths.isEmpty || !mounted) return;

    final token = ImportCancellationToken();
    setState(() {
      _isImporting = true;
      _cancelToken = token;
      _importProgress = const ImportProgress(0.05, 'Đang chuẩn bị...');
    });

    var importedCount = 0;
    String? lastWarning;
    String? lastError;

    for (var i = 0; i < paths.length; i++) {
      if (token.isCancelled) break;
      try {
        final res = await _importService.importFile(
          sourcePath: paths[i],
          cancelToken: token,
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _importProgress = ImportProgress(
                p.progress,
                paths.length > 1 ? '[${i + 1}/${paths.length}] ${p.label}' : p.label,
              );
            });
          },
        );
        if (!res.wasDuplicate) {
          importedCount++;
          if (res.document.id != null) {
            _selectedDocIds.add(res.document.id!);
          }
        }
        if (res.warningMessage != null) lastWarning = res.warningMessage;
      } on CancelledImportException {
        break;
      } catch (e) {
        lastError = e.toString();
      }
    }

    await _loadDocuments();
    if (!mounted) return;
    setState(() {
      _isImporting = false;
      _cancelToken = null;
    });

    final msg = lastError != null
        ? 'Lỗi nhập tài liệu: $lastError'
        : token.isCancelled
            ? 'Đã hủy nhập tài liệu.'
            : lastWarning ?? 'Đã nhập $importedCount tài liệu vào kho nghiên cứu.';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _handleDeleteDoc(ImportedDocument doc) async {
    if (doc.id != null) _selectedDocIds.remove(doc.id);
    await _importService.deleteDocument(doc);
    await _loadDocuments();
  }

  Future<void> _runQuery([String? overrideQuery]) async {
    final q = (overrideQuery ?? _queryController.text).trim();
    if (q.isEmpty || _isAsking) return;
    final sessionId = _activeSessionId;
    if (sessionId == null) return;

    final isDeep = _deepResearchMode;
    if (overrideQuery == null) _queryController.clear();

    // Auto-title thread on first prompt
    if (_messages.isEmpty) {
      final shortTitle = q.length > 26 ? '${q.substring(0, 26)}…' : q;
      await _db.renameChatSession(sessionId, '$_sessionPrefix$shortTitle');
      await _loadResearchSessions();
    }

    setState(() {
      _isAsking = true;
      _messages = [
        ..._messages,
        _ResearchMessage(role: 'user', text: q, isDeepResearch: isDeep),
      ];
    });
    _scrollToBottom();
    await _db.addChatMessage('user', q, isDeep ? 'deep' : 'qa', sessionId: sessionId);

    try {
      final allNotes = _includePersonalNotes ? await _db.getAllNotes() : <Note>[];
      final scopedDocs = _documents
          .where((d) => d.id != null && _selectedDocIds.contains(d.id))
          .toList();
      final allChunks = await _db.getAllDocumentChunks();
      final scopedChunks = allChunks
          .where((c) => _selectedDocIds.contains(c.docId))
          .toList();

      final hits = await RagIndexService().hybridSearch(
        rawNotes: allNotes,
        documents: scopedDocs,
        documentChunks: scopedChunks,
        query: q,
        limit: isDeep ? 10 : 6,
      );

      String answer;
      String mode = hits.any((h) => h.retrievalMode == 'hybrid') ? 'hybrid' : 'bm25';

      if (hits.isEmpty) {
        answer =
            'Không tìm thấy đoạn liên quan trong các nguồn đang chọn. '
            'Hãy nhập thêm tài liệu hoặc bật "Gồm ghi chú cá nhân".';
      } else {
        final contextBlock = hits
            .map((h) => '### [${h.citationLabel}]\n${h.bestChunk}')
            .join('\n\n');

        final prompt = isDeep
            ? 'Bạn là trợ lý nghiên cứu chuyên sâu (tương tự NotebookLM). '
                'Dựa CHỈ vào các nguồn bên dưới, hãy tự tổng hợp thành một bản ghi chú nghiên cứu rõ ràng theo cấu trúc:\n'
                '1. **Tóm tắt cốt lõi**\n'
                '2. **Các phát hiện chính** (gạch đầu dòng kèm trích dẫn `[Tên nguồn · Trang/Sheet]`)\n'
                '3. **Điểm cần lưu ý / Câu hỏi mở**\n'
                '4. **Đề xuất hành động tiếp theo**\n\n'
                'Nguồn dữ liệu:\n$contextBlock\n\nChủ đề nghiên cứu: $q'
            : 'Dựa CHỈ vào các đoạn nguồn dưới đây để trả lời ngắn gọn, chính xác câu hỏi của người dùng. '
                'Bắt buộc trích dẫn `[Tên nguồn · Trang/Sheet]` ngay sau ý liên quan.\n\n'
                'Nguồn dữ liệu:\n$contextBlock\n\nCâu hỏi: $q';

        answer = await _aiService.sendMessage(prompt, mode: AiMode.chat);
      }

      Note? autoSaved;
      if (isDeep && _autoSaveResearchNote && hits.isNotEmpty) {
        autoSaved = await _saveInsightAsNote(
          title: '[Nghiên cứu] ${q.length > 48 ? '${q.substring(0, 48)}…' : q}',
          content: answer,
          hits: hits,
          showToast: false,
        );
      }

      await _db.addChatMessage(
        'assistant',
        answer,
        '${isDeep ? "deep" : "qa"}_$mode',
        sessionId: sessionId,
      );

      if (!mounted) return;
      setState(() {
        _isAsking = false;
        _messages = [
          ..._messages,
          _ResearchMessage(
            role: 'assistant',
            text: answer,
            hits: hits,
            mode: mode,
            isDeepResearch: isDeep,
            savedNote: autoSaved,
          ),
        ];
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAsking = false;
        _messages = [
          ..._messages,
          _ResearchMessage(
            role: 'assistant',
            text: 'Có lỗi khi nghiên cứu: $e',
          ),
        ];
      });
      _scrollToBottom();
    }
  }

  Future<Note> _saveInsightAsNote({
    required String title,
    required String content,
    List<UnifiedRagHit> hits = const [],
    bool showToast = true,
  }) async {
    final sourcesText = hits.isEmpty
        ? ''
        : '\n\n---\nNguồn trích dẫn:\n${hits.map((h) => '- ${h.citationLabel}').toSet().join('\n')}';
    final now = DateTime.now();
    final note = Note(
      title: title,
      content: '$content$sourcesText',
      tags: const ['nghien-cuu'],
      createdAt: now,
      updatedAt: now,
    );
    final newId = await _db.upsertNote(note);
    final saved = Note(
      id: newId,
      title: note.title,
      content: note.content,
      tags: note.tags,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
    );
    await _loadResearchNotes();
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Đã lưu ghi chú: "$title"'),
          action: SnackBarAction(
            label: 'Mở',
            onPressed: () {
              if (!mounted) return;
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => QuillEditorScreen(note: saved)),
              );
            },
          ),
        ),
      );
    }
    return saved;
  }

  Future<void> _distillFullThreadToNote() async {
    if (_messages.isEmpty || _isAsking) return;
    setState(() => _isAsking = true);
    try {
      final transcript = _messages
          .map((m) => '${m.role == 'user' ? 'Hỏi' : 'AI'}: ${m.text}')
          .join('\n\n');
      final activeTitle = _activeThreadLabel();
      final prompt =
          'Hãy tổng hợp toàn bộ cuộc nghiên cứu sau thành MỘT bản ghi chú gọn gàng, '
          'có tiêu đề phụ rõ ràng, gạch đầu dòng ý chính và kết luận:\n\n$transcript';
      final summary = await _aiService.sendMessage(prompt, mode: AiMode.chat);
      await _saveInsightAsNote(
        title: '[Nghiên cứu] $activeTitle',
        content: summary,
        showToast: true,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi tổng hợp: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isAsking = false);
    }
  }

  String _activeThreadLabel() {
    for (final s in _sessions) {
      if (s['id'] == _activeSessionId) {
        return (s['title'] ?? '').toString().replaceFirst(_sessionPrefix, '');
      }
    }
    return 'Chủ đề nghiên cứu';
  }

  void _openHit(UnifiedRagHit hit) {
    if (hit.sourceType == 'note' && hit.note != null) {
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
      return;
    }

    if (hit.sourceType == 'doc' && hit.document != null) {
      int? pageNum;
      String? sheetName;
      final loc = hit.pageOrSheet ?? '';
      final pageMatch = RegExp(r'Trang\s+(\d+)').firstMatch(loc);
      if (pageMatch != null) pageNum = int.tryParse(pageMatch.group(1)!);
      final sheetMatch = RegExp(r'Sheet:\s*([^\(]+)').firstMatch(loc);
      if (sheetMatch != null) sheetName = sheetMatch.group(1)?.trim();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DocumentViewerScreen(
            document: hit.document!,
            initialPage: pageNum,
            initialSheetName: sheetName,
          ),
        ),
      );
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  IconData _iconForType(String ext) {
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: cs.surface,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 1080;
          if (isWide) {
            return Row(
              children: [
                SizedBox(
                  width: 280,
                  child: _buildSourcesPane(cs),
                ),
                VerticalDivider(
                  width: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.25),
                ),
                Expanded(child: _buildResearchChatPane(cs)),
                VerticalDivider(
                  width: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.25),
                ),
                SizedBox(
                  width: 280,
                  child: _buildStudioNotesPane(cs),
                ),
              ],
            );
          }

          return Column(
            children: [
              SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                  child: SegmentedButton<int>(
                    segments: [
                      ButtonSegment(
                        value: 0,
                        icon: const Icon(Icons.folder_outlined, size: 16),
                        label: Text('Nguồn (${_documents.length})'),
                      ),
                      const ButtonSegment(
                        value: 1,
                        icon: Icon(Icons.auto_awesome, size: 16),
                        label: Text('Nghiên cứu'),
                      ),
                      ButtonSegment(
                        value: 2,
                        icon: const Icon(Icons.sticky_note_2_outlined, size: 16),
                        label: Text('Ghi chú (${_researchNotes.length})'),
                      ),
                    ],
                    selected: {_mobileTab},
                    onSelectionChanged: (s) => setState(() => _mobileTab = s.first),
                  ),
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _mobileTab,
                  children: [
                    _buildSourcesPane(cs),
                    _buildResearchChatPane(cs),
                    _buildStudioNotesPane(cs),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // === LEFT PANE: SOURCES ===
  Widget _buildSourcesPane(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Row(
              children: [
                Text(
                  'Nguồn',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_selectedDocIds.length}/${_documents.length}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: _isImporting ? null : _handleImport,
                icon: const Icon(Icons.add_rounded, size: 19),
                label: const Text('Thêm tài liệu'),
              ),
            ),
          ),
          if (_isImporting)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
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
                            _importProgress.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        InkWell(
                          onTap: () => _cancelToken?.cancel(),
                          child: Icon(Icons.close, size: 16, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: _importProgress.progress.clamp(0.0, 1.0),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: FilterChip(
              selected: _includePersonalNotes,
              onSelected: (v) => setState(() => _includePersonalNotes = v),
              avatar: Icon(
                Icons.note_outlined,
                size: 16,
                color: _includePersonalNotes ? cs.onPrimaryContainer : cs.onSurfaceVariant,
              ),
              label: const Text('Gồm ghi chú cá nhân'),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  _includePersonalNotes
                      ? M3ETokens.chipSelectedRadius
                      : M3ETokens.chipPillRadius,
                ),
              ),
            ),
          ),
          Divider(height: 16, color: cs.outlineVariant.withValues(alpha: 0.25)),
          Expanded(
            child: _loadingDocs
                ? const Center(child: CircularProgressIndicator())
                : _documents.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.folder_open_rounded,
                              size: 38,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Chưa có tài liệu',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Hỗ trợ PDF, Word (.docx), Excel (.xlsx), Markdown và TXT.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                        itemCount: _documents.length,
                        itemBuilder: (context, idx) {
                          final doc = _documents[idx];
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
                                      onChanged: (v) {
                                        setState(() {
                                          if (v == true) {
                                            _selectedDocIds.add(id);
                                          } else {
                                            _selectedDocIds.remove(id);
                                          }
                                        });
                                      },
                                    ),
                                    Icon(
                                      _iconForType(doc.fileType),
                                      size: 18,
                                      color: cs.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            doc.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            '${doc.fileType.toUpperCase()} · ${_formatSize(doc.fileSize)} · $unit',
                                            style: TextStyle(
                                              fontSize: 11,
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
                                        size: 17,
                                        color: cs.onSurfaceVariant,
                                      ),
                                      onPressed: () => _handleDeleteDoc(doc),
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

  // === CENTER PANE: MULTI-THREAD RESEARCH CHAT ===
  Widget _buildResearchChatPane(ColorScheme cs) {
    const starterPrompts = [
      'Tóm tắt ý chính từ các nguồn đã chọn',
      'Tìm điểm mâu thuẫn hoặc rủi ro cần lưu ý',
      'Lập danh sách việc cần làm kèm trích dẫn',
    ];

    return Column(
      children: [
        // Top thread switcher bar (multi-thread NotebookLM chats)
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.2)),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ..._sessions.map((s) {
                        final id = s['id'] as int;
                        final label = (s['title'] ?? '')
                            .toString()
                            .replaceFirst(_sessionPrefix, '');
                        final isActive = id == _activeSessionId;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: InputChip(
                            selected: isActive,
                            label: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onSelected: (_) => _selectThread(id),
                            onDeleted: _sessions.length > 1
                                ? () => _deleteThread(id)
                                : null,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                isActive
                                    ? M3ETokens.chipSelectedRadius
                                    : M3ETokens.chipPillRadius,
                              ),
                            ),
                          ),
                        );
                      }),
                      ActionChip(
                        avatar: const Icon(Icons.add_rounded, size: 16),
                        label: const Text('Chủ đề mới'),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                        ),
                        onPressed: _createNewThread,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // Chat messages area
        Expanded(
          child: _messages.isEmpty
              ? Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              gradient: M3ETokens.aiGradient,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: const Icon(
                              Icons.auto_awesome,
                              color: Colors.white,
                              size: 28,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Phòng Nghiên cứu AI',
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Chia nhỏ từng chủ đề thành các đoạn chat riêng. Bật "Tự nghiên cứu" để AI tự quét nguồn, tổng hợp và lưu thẳng thành ghi chú.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 18),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            runSpacing: 8,
                            children: starterPrompts
                                .map(
                                  (p) => ActionChip(
                                    label: Text(p, style: const TextStyle(fontSize: 12.5)),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        M3ETokens.chipPillRadius,
                                      ),
                                    ),
                                    onPressed: () => _runQuery(p),
                                  ),
                                )
                                .toList(),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _chatScrollController,
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  itemCount: _messages.length + (_isAsking ? 1 : 0),
                  itemBuilder: (context, idx) {
                    if (idx == _messages.length) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _deepResearchMode
                                  ? 'AI đang tự nghiên cứu & tổng hợp nguồn...'
                                  : 'Đang tra cứu ngữ cảnh...',
                              style: TextStyle(
                                fontSize: 13,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    final msg = _messages[idx];
                    final isUser = msg.role == 'user';
                    return Align(
                      alignment:
                          isUser ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        constraints: const BoxConstraints(maxWidth: 680),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: isUser
                              ? cs.primaryContainer
                              : cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!isUser && msg.isDeepResearch)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.science_rounded,
                                      size: 14,
                                      color: cs.primary,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      'Bản nghiên cứu tự động',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            SelectableText(
                              msg.text,
                              style: TextStyle(
                                fontSize: 14.5,
                                height: 1.58,
                                color: isUser
                                    ? cs.onPrimaryContainer
                                    : cs.onSurface.withValues(alpha: 0.92),
                              ),
                            ),
                            if (!isUser && msg.hits.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: msg.hits
                                    .map(
                                      (h) => ActionChip(
                                        avatar: Icon(
                                          h.sourceType == 'doc'
                                              ? _iconForType(h.fileType ?? 'txt')
                                              : Icons.note_outlined,
                                          size: 14,
                                          color: cs.primary,
                                        ),
                                        label: Text(
                                          h.citationLabel,
                                          style: const TextStyle(fontSize: 11.5),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            M3ETokens.chipPillRadius,
                                          ),
                                        ),
                                        onPressed: () => _openHit(h),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ],
                            if (!isUser) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (msg.savedNote != null)
                                    TextButton.icon(
                                      onPressed: () {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => QuillEditorScreen(
                                              note: msg.savedNote,
                                            ),
                                          ),
                                        );
                                      },
                                      icon: const Icon(Icons.check_circle, size: 15),
                                      label: const Text('Đã tự lưu note · Mở'),
                                    )
                                  else
                                    TextButton.icon(
                                      onPressed: () async {
                                        final saved = await _saveInsightAsNote(
                                          title:
                                              '[Nghiên cứu] ${_activeThreadLabel()}',
                                          content: msg.text,
                                          hits: msg.hits,
                                        );
                                        if (!mounted) return;
                                        setState(() {
                                          final copy = [..._messages];
                                          copy[idx] = msg.copyWith(savedNote: saved);
                                          _messages = copy;
                                        });
                                      },
                                      icon: const Icon(
                                        Icons.bookmark_add_outlined,
                                        size: 15,
                                      ),
                                      label: const Text('Lưu thành ghi chú'),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),

        // Expressive floating pill composer
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    ChoiceChip(
                      selected: !_deepResearchMode,
                      label: const Text('Hỏi nhanh'),
                      avatar: const Icon(Icons.bolt_rounded, size: 16),
                      onSelected: (_) => setState(() => _deepResearchMode = false),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          !_deepResearchMode
                              ? M3ETokens.chipSelectedRadius
                              : M3ETokens.chipPillRadius,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      selected: _deepResearchMode,
                      label: const Text('Tự nghiên cứu'),
                      avatar: const Icon(Icons.science_outlined, size: 16),
                      onSelected: (_) => setState(() => _deepResearchMode = true),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          _deepResearchMode
                              ? M3ETokens.chipSelectedRadius
                              : M3ETokens.chipPillRadius,
                        ),
                      ),
                    ),
                    if (_deepResearchMode) ...[
                      const SizedBox(width: 8),
                      FilterChip(
                        selected: _autoSaveResearchNote,
                        label: const Text('Tự lưu note'),
                        onSelected: (v) =>
                            setState(() => _autoSaveResearchNote = v),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            M3ETokens.chipPillRadius,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _queryController,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _runQuery(),
                          decoration: InputDecoration(
                            hintText: _deepResearchMode
                                ? 'Nhập chủ đề để AI tự nghiên cứu & viết note...'
                                : 'Hỏi nhanh trên các nguồn đang chọn...',
                            border: InputBorder.none,
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        decoration: const BoxDecoration(
                          gradient: M3ETokens.aiGradient,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          onPressed: _isAsking ? null : () => _runQuery(),
                          icon: const Icon(
                            Icons.arrow_upward_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // === RIGHT PANE: STUDIO AUTO-NOTES ===
  Widget _buildStudioNotesPane(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Row(
              children: [
                Text(
                  'Sổ tay AI',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_researchNotes.length} note',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                onPressed: _messages.isEmpty || _isAsking
                    ? null
                    : _distillFullThreadToNote,
                icon: const Icon(Icons.summarize_outlined, size: 18),
                label: const Text('Tổng hợp cả chủ đề'),
              ),
            ),
          ),
          Divider(height: 20, color: cs.outlineVariant.withValues(alpha: 0.25)),
          Expanded(
            child: _researchNotes.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.auto_stories_outlined,
                          size: 36,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Chưa có ghi chú nghiên cứu',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Bấm "Lưu thành ghi chú" hoặc bật "Tự nghiên cứu" để AI tự tổng hợp lưu tại đây.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: _researchNotes.length,
                    itemBuilder: (context, i) {
                      final note = _researchNotes[i];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        elevation: 0,
                        color: cs.surfaceContainerHigh,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => QuillEditorScreen(note: note),
                              ),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  note.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  note.content.replaceAll('\n', ' '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: cs.onSurfaceVariant,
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
        ],
      ),
    );
  }
}
