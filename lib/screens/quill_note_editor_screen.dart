import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' as quill;
import 'dart:async';
import 'dart:convert';
import '../models/note.dart';
import '../services/sync_service.dart';
import '../services/ai_service.dart';
import '../widgets/gemini_companion_overlay.dart';

class QuillNoteEditorScreen extends StatefulWidget {
  final Note? note;

  const QuillNoteEditorScreen({super.key, this.note});

  @override
  State<QuillNoteEditorScreen> createState() => _QuillNoteEditorScreenState();
}

class _QuillNoteEditorScreenState extends State<QuillNoteEditorScreen> {
  final SyncService _syncService = SyncService();
  final AiService _aiService = AiService();
  
  late TextEditingController _titleController;
  late quill.QuillController _quillController;
  final FocusNode _editorFocusNode = FocusNode();
  
  bool _isSaving = false;
  bool _hasChanges = false;
  bool _isCompanionOpen = false;
  bool _isInitialized = false;

  // Ghost Suggestion State
  Timer? _suggestionTimer;
  String? _ghostText;
  int? _ghostTextOffset;
  bool _isSuggesting = false;
  bool _isInsertingGhost = false; // Flag to prevent infinite loop

  @override
  void initState() {
    super.initState();
    _initializeControllers();
  }

  void _initializeControllers() {
    _titleController = TextEditingController(text: widget.note?.title ?? '');
    
    String content = widget.note?.content ?? '';
    if (content.startsWith('[{"insert":')) {
      try {
        final doc = quill.Document.fromJson(jsonDecode(content));
        _quillController = quill.QuillController(
          document: doc,
          selection: const TextSelection.collapsed(offset: 0),
        );
      } catch (e) {
        _quillController = quill.QuillController.basic();
        if (content.isNotEmpty) _quillController.document.insert(0, content);
      }
    } else {
      _quillController = quill.QuillController.basic();
      if (content.isNotEmpty) _quillController.document.insert(0, content);
    }

    _titleController.addListener(() => setState(() => _hasChanges = true));
    _quillController.addListener(_onQuillChanged);
    
    setState(() => _isInitialized = true);
  }

  void _onQuillChanged() {
    if (_isInsertingGhost) return; // Don't trigger if we are the ones changing it

    if (!_hasChanges && _isInitialized) {
      setState(() => _hasChanges = true);
    }
    
    // 1. If user types anything while ghost text exists, remove it immediately
    if (_ghostText != null) {
      _clearGhostText();
    }

    // 2. Start timer for new suggestion
    _suggestionTimer?.cancel();
    _suggestionTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _isCompanionOpen) {
        _fetchGhostSuggestion();
      }
    });
  }

  Future<void> _fetchGhostSuggestion() async {
    if (_isSuggesting || !mounted) return;
    
    final currentText = _quillController.document.toPlainText().trim();
    if (currentText.isEmpty) return;

    setState(() => _isSuggesting = true);

    try {
      final response = await _aiService.sendMessage(
        "Viết tiếp nội dung sau (tối đa 20 từ):\n\n$currentText",
        mode: AiMode.suggest,
      );

      final cleanResponse = response.trim();
      if (mounted && cleanResponse.isNotEmpty && _ghostText == null) {
        final offset = _quillController.selection.baseOffset;
        
        setState(() {
          _ghostText = cleanResponse;
          _ghostTextOffset = offset;
          _isInsertingGhost = true;
        });
        
        // Insert ghost text with a clear visual style (Grey)
        _quillController.document.insert(offset, cleanResponse);
        _quillController.formatText(offset, cleanResponse.length, const quill.ColorAttribute('#AAAAAA'));
        
        // Return cursor to where it was (before the ghost text)
        _quillController.updateSelection(TextSelection.collapsed(offset: offset), quill.ChangeSource.local);
        
        setState(() => _isInsertingGhost = false);
      }
    } catch (e) {
      debugPrint("Suggestion Error: $e");
    } finally {
      if (mounted) setState(() => _isSuggesting = false);
    }
  }

  void _clearGhostText() {
    if (_ghostText == null || _ghostTextOffset == null) return;
    
    final offset = _ghostTextOffset!;
    final len = _ghostText!.length;
    
    setState(() => _isInsertingGhost = true);
    
    // Check if the text at that position is still our ghost text
    // (Basic check to avoid deleting user's new content if sync failed)
    _quillController.document.delete(offset, len);
    
    _ghostText = null;
    _ghostTextOffset = null;
    _isInsertingGhost = false;
    setState(() {});
  }

  void _acceptSuggestion() {
    if (_ghostText == null || _ghostTextOffset == null) return;
    
    final offset = _ghostTextOffset!;
    final len = _ghostText!.length;

    setState(() => _isInsertingGhost = true);
    
    // Remove the grey color format to make it "real" text
    _quillController.formatText(offset, len, const quill.ColorAttribute(null));
    
    // Move cursor to the end
    _quillController.updateSelection(TextSelection.collapsed(offset: offset + len), quill.ChangeSource.local);
    
    _ghostText = null;
    _ghostTextOffset = null;
    _isInsertingGhost = false;
    setState(() {});
  }

  @override
  void dispose() {
    _suggestionTimer?.cancel();
    _titleController.dispose();
    _quillController.dispose();
    _editorFocusNode.dispose();
    super.dispose();
  }

  Future<void> _saveNote() async {
    _clearGhostText();
    setState(() => _isSaving = true);
    try {
      final note = Note(
        id: widget.note?.id,
        title: _titleController.text.trim(),
        content: jsonEncode(_quillController.document.toDelta().toJson()),
        createdAt: widget.note?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      );
      await _syncService.saveNote(note, isNew: widget.note == null);
      if (mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.note != null ? 'Chỉnh sửa' : 'Tạo mới'),
        backgroundColor: theme.colorScheme.inversePrimary,
        actions: [
          if (_isSaving) const Center(child: Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))))
          else IconButton(icon: const Icon(Icons.save), onPressed: _saveNote),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(controller: _titleController, decoration: const InputDecoration(labelText: 'Tiêu đề')),
              ),
              Expanded(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(12)),
                  child: quill.QuillEditor.basic(
                    controller: _quillController,
                    focusNode: _editorFocusNode,
                    config: const quill.QuillEditorConfig(placeholder: 'Nhập nội dung...', padding: EdgeInsets.all(12)),
                  ),
                ),
              ),
              // Acceptance UI
              if (_ghostText != null)
                Container(
                  padding: const EdgeInsets.all(8),
                  color: theme.colorScheme.primaryContainer.withOpacity(0.5),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.lightbulb_outline, size: 16),
                      const SizedBox(width: 8),
                      const Text("Dùng gợi ý? ", style: TextStyle(fontSize: 12)),
                      TextButton(onPressed: _acceptSuggestion, child: const Text("Chấp nhận")),
                      IconButton(icon: const Icon(Icons.close, size: 16), onPressed: _clearGhostText),
                    ],
                  ),
                ),
            ],
          ),
          GeminiCompanionOverlay(
            currentContent: _quillController.document.toPlainText(),
            currentTitle: _titleController.text,
            isOpen: _isCompanionOpen,
            onToggle: () => setState(() => _isCompanionOpen = !_isCompanionOpen),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => setState(() => _isCompanionOpen = !_isCompanionOpen),
        child: const Icon(Icons.auto_awesome),
      ),
    );
  }
}
