import 'package:flutter/material.dart';
import '../models/imported_document.dart';
import '../screens/document_viewer_screen.dart';
import '../services/document_import_service.dart';
import '../services/document_parser_service.dart';
import '../theme/m3e_tokens.dart';

/// M3 Expressive sheet/panel for managing local NotebookLM-style sources
/// (PDF, DOCX, XLSX, MD, TXT) directly inside the main Inkveil AI chat.
class ResearchSourcesSheet extends StatefulWidget {
  final Set<int> selectedDocIds;
  final ValueChanged<Set<int>> onSelectionChanged;
  final VoidCallback? onDocumentsUpdated;

  const ResearchSourcesSheet({
    super.key,
    required this.selectedDocIds,
    required this.onSelectionChanged,
    this.onDocumentsUpdated,
  });

  static Future<void> show(
    BuildContext context, {
    required Set<int> selectedDocIds,
    required ValueChanged<Set<int>> onSelectionChanged,
    VoidCallback? onDocumentsUpdated,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
      builder: (_) => ResearchSourcesSheet(
        selectedDocIds: selectedDocIds,
        onSelectionChanged: onSelectionChanged,
        onDocumentsUpdated: onDocumentsUpdated,
      ),
    );
  }

  @override
  State<ResearchSourcesSheet> createState() => _ResearchSourcesSheetState();
}

class _ResearchSourcesSheetState extends State<ResearchSourcesSheet> {
  final DocumentImportService _importService = DocumentImportService();

  List<ImportedDocument> _documents = const [];
  late Set<int> _selected;
  bool _loading = true;
  bool _isImporting = false;
  ImportProgress _progress = const ImportProgress(0, '');
  ImportCancellationToken? _cancelToken;

  @override
  void initState() {
    super.initState();
    _selected = {...widget.selectedDocIds};
    _load();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final docs = await _importService.getAllDocuments();
    if (!mounted) return;
    setState(() {
      _documents = docs;
      _loading = false;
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
      _progress = const ImportProgress(0.05, 'Đang chuẩn bị...');
    });

    for (var i = 0; i < paths.length; i++) {
      if (token.isCancelled) break;
      try {
        final res = await _importService.importFile(
          sourcePath: paths[i],
          cancelToken: token,
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _progress = ImportProgress(
                p.progress,
                paths.length > 1
                    ? '[${i + 1}/${paths.length}] ${p.label}'
                    : p.label,
              );
            });
          },
        );
        if (res.document.id != null) {
          _selected.add(res.document.id!);
          widget.onSelectionChanged({..._selected});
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

    await _load();
    widget.onDocumentsUpdated?.call();
    if (!mounted) return;
    setState(() {
      _isImporting = false;
      _cancelToken = null;
    });
  }

  Future<void> _handleDelete(ImportedDocument doc) async {
    if (doc.id != null) {
      _selected.remove(doc.id);
      widget.onSelectionChanged({..._selected});
    }
    await _importService.deleteDocument(doc);
    await _load();
    widget.onDocumentsUpdated?.call();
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

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      builder: (context, scrollCtrl) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: cs.outlineVariant.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              Row(
                children: [
                  Icon(Icons.folder_copy_rounded, size: 20, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _documents.isEmpty
                          ? 'Tài liệu'
                          : 'Tài liệu (${_selected.length}/${_documents.length})',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(M3ETokens.chipPillRadius),
                      ),
                    ),
                    onPressed: _isImporting ? null : _handleImport,
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Thêm file'),
                  ),
                ],
              ),
              if (_isImporting) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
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
                              _progress.label,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => _cancelToken?.cancel(),
                            child: const Text('Hủy'),
                          ),
                        ],
                      ),
                      LinearProgressIndicator(
                        value: _progress.progress.clamp(0.0, 1.0),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _documents.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.folder_open_rounded,
                                  size: 42,
                                  color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  'Chưa có tài liệu',
                                  style: TextStyle(fontWeight: FontWeight.w600),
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
                            controller: scrollCtrl,
                            itemCount: _documents.length,
                            itemBuilder: (context, i) {
                              final doc = _documents[i];
                              final id = doc.id ?? -1;
                              final isSelected = _selected.contains(id);
                              final unit = doc.fileType == 'xlsx'
                                  ? '${doc.pageCount} sheet'
                                  : '${doc.pageCount} trang';
                              return Container(
                                margin: const EdgeInsets.only(bottom: 8),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? cs.surfaceContainerHigh
                                      : cs.surfaceContainerLowest,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: ListTile(
                                  contentPadding: const EdgeInsets.only(
                                    left: 4,
                                    right: 6,
                                  ),
                                  leading: Checkbox(
                                    value: isSelected,
                                    onChanged: (v) {
                                      setState(() {
                                        if (v == true) {
                                          _selected.add(id);
                                        } else {
                                          _selected.remove(id);
                                        }
                                      });
                                      widget.onSelectionChanged({..._selected});
                                    },
                                  ),
                                  title: Row(
                                    children: [
                                      Icon(
                                        _iconForType(doc.fileType),
                                        size: 18,
                                        color: cs.primary,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          doc.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  subtitle: Padding(
                                    padding: const EdgeInsets.only(left: 26),
                                    child: Text(
                                      '${doc.fileType.toUpperCase()} · ${_formatSize(doc.fileSize)} · $unit',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  trailing: IconButton(
                                    tooltip: 'Xóa tài liệu',
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      size: 18,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    onPressed: () => _handleDelete(doc),
                                  ),
                                  onTap: () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => DocumentViewerScreen(
                                          document: doc,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        );
      },
    );
  }
}
