import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' as quill;
import 'dart:convert';

class RichNoteEditorScreen extends StatefulWidget {
  final String? noteId;
  final String? initialTitle;
  final String? initialContent;

  const RichNoteEditorScreen({
    super.key,
    this.noteId,
    this.initialTitle,
    this.initialContent,
  });

  @override
  State<RichNoteEditorScreen> createState() => _RichNoteEditorScreenState();
}

class _RichNoteEditorScreenState extends State<RichNoteEditorScreen> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _titleController;
  late quill.QuillController _quillController;
  final FocusNode _editorFocusNode = FocusNode();
  bool _isSaving = false;


  final List<Color> _highlightColors = [
    Colors.yellow.withOpacity(0.3),
    Colors.green.withOpacity(0.3),
    Colors.blue.withOpacity(0.3),
    Colors.pink.withOpacity(0.3),
    Colors.orange.withOpacity(0.3),
  ];

  late ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _titleController = TextEditingController(text: widget.initialTitle ?? '');
    
    // Initialize Quill controller
    if (widget.initialContent != null && widget.initialContent!.isNotEmpty) {
      try {
        final doc = quill.Document.fromJson(jsonDecode(widget.initialContent!));
        _quillController = quill.QuillController(
          document: doc,
          selection: const TextSelection.collapsed(offset: 0),
        );
      } catch (e) {
        _quillController = quill.QuillController.basic();
        _quillController.document.insert(0, widget.initialContent!);
      }
    } else {
      _quillController = quill.QuillController.basic();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _quillController.dispose();
    _scrollController.dispose();
    _editorFocusNode.dispose();
    super.dispose();
  }

  // ... [keep other methods like _getContentAsJson, _applyHighlight, etc. unchanged if possible, but replace_file_content needs contiguous block]
  // Since I need to replace the whole body to wrap in QuillProvider, I will include the helper methods here or assume they are outside the replacement block if I target correctly.
  // The helper methods are in lines 68-172. I can keep them if I target around them, but QuillProvider needs to wrap the Scaffold body.

  String _getContentAsJson() {
    return jsonEncode(_quillController.document.toDelta().toJson());
  }

  void _applyHighlight(Color color) {
    final selection = _quillController.selection;
    if (!selection.isCollapsed) {
      _quillController.formatSelection(
        quill.BackgroundAttribute('#${color.value.toRadixString(16).substring(2)}'),
      );
    }
  }

  void _removeHighlight() {
    final selection = _quillController.selection;
    if (!selection.isCollapsed) {
      _quillController.formatSelection(
        quill.Attribute.background,
      );
    }
  }

  void _insertComment() {
    showDialog(
      context: context,
      builder: (context) {
        String comment = '';
        return AlertDialog(
          title: const Text('Thêm ghi chú nội tuyến'),
          content: TextField(
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'Nhập ghi chú...',
              border: OutlineInputBorder(),
            ),
            maxLines: 3,
            onChanged: (value) => comment = value,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy'),
            ),
            ElevatedButton(
              onPressed: () {
                if (comment.isNotEmpty) {
                  final index = _quillController.selection.baseOffset;
                  _quillController.document.insert(index, '💬 ');
                  _quillController.formatText(index, 2, quill.ColorAttribute('#2196F3'));
                  _quillController.formatText(index, 2, quill.Attribute.italic);
                  
                  _quillController.document.insert(index + 2, comment);
                  _quillController.formatText(index + 2, comment.length, quill.ColorAttribute('#9E9E9E'));
                  _quillController.formatText(index + 2, comment.length, quill.Attribute.italic);
                  _quillController.document.insert(index + 2 + comment.length, ' ');
                  
                  Navigator.pop(context);
                }
              },
              child: const Text('Thêm'),
            ),
          ],
        );
      },
    );
  }

  void _saveNote() {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);

    final title = _titleController.text.trim();
    final content = _getContentAsJson();

    Navigator.pop(context, {
      'title': title,
      'content': content,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chỉnh sửa ghi chú'),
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
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              // Title field
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextFormField(
                  controller: _titleController,
                  decoration: const InputDecoration(
                    labelText: 'Tiêu đề',
                    hintText: 'Nhập tiêu đề ghi chú...',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.title),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Vui lòng nhập tiêu đề';
                    }
                    return null;
                  },
                  textInputAction: TextInputAction.next,
                ),
              ),

              // Toolbar
              Container(
                padding: const EdgeInsets.symmetric(vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  border: Border(
                    top: BorderSide(color: Colors.grey[300]!),
                    bottom: BorderSide(color: Colors.grey[300]!),
                  ),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      // Standard Quill toolbar
                      quill.QuillSimpleToolbar(
                        controller: _quillController,
                        config: const quill.QuillSimpleToolbarConfig(
                          showFontFamily: false,
                          showFontSize: false,
                          showSubscript: false,
                          showSuperscript: false,
                          showSearchButton: false,
                          showCodeBlock: false,
                          showInlineCode: false,
                          showColorButton: true,
                          showBackgroundColorButton: false,
                          multiRowsDisplay: false,
                        ),
                      ),
                      
                      const VerticalDivider(),
                      
                      // Highlight colors
                      Tooltip(
                        message: 'Tô màu',
                        child: PopupMenuButton<Color>(
                          icon: const Icon(Icons.highlight, color: Colors.orange),
                          itemBuilder: (context) => [
                            ..._highlightColors.map((color) => PopupMenuItem(
                              value: color,
                              child: Row(
                                children: [
                                  Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: color,
                                      border: Border.all(color: Colors.grey),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Text('Tô màu'),
                                ],
                              ),
                            )),
                            const PopupMenuItem(
                              value: null,
                              child: Row(
                                children: [
                                  Icon(Icons.highlight_off, color: Colors.grey),
                                  SizedBox(width: 8),
                                  Text('Xóa tô màu'),
                                ],
                              ),
                            ),
                          ],
                          onSelected: (color) {
                            if (color == null) {
                              _removeHighlight();
                            } else {
                              _applyHighlight(color);
                            }
                          },
                        ),
                      ),
                      
                      // Insert comment
                      IconButton(
                        icon: const Icon(Icons.comment, color: Colors.blue),
                        onPressed: _insertComment,
                        tooltip: 'Chèn ghi chú',
                      ),
                    ],
                  ),
                ),
              ),

              // Editor
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  child: quill.QuillEditor.basic(
                    controller: _quillController,
                    focusNode: _editorFocusNode,
                    scrollController: _scrollController,
                    config: const quill.QuillEditorConfig(
                      placeholder: 'Nhập nội dung ghi chú...',
                      padding: EdgeInsets.all(0),
                      autoFocus: false,
                      expands: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
