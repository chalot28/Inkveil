import 'package:flutter/material.dart';
import '../models/note.dart';
import '../services/sync_service.dart';
import '../widgets/highlight_text_field.dart';

class FinalNoteEditorScreen extends StatefulWidget {
  final Note? note;

  const FinalNoteEditorScreen({super.key, this.note});

  @override
  State<FinalNoteEditorScreen> createState() => _FinalNoteEditorScreenState();
}

class _FinalNoteEditorScreenState extends State<FinalNoteEditorScreen> {
  final SyncService _syncService = SyncService();
  final _formKey = GlobalKey<FormState>();
  
  late TextEditingController _titleController;
  late TextEditingController _contentController;
  
  bool _isSaving = false;
  bool _hasChanges = false;
  
  Color _selectedColor = Colors.yellow;
  final List<Color> _colors = [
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
    _contentController = TextEditingController(text: widget.note?.content ?? '');
    _titleController.addListener(_onChanged);
    _contentController.addListener(_onChanged);
  }

  void _onChanged() {
    if (!_hasChanges) {
      setState(() => _hasChanges = true);
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  void _highlightSelection() {
    final selection = _contentController.selection;
    if (selection.isCollapsed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chọn text trước'), duration: Duration(seconds: 1)),
      );
      return;
    }

    final text = _contentController.text;
    final selected = text.substring(selection.start, selection.end);
    final colorHex = _selectedColor.value.toRadixString(16).substring(2);
    final highlighted = '<<$colorHex|$selected>>';
    
    final newText = text.replaceRange(selection.start, selection.end, highlighted);
    _contentController.text = newText;
    _contentController.selection = TextSelection.collapsed(offset: selection.start + highlighted.length);
    
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('✅ Đã đánh dấu'), duration: Duration(seconds: 1)),
    );
  }

  List<InlineSpan> _buildPreviewSpans() {
    final text = _contentController.text;
    final spans = <InlineSpan>[];
    final regex = RegExp(r'<<([0-9a-fA-F]{6})\|(.*?)>>');
    int lastEnd = 0;

    for (final match in regex.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: text.substring(lastEnd, match.start),
          style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
        ));
      }

      final colorHex = match.group(1)!;
      final content = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));

      spans.add(TextSpan(
        text: content,
        style: TextStyle(
          fontSize: 15,
          height: 1.5,
          color: Colors.black87,
          backgroundColor: color.withOpacity(0.6),
        ),
      ));

      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      spans.add(TextSpan(
        text: text.substring(lastEnd),
        style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
      ));
    }

    return spans;
  }

  Future<void> _saveNote() async {
    if (_titleController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nhập tiêu đề'), backgroundColor: Colors.red),
      );
      return;
    }

    setState(() => _isSaving = true);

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

      if (mounted && result.success) {
        Navigator.pop(context, true);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Sửa ghi chú' : 'Tạo mới'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          if (_isSaving)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            IconButton(icon: const Icon(Icons.save), onPressed: _saveNote),
        ],
      ),
      body: Column(
        children: [

          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _titleController,
              decoration: InputDecoration(
                labelText: 'Tiêu đề',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                prefixIcon: const Icon(Icons.title),
                filled: true,
                fillColor: Colors.white,
              ),
            ),
          ),


          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              border: Border(bottom: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Row(
              children: [
                const Text('Bút dạ:', style: TextStyle(fontSize: 13)),
                const SizedBox(width: 8),
                ...List.generate(_colors.length, (i) {
                  final color = _colors[i];
                  return GestureDetector(
                    onTap: () => setState(() => _selectedColor = color),
                    child: Container(
                      width: 28,
                      height: 28,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: color == _selectedColor ? Colors.black : Colors.grey,
                          width: color == _selectedColor ? 2 : 1,
                        ),
                      ),
                    ),
                  );
                }),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: _highlightSelection,
                  icon: const Icon(Icons.highlight, size: 18),
                  label: const Text('Đánh dấu'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _selectedColor,
                    foregroundColor: Colors.black87,
                  ),
                ),
              ],
            ),
          ),


          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: HighlightTextField(
                  controller: _contentController,
                  hintText: 'Nhập nội dung...\n\nMẹo: Chọn text → Chọn màu → Đánh dấu',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
