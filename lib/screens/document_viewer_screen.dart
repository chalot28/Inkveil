import 'dart:io';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import '../models/imported_document.dart';
import '../services/ai_service.dart';
import '../services/document_parser_service.dart';
import '../services/local_database_service.dart';

/// Read-only, high-performance viewer for PDF, DOCX, XLSX, TXT, and MD files.
/// Uses PDFium lazy rendering for PDF, background Isolate parsing + ListView.builder
/// for DOCX, and virtualized row rendering with sticky headers for XLSX.
class DocumentViewerScreen extends StatefulWidget {
  final ImportedDocument document;
  final int? initialPage; // 1-indexed for PDF
  final String? initialSheetName; // For XLSX citations

  const DocumentViewerScreen({
    super.key,
    required this.document,
    this.initialPage,
    this.initialSheetName,
  });

  @override
  State<DocumentViewerScreen> createState() => _DocumentViewerScreenState();
}

class _DocumentViewerScreenState extends State<DocumentViewerScreen> {
  final PdfViewerController _pdfController = PdfViewerController();
  final TextEditingController _sheetFilterController = TextEditingController();
  final ScrollController _xlsxHorizontalController = ScrollController();

  bool _loading = true;
  String? _error;
  ParsedDocx? _docx;
  ParsedXlsx? _xlsx;
  String? _plainText;
  int _selectedSheetIndex = 0;
  String _sheetFilter = '';
  int _currentPdfPage = 1;

  @override
  void initState() {
    super.initState();
    _currentPdfPage = widget.initialPage ?? 1;
    _loadDocument();
  }

  @override
  void dispose() {
    _sheetFilterController.dispose();
    _xlsxHorizontalController.dispose();
    super.dispose();
  }

