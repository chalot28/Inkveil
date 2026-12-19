import 'package:flutter/material.dart';
import '../models/note.dart';
import '../services/sync_service.dart';
import '../controllers/highlight_controller.dart';
import '../widgets/gemini_companion_overlay.dart';
import 'gemini_screen.dart';

class SimpleNoteEditorScreen extends StatefulWidget {
  final Note? note;

  const SimpleNoteEditorScreen({super.key, this.note});

  @override
  State<SimpleNoteEditorScreen> createState() => _SimpleNoteEditorScreenState();
}

class _SimpleNoteEditorScreenState extends State<SimpleNoteEditorScreen> {
  final SyncService _syncService = SyncService();
  final _formKey = GlobalKey<FormState>();
  
  late TextEditingController _titleController;
  late HighlightTextController _contentController;
  
  bool _isSaving = false;
  bool _hasChanges = false;
  bool _isCompanionOpen = false;
  

  Color _selectedHighlightColor = Colors.yellow;
  final List<Color> _highlightColors = [
    Colors.yellow,
    Colors.lightGreen,
    Colors.lightBlue,
    Colors.pink.shade200,
    Colors.orange.shade200,
    Colors.purple.shade200,
  ];

  bool get _isEditing => widget.note != null;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.note?.title ?? '');
    _contentController = HighlightTextController(text: widget.note?.content ?? '');
    
    _titleController.addListener(_onTextChanged);
    _contentController.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    if (!_hasChanges) {
      setState(() {
        _hasChanges = true;
      });
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  void _highlightSelectedText() {
    _contentController.highlightSelection(_selectedHighlightColor);
  }

  Future<void> _saveNote() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isSaving = true;
    });

    try {
      final now = DateTime.now();
      final note = Note(
        id: widget.note?.id,
        title: _titleController.text.trim(),
        content: _contentController.text.trim(),
        createdAt: widget.note?.createdAt ?? now,
        updatedAt: now,
      );

      final result = await _syncService.saveNote(note, isNew: !_isEditing);

      if (mounted) {
        if (result.success) {
          Navigator.pop(context, true);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message ?? 'Lỗi khi lưu ghi chú'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Lỗi: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<bool> _confirmDiscard() async {
    if (!_hasChanges) return true;

    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Bỏ thay đổi?'),
        content: const Text('Bạn có những thay đổi chưa lưu. Bạn có muốn bỏ chúng không?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Tiếp tục chỉnh sửa'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Bỏ thay đổi'),
          ),
        ],
      ),
    );

    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_hasChanges,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldPop = await _confirmDiscard();
        if (shouldPop && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isEditing ? 'Chỉnh sửa ghi chú' : 'Tạo ghi chú mới'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
          actions: [
            if (_isSaving)
              const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                icon: const Icon(Icons.save),
                onPressed: _saveNote,
                tooltip: 'Lưu',
              ),
          ],
        ),
        body: SafeArea(
          child: Stack(
            children: [
              Form(
                key: _formKey,
                child: Column(
                  children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: TextFormField(
                    controller: _titleController,
                    decoration: InputDecoration(
                      labelText: 'Tiêu đề',
                      hintText: 'Nhập tiêu đề ghi chú...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      prefixIcon: const Icon(Icons.title),
                      filled: true,
                      fillColor: Colors.white,
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Vui lòng nhập tiêu đề';
                      }
                      return null;
                    },
                    textInputAction: TextInputAction.next,
                    style: const TextStyle(fontSize: 16),
                  ),
                ),


                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    border: Border(
                      bottom: BorderSide(color: Colors.grey.shade300),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.border_color, size: 20, color: Colors.grey),
                      const SizedBox(width: 8),
                      
                      ...List.generate(_highlightColors.length, (index) {
                        final color = _highlightColors[index];
                        final isSelected = color == _selectedHighlightColor;
                        return GestureDetector(
                          onTap: () {
                            setState(() {
                              _selectedHighlightColor = color;
                            });
                          },
                          child: Container(
                            width: 28,
                            height: 28,
                            margin: const EdgeInsets.only(right: 6),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isSelected ? Colors.black : Colors.grey.shade400,
                                width: isSelected ? 2 : 1,
                              ),
                            ),
                            child: isSelected 
                              ? const Icon(Icons.check, size: 16, color: Colors.black54)
                              : null,
                          ),
                        );
                      }),
                      
                      const Spacer(),
                      
                      ElevatedButton.icon(
                        onPressed: _highlightSelectedText,
                        icon: const Icon(Icons.highlight, size: 18),
                        label: const Text('Đánh dấu'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _selectedHighlightColor,
                          foregroundColor: Colors.black87,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        ),
                      ),
                    ],
                  ),
                ),

                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: TextFormField(
                      controller: _contentController,
                      decoration: InputDecoration(
                        labelText: 'Nội dung',
                        hintText: 'Nhập nội dung ghi chú...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignLabelWithHint: true,
                        filled: true,
                        fillColor: Colors.white,
                      ),
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      style: const TextStyle(fontSize: 15, height: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          GeminiCompanionOverlay(
            currentContent: _contentController.text,
            currentTitle: _titleController.text,
            isOpen: _isCompanionOpen,
            onToggle: () => setState(() => _isCompanionOpen = !_isCompanionOpen),
          ),
        ],
      ),
      ),
    );
  }
}