  Future<void> _loadDocument() async {
    final file = File(widget.document.filePath);
    if (!await file.exists()) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Không tìm thấy tệp cục bộ tại: ${widget.document.filePath}';
      });
      return;
    }

    final ext = widget.document.fileType.toLowerCase();
    if (ext == 'pdf') {
      if (!mounted) return;
      setState(() => _loading = false);
      return;
    }

    try {
      if (ext == 'docx') {
        final parsed = await DocumentParserService.parseDocxFile(file.path);
        if (!mounted) return;
        setState(() {
          _docx = parsed;
          _loading = false;
        });
      } else if (ext == 'xlsx') {
        final parsed = await DocumentParserService.parseXlsxFile(file.path);
        var initialIdx = 0;
        if (widget.initialSheetName != null && parsed.sheets.isNotEmpty) {
          final found = parsed.sheets.indexWhere(
            (s) => s.name.toLowerCase() == widget.initialSheetName!.toLowerCase(),
          );
          if (found >= 0) initialIdx = found;
        }
        if (!mounted) return;
        setState(() {
          _xlsx = parsed;
          _selectedSheetIndex = initialIdx;
          _loading = false;
        });
      } else {
        final content = await file.readAsString();
        if (!mounted) return;
        setState(() {
          _plainText = content;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Không thể đọc tệp: $e';
      });
    }
  }

  void _openAskAiSheet() {
    final queryCtrl = TextEditingController();
    String? aiAnswer;
    bool asking = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            Future<void> submit() async {
              final q = queryCtrl.text.trim();
              if (q.isEmpty || asking) return;
              setSheetState(() {
                asking = true;
                aiAnswer = null;
              });
              try {
                final chunks = widget.document.id != null
                    ? await LocalDatabaseService().getDocumentChunks(widget.document.id!)
                    : <DocumentChunk>[];
                final contextText = chunks
                    .take(12)
                    .map((c) => '### [${widget.document.title} · ${c.pageOrSheet}]\n${c.content}')
                    .join('\n\n');

                if (contextText.trim().isEmpty) {
                  if (!ctx.mounted) return;
                  setSheetState(() {
                    aiAnswer = 'Tài liệu này không có lớp văn bản để AI trích xuất.';
                    asking = false;
                  });
                  return;
                }

                final prompt =
                    'Dựa CHỈ vào nội dung tài liệu "${widget.document.title}" dưới đây để trả lời ngắn gọn, chính xác và trích dẫn [Trang/Sheet]:\n\n'
                    '$contextText\n\nCâu hỏi: $q';
                final reply = await AiService().sendMessage(prompt, mode: AiMode.chat);
                if (!ctx.mounted) return;
                setSheetState(() {
                  aiAnswer = reply;
                  asking = false;
                });
              } catch (e) {
                if (!ctx.mounted) return;
                setSheetState(() {
                  aiAnswer = 'Lỗi AI: $e';
                  asking = false;
                });
              }
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hỏi AI về "${widget.document.title}"',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: queryCtrl,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => submit(),
                          decoration: InputDecoration(
                            hintText: 'Tóm tắt, tìm số liệu hoặc hỏi nội dung...',
                            filled: true,
                            fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: asking ? null : submit,
                        icon: asking
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.auto_awesome, size: 16),
                        label: const Text('Hỏi'),
                      ),
                    ],
                  ),
                  if (aiAnswer != null) ...[
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: SingleChildScrollView(
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: SelectableText(
                            aiAnswer!,
                            style: const TextStyle(fontSize: 14.5, height: 1.55),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    ).whenComplete(queryCtrl.dispose);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ext = widget.document.fileType.toUpperCase();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.document.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            Text(
              ext == 'PDF'
                  ? 'Chỉ đọc · PDF · Trang $_currentPdfPage/${widget.document.pageCount > 0 ? widget.document.pageCount : "?"}'
                  : 'Chỉ đọc · $ext',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton.tonalIcon(
              onPressed: _openAskAiSheet,
              icon: const Icon(Icons.auto_awesome, size: 16),
              label: const Text('Hỏi AI'),
            ),
          ),
        ],
      ),
      body: _buildBody(cs),
    );
  }

  Widget _buildBody(ColorScheme cs) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Đang mở tài liệu...'),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 42, color: cs.error),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
            ],
          ),
        ),
      );
    }

    switch (widget.document.fileType.toLowerCase()) {
      case 'pdf':
        return _buildPdfView(cs);
      case 'docx':
        return _buildDocxView(cs);
      case 'xlsx':
        return _buildXlsxView(cs);
      default:
        return _buildPlainTextView(cs);
    }
  }

  Widget _buildPdfView(ColorScheme cs) {
    return PdfViewer.file(
      widget.document.filePath,
      controller: _pdfController,
      initialPageNumber: widget.initialPage ?? 1,
      params: PdfViewerParams(
        backgroundColor: cs.surface,
        enableTextSelection: true,
        onPageChanged: (pageNumber) {
          if (pageNumber != null && mounted && pageNumber != _currentPdfPage) {
            setState(() => _currentPdfPage = pageNumber);
          }
        },
      ),
    );
  }

  Widget _buildDocxView(ColorScheme cs) {
    final blocks = _docx?.blocks ?? const [];
    if (blocks.isEmpty) {
      return const Center(child: Text('Tài liệu Word không có nội dung văn bản.'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final sidePad =
            ((constraints.maxWidth - 760) / 2).clamp(20.0, double.infinity);
        return SelectionArea(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(sidePad, 20, sidePad, 48),
            itemCount: blocks.length,
            itemBuilder: (context, index) {
              final block = blocks[index];
              switch (block.type) {
                case DocxBlockType.heading1:
                  return Padding(
                    padding: const EdgeInsets.only(top: 18, bottom: 8),
                    child: Text(
                      block.text,
                      style: TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                        color: cs.onSurface,
                      ),
                    ),
                  );
                case DocxBlockType.heading2:
                  return Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 6),
                    child: Text(
                      block.text,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                        color: cs.onSurface,
                      ),
                    ),
                  );
                case DocxBlockType.heading3:
                  return Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 4),
                    child: Text(
                      block.text,
                      style: TextStyle(
                        fontSize: 17.5,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                        color: cs.onSurface,
                      ),
                    ),
                  );
                case DocxBlockType.bullet:
                  return Padding(
                    padding: const EdgeInsets.only(left: 12, top: 3, bottom: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '•  ',
                          style: TextStyle(
                            fontSize: 15.5,
                            height: 1.6,
                            color: cs.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            block.text,
                            style: TextStyle(
                              fontSize: 15.5,
                              height: 1.6,
                              color: cs.onSurface.withValues(alpha: 0.92),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                case DocxBlockType.paragraph:
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      block.text,
                      style: TextStyle(
                        fontSize: 15.5,
                        height: 1.62,
                        color: cs.onSurface.withValues(alpha: 0.92),
                      ),
                    ),
                  );
                case DocxBlockType.table:
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.5),
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: DataTable(
                          headingRowColor: WidgetStatePropertyAll(
                            cs.surfaceContainerHigh,
                          ),
                          columns: List<DataColumn>.generate(
                            block.rows.first.length,
                            (i) => DataColumn(
                              label: Text(
                                block.rows.first[i],
                                style: const TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                          rows: block.rows.skip(1).map((r) {
                            final colCount = block.rows.first.length;
                            return DataRow(
                              cells: List<DataCell>.generate(
                                colCount,
                                (i) => DataCell(
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 260),
                                    child: Text(i < r.length ? r[i] : ''),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  );
              }
            },
          ),
        );
      },
    );
  }

  Widget _buildXlsxView(ColorScheme cs) {
    final sheets = _xlsx?.sheets ?? const [];
    if (sheets.isEmpty) {
      return const Center(child: Text('File Excel không có dữ liệu.'));
    }

    final activeSheet = sheets[_selectedSheetIndex.clamp(0, sheets.length - 1)];
    final allRows = activeSheet.rows;
    final headerRow = allRows.isNotEmpty ? allRows.first : const <String>[];
    final bodyRows = allRows.length > 1 ? allRows.sublist(1) : const <List<String>>[];

    final filterLower = _sheetFilter.trim().toLowerCase();
    final filteredRows = filterLower.isEmpty
        ? bodyRows
        : bodyRows
            .where((r) => r.any((c) => c.toLowerCase().contains(filterLower)))
            .toList();

    final colCount = activeSheet.columnCount;
    const rowNumWidth = 52.0;
    const cellWidth = 150.0;
    final totalTableWidth = rowNumWidth + colCount * cellWidth;

    return Column(
      children: [
        // Sheet selector tabs + quick in-sheet search
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            border: Border(
              bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.3)),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: List<Widget>.generate(sheets.length, (i) {
                      final selected = i == _selectedSheetIndex;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(sheets[i].name),
                          selected: selected,
                          onSelected: (_) {
                            setState(() => _selectedSheetIndex = i);
                          },
                        ),
                      );
                    }),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 210,
                height: 36,
                child: TextField(
                  controller: _sheetFilterController,
                  onChanged: (v) => setState(() => _sheetFilter = v),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Lọc ${filteredRows.length} dòng...',
                    prefixIcon: const Icon(Icons.search, size: 16),
                    filled: true,
                    fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Virtualized table body (horizontal scroll + lazy vertical ListView.builder)
        Expanded(
          child: Scrollbar(
            controller: _xlsxHorizontalController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _xlsxHorizontalController,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: totalTableWidth,
                child: Column(
                  children: [
                    // Sticky Header Row
                    Container(
                      height: 40,
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        border: Border(
                          bottom: BorderSide(
                            color: cs.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: rowNumWidth,
                            child: Center(
                              child: Text(
                                '#',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          for (var c = 0; c < colCount; c++)
                            Container(
                              width: cellWidth,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              alignment: Alignment.centerLeft,
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    color: cs.outlineVariant.withValues(alpha: 0.25),
                                  ),
                                ),
                              ),
                              child: Text(
                                c < headerRow.length ? headerRow[c] : '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    // Virtualized Rows (60fps even on 5,000+ rows)
                    Expanded(
                      child: ListView.builder(
                        itemCount: filteredRows.length,
                        itemExtent: 38,
                        itemBuilder: (context, rowIdx) {
                          final row = filteredRows[rowIdx];
                          final isEven = rowIdx.isEven;
                          return Container(
                            decoration: BoxDecoration(
                              color: isEven
                                  ? Colors.transparent
                                  : cs.surfaceContainerLowest.withValues(alpha: 0.5),
                              border: Border(
                                bottom: BorderSide(
                                  color: cs.outlineVariant.withValues(alpha: 0.2),
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: rowNumWidth,
                                  child: Center(
                                    child: Text(
                                      '${rowIdx + 2}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                                for (var c = 0; c < colCount; c++)
                                  Container(
                                    width: cellWidth,
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    alignment: Alignment.centerLeft,
                                    decoration: BoxDecoration(
                                      border: Border(
                                        left: BorderSide(
                                          color: cs.outlineVariant.withValues(alpha: 0.2),
                                        ),
                                      ),
                                    ),
                                    child: SelectableText(
                                      c < row.length ? row[c] : '',
                                      maxLines: 1,
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPlainTextView(ColorScheme cs) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final sidePad =
            ((constraints.maxWidth - 760) / 2).clamp(20.0, double.infinity);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(sidePad, 20, sidePad, 48),
          child: SelectableText(
            _plainText ?? '',
            style: TextStyle(
              fontSize: 15.5,
              height: 1.62,
              color: cs.onSurface.withValues(alpha: 0.92),
            ),
          ),
        );
      },
    );
  }
}
