import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:xml/xml.dart';
import '../models/imported_document.dart';

enum DocxBlockType { heading1, heading2, heading3, paragraph, bullet, table }

class DocxBlock {
  final DocxBlockType type;
  final String text;
  final List<List<String>> rows;

  const DocxBlock({
    required this.type,
    this.text = '',
    this.rows = const [],
  });
}

class ParsedDocx {
  final List<DocxBlock> blocks;
  final List<DocumentChunk> chunks;
  final int sectionCount;

  const ParsedDocx({
    required this.blocks,
    required this.chunks,
    required this.sectionCount,
  });
}

class XlsxSheet {
  final String name;
  final List<List<String>> rows;
  final int columnCount;

  const XlsxSheet({
    required this.name,
    required this.rows,
    required this.columnCount,
  });
}

class ParsedXlsx {
  final List<XlsxSheet> sheets;
  final List<DocumentChunk> chunks;
  final int totalRows;

  const ParsedXlsx({
    required this.sheets,
    required this.chunks,
    required this.totalRows,
  });
}

class ParsedDocumentResult {
  final List<DocumentChunk> chunks;
  final int pageCount;
  final String? warningMessage;

  const ParsedDocumentResult({
    required this.chunks,
    required this.pageCount,
    this.warningMessage,
  });
}

/// Token allowing callers to cancel a long-running document parse cleanly.
class ImportCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// High-performance, Isolate-backed document parser for PDF, DOCX, XLSX, MD, TXT.
/// Keeps the Flutter UI thread at 60fps even on large multi-thousand-row files.
class DocumentParserService {
  static const int _targetChunkChars = 560;

  /// Parses a DOCX file in a background Isolate.
  static Future<ParsedDocx> parseDocxFile(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    return compute(parseDocxBytes, bytes);
  }

  /// Pure Dart DOCX parser (ZIP + WordprocessingML XML). Isolate-safe.
  static ParsedDocx parseDocxBytes(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? docXmlFile;
    for (final f in archive.files) {
      if (f.name == 'word/document.xml') {
        docXmlFile = f;
        break;
      }
    }
    if (docXmlFile == null) {
      throw const FormatException('File .docx không hợp lệ (thiếu word/document.xml).');
    }

    final xmlStr = utf8.decode(docXmlFile.content as List<int>, allowMalformed: true);
    final document = XmlDocument.parse(xmlStr);
    final body = document.findAllElements('body').firstOrNull ??
        document.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'body')
            .firstOrNull;
    if (body == null) {
      return const ParsedDocx(blocks: [], chunks: [], sectionCount: 0);
    }

    final blocks = <DocxBlock>[];
    for (final child in body.children.whereType<XmlElement>()) {
      final local = child.name.local;
      if (local == 'p') {
        final text = _extractParagraphText(child).trim();
        if (text.isEmpty) continue;
        final type = _detectParagraphType(child);
        blocks.add(DocxBlock(type: type, text: text));
      } else if (local == 'tbl') {
        final rows = _extractTableRows(child);
        if (rows.isNotEmpty) {
          blocks.add(DocxBlock(type: DocxBlockType.table, rows: rows));
        }
      }
    }

    // Chunk blocks while preserving current heading context for accurate citations
    final chunks = <DocumentChunk>[];
    var currentHeading = '';
    var sectionIndex = 1;
    final buffer = StringBuffer();

    void flushChunk() {
      final content = buffer.toString().trim();
      if (content.isEmpty) return;
      chunks.add(
        DocumentChunk(
          docId: 0,
          pageOrSheet: currentHeading.isNotEmpty
              ? 'Mục $sectionIndex: ${_truncate(currentHeading, 36)}'
              : 'Phần $sectionIndex',
          heading: currentHeading.isEmpty ? null : currentHeading,
          content: content,
          chunkIndex: chunks.length,
        ),
      );
      buffer.clear();
    }

    for (final block in blocks) {
      if (block.type == DocxBlockType.heading1 ||
          block.type == DocxBlockType.heading2 ||
          block.type == DocxBlockType.heading3) {
        if (buffer.isNotEmpty) {
          flushChunk();
          sectionIndex++;
        }
        currentHeading = block.text;
        buffer.writeln(block.text);
        continue;
      }

      final blockText = block.type == DocxBlockType.table
          ? block.rows.map((r) => r.join(' | ')).join('\n')
          : (block.type == DocxBlockType.bullet ? '• ${block.text}' : block.text);

      if (buffer.length > 0 && buffer.length + blockText.length + 2 > _targetChunkChars) {
        flushChunk();
      }
      if (blockText.length > _targetChunkChars) {
        var start = 0;
        while (start < blockText.length) {
          final end = min(start + _targetChunkChars, blockText.length);
          buffer.write(blockText.substring(start, end));
          flushChunk();
          start = end - 60;
          if (start <= 0 || end >= blockText.length) break;
        }
      } else {
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(blockText);
      }
    }
    flushChunk();

    return ParsedDocx(
      blocks: blocks,
      chunks: chunks,
      sectionCount: max(1, sectionIndex),
    );
  }

  /// Parses an XLSX file in a background Isolate.
  static Future<ParsedXlsx> parseXlsxFile(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    return compute(parseXlsxBytes, bytes);
  }

  /// Pure Dart XLSX parser (ZIP + SpreadsheetML XML). Isolate-safe.
  static ParsedXlsx parseXlsxBytes(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final filesByName = <String, ArchiveFile>{
      for (final f in archive.files) f.name: f,
    };

    // 1. Read shared strings table if present
    final sharedStrings = <String>[];
    final sstFile = filesByName['xl/sharedStrings.xml'];
    if (sstFile != null) {
      final sstXml = XmlDocument.parse(
        utf8.decode(sstFile.content as List<int>, allowMalformed: true),
      );
      for (final si in sstXml.descendants.whereType<XmlElement>().where((e) => e.name.local == 'si')) {
        final sb = StringBuffer();
        for (final t in si.descendants.whereType<XmlElement>().where((e) => e.name.local == 't')) {
          sb.write(t.innerText);
        }
        sharedStrings.add(sb.toString());
      }
    }

    // 2. Discover sheet names & paths via workbook.xml + workbook.xml.rels
    final sheetSpecs = <({String name, String path})>[];
    final wbFile = filesByName['xl/workbook.xml'];
    final relsFile = filesByName['xl/_rels/workbook.xml.rels'];
    final relTargets = <String, String>{};

    if (relsFile != null) {
      final relsXml = XmlDocument.parse(
        utf8.decode(relsFile.content as List<int>, allowMalformed: true),
      );
      for (final rel in relsXml.descendants.whereType<XmlElement>().where((e) => e.name.local == 'Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          final normalized = target.startsWith('/')
              ? target.substring(1)
              : (target.startsWith('xl/') ? target : 'xl/$target');
          relTargets[id] = normalized;
        }
      }
    }

    if (wbFile != null) {
      final wbXml = XmlDocument.parse(
        utf8.decode(wbFile.content as List<int>, allowMalformed: true),
      );
      var idx = 1;
      for (final sheetEl in wbXml.descendants.whereType<XmlElement>().where((e) => e.name.local == 'sheet')) {
        final name = sheetEl.getAttribute('name') ?? 'Sheet $idx';
        final rId = sheetEl.getAttribute('r:id') ??
            sheetEl.attributes
                .where((a) => a.name.local == 'id')
                .map((a) => a.value)
                .firstOrNull;
        final path = (rId != null ? relTargets[rId] : null) ?? 'xl/worksheets/sheet$idx.xml';
        sheetSpecs.add((name: name, path: path));
        idx++;
      }
    }

    // Fallback if workbook.xml wasn't standard
    if (sheetSpecs.isEmpty) {
      final wsFiles = filesByName.keys
          .where((k) => k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (var i = 0; i < wsFiles.length; i++) {
        sheetSpecs.add((name: 'Sheet ${i + 1}', path: wsFiles[i]));
      }
    }

    if (sheetSpecs.isEmpty) {
      throw const FormatException('File .xlsx không hợp lệ (không tìm thấy sheet nào).');
    }

    final sheets = <XlsxSheet>[];
    final chunks = <DocumentChunk>[];
    var totalRows = 0;

    for (final spec in sheetSpecs) {
      final wsFile = filesByName[spec.path];
      if (wsFile == null) continue;

      final wsXml = XmlDocument.parse(
        utf8.decode(wsFile.content as List<int>, allowMalformed: true),
      );

      final parsedRows = <List<String>>[];
      var maxCols = 0;

      for (final rowEl in wsXml.descendants.whereType<XmlElement>().where((e) => e.name.local == 'row')) {
        final cellsMap = <int, String>{};
        var rowMaxCol = -1;
        var sequentialCol = 0;

        for (final cEl in rowEl.children.whereType<XmlElement>().where((e) => e.name.local == 'c')) {
          final ref = cEl.getAttribute('r');
          final colIdx = ref != null ? _columnIndexFromRef(ref) : sequentialCol;
          sequentialCol = colIdx + 1;
          final cellType = cEl.getAttribute('t');
          final value = _extractCellValue(cEl, cellType, sharedStrings);
          if (value.isNotEmpty) {
            cellsMap[colIdx] = value;
            if (colIdx > rowMaxCol) rowMaxCol = colIdx;
          }
        }

        if (rowMaxCol < 0) continue;
        final row = List<String>.generate(
          rowMaxCol + 1,
          (i) => cellsMap[i] ?? '',
        );
        parsedRows.add(row);
        if (row.length > maxCols) maxCols = row.length;
      }

      // Normalize row lengths for clean table rendering
      final normalizedRows = parsedRows
          .map((r) => r.length == maxCols
              ? r
              : [...r, ...List<String>.filled(maxCols - r.length, '')])
          .toList();

      totalRows += normalizedRows.length;
      sheets.add(
        XlsxSheet(
          name: spec.name,
          rows: normalizedRows,
          columnCount: maxCols,
        ),
      );

      // Build RAG chunks per sheet (preserving header row context on every chunk)
      if (normalizedRows.isEmpty) continue;
      final headerLine = normalizedRows.first.where((c) => c.isNotEmpty).join(' | ');
      final buf = StringBuffer();
      var startRowNum = 1;

      void flushSheetChunk(int endRowNum) {
        final text = buf.toString().trim();
        if (text.isEmpty) return;
        chunks.add(
          DocumentChunk(
            docId: 0,
            pageOrSheet: 'Sheet: ${spec.name} (dòng $startRowNum–$endRowNum)',
            heading: spec.name,
            content: text,
            chunkIndex: chunks.length,
          ),
        );
        buf.clear();
      }

      for (var rIdx = 0; rIdx < normalizedRows.length; rIdx++) {
        final line = normalizedRows[rIdx]
            .map((c) => c.replaceAll('\n', ' ').trim())
            .join(' | ')
            .trim();
        if (line.isEmpty) continue;

        if (buf.isEmpty && rIdx > 0 && headerLine.isNotEmpty) {
          buf.writeln('Cột: $headerLine');
          startRowNum = rIdx + 1;
        }
        if (buf.length + line.length + 2 > _targetChunkChars && buf.isNotEmpty) {
          flushSheetChunk(rIdx);
          if (headerLine.isNotEmpty) {
            buf.writeln('Cột: $headerLine');
          }
          startRowNum = rIdx + 1;
        }
        buf.writeln(line);
      }
      flushSheetChunk(normalizedRows.length);
    }

    return ParsedXlsx(
      sheets: sheets,
      chunks: chunks,
      totalRows: totalRows,
    );
  }

  /// Parses plain text or Markdown file in a background Isolate.
  static Future<ParsedDocumentResult> parsePlainTextFile(String filePath) async {
    final text = await File(filePath).readAsString();
    return compute(parsePlainText, text);
  }

  static ParsedDocumentResult parsePlainText(String text) {
    final normalized = text.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) {
      return const ParsedDocumentResult(
        chunks: [],
        pageCount: 1,
        warningMessage: 'Tài liệu trống.',
      );
    }

    final chunks = <DocumentChunk>[];
    final lines = normalized.split('\n');
    var currentHeading = '';
    var section = 1;
    final buf = StringBuffer();

    void flush() {
      final c = buf.toString().trim();
      if (c.isEmpty) return;
      chunks.add(
        DocumentChunk(
          docId: 0,
          pageOrSheet: currentHeading.isNotEmpty
              ? 'Mục $section: ${_truncate(currentHeading, 36)}'
              : 'Phần $section',
          heading: currentHeading.isEmpty ? null : currentHeading,
          content: c,
          chunkIndex: chunks.length,
        ),
      );
      buf.clear();
    }

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('#')) {
        if (buf.isNotEmpty) {
          flush();
          section++;
        }
        currentHeading = trimmed.replaceFirst(RegExp(r'^#+\s*'), '');
        buf.writeln(currentHeading);
        continue;
      }
      if (buf.length > 0 && buf.length + line.length + 1 > _targetChunkChars) {
        flush();
      }
      if (buf.isNotEmpty) buf.writeln();
      buf.write(line);
    }
    flush();

    return ParsedDocumentResult(
      chunks: chunks,
      pageCount: max(1, section),
    );
  }

  /// Extracts text page-by-page from a PDF using PDFium (`pdfrx`) with progress & cancellation.
  static Future<ParsedDocumentResult> parsePdfFile(
    String filePath, {
    void Function(int currentPage, int totalPages)? onPageProgress,
    ImportCancellationToken? cancelToken,
  }) async {
    PdfDocument? doc;
    try {
      doc = await PdfDocument.openFile(filePath);
      final totalPages = doc.pages.length;
      if (totalPages == 0) {
        return const ParsedDocumentResult(
          chunks: [],
          pageCount: 0,
          warningMessage: 'File PDF không có trang nào.',
        );
      }

      final chunks = <DocumentChunk>[];
      for (var i = 0; i < totalPages; i++) {
        if (cancelToken?.isCancelled ?? false) {
          throw const CancelledImportException();
        }
        onPageProgress?.call(i + 1, totalPages);

        final page = doc.pages[i];
        final pageText = await page.loadText();
        final cleaned = pageText.fullText
            .replaceAll('\r\n', '\n')
            .replaceAll(RegExp(r'\n{3,}'), '\n\n')
            .trim();

        if (cleaned.isEmpty) continue;

        // Split long pages into focused RAG chunks while keeping exact page citation
        if (cleaned.length <= _targetChunkChars) {
          chunks.add(
            DocumentChunk(
              docId: 0,
              pageOrSheet: 'Trang ${i + 1}',
              content: cleaned,
              chunkIndex: chunks.length,
            ),
          );
        } else {
          var start = 0;
          while (start < cleaned.length) {
            final end = min(start + _targetChunkChars, cleaned.length);
            final part = cleaned.substring(start, end).trim();
            if (part.isNotEmpty) {
              chunks.add(
                DocumentChunk(
                  docId: 0,
                  pageOrSheet: 'Trang ${i + 1}',
                  content: part,
                  chunkIndex: chunks.length,
                ),
              );
            }
            start = end - 60;
            if (start <= 0 || end >= cleaned.length) break;
          }
        }
      }

      final warning = chunks.isEmpty
          ? 'PDF không có lớp văn bản (có thể là file scan ảnh). Vẫn có thể mở xem trực tiếp.'
          : null;

      return ParsedDocumentResult(
        chunks: chunks,
        pageCount: totalPages,
        warningMessage: warning,
      );
    } finally {
      await doc?.dispose();
    }
  }

  // === Internal XML Helpers ===

  static String _extractParagraphText(XmlElement pEl) {
    final sb = StringBuffer();
    for (final node in pEl.descendants.whereType<XmlElement>()) {
      switch (node.name.local) {
        case 't':
          sb.write(node.innerText);
        case 'tab':
          sb.write('\t');
        case 'br':
          sb.write('\n');
      }
    }
    return sb.toString();
  }

  static DocxBlockType _detectParagraphType(XmlElement pEl) {
    final pPr = pEl.children
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'pPr')
        .firstOrNull;
    if (pPr == null) return DocxBlockType.paragraph;

    final pStyle = pPr.children
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'pStyle')
        .firstOrNull;
    final styleVal = (pStyle?.getAttribute('w:val') ??
            pStyle?.attributes
                .where((a) => a.name.local == 'val')
                .map((a) => a.value)
                .firstOrNull ??
            '')
        .toLowerCase();

    if (styleVal.contains('heading1') || styleVal == 'title' || styleVal == '1') {
      return DocxBlockType.heading1;
    }
    if (styleVal.contains('heading2') || styleVal == 'subtitle' || styleVal == '2') {
      return DocxBlockType.heading2;
    }
    if (styleVal.contains('heading3') || styleVal == '3') {
      return DocxBlockType.heading3;
    }

    final hasNumPr = pPr.children
        .whereType<XmlElement>()
        .any((e) => e.name.local == 'numPr');
    if (hasNumPr || styleVal.contains('list')) {
      return DocxBlockType.bullet;
    }

    return DocxBlockType.paragraph;
  }

  static List<List<String>> _extractTableRows(XmlElement tblEl) {
    final rows = <List<String>>[];
    for (final tr in tblEl.children.whereType<XmlElement>().where((e) => e.name.local == 'tr')) {
      final row = <String>[];
      for (final tc in tr.children.whereType<XmlElement>().where((e) => e.name.local == 'tc')) {
        final cellText = tc.children
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'p')
            .map((p) => _extractParagraphText(p).trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
        row.add(cellText);
      }
      if (row.any((c) => c.isNotEmpty)) {
        rows.add(row);
      }
    }
    return rows;
  }

  static int _columnIndexFromRef(String ref) {
    var col = 0;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return max(0, col - 1);
  }

  static String _extractCellValue(
    XmlElement cEl,
    String? cellType,
    List<String> sharedStrings,
  ) {
    if (cellType == 'inlineStr') {
      final sb = StringBuffer();
      for (final t in cEl.descendants.whereType<XmlElement>().where((e) => e.name.local == 't')) {
        sb.write(t.innerText);
      }
      return sb.toString().trim();
    }

    final vEl = cEl.children
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'v')
        .firstOrNull;
    final raw = vEl?.innerText.trim() ?? '';
    if (raw.isEmpty) return '';

    if (cellType == 's') {
      final idx = int.tryParse(raw);
      if (idx != null && idx >= 0 && idx < sharedStrings.length) {
        return sharedStrings[idx].trim();
      }
      return '';
    }
    if (cellType == 'b') {
      return raw == '1' ? 'TRUE' : 'FALSE';
    }
    return raw;
  }

  static String _truncate(String s, int maxLen) {
    final t = s.trim();
    if (t.length <= maxLen) return t;
    return '${t.substring(0, maxLen).trimRight()}…';
  }
}

class CancelledImportException implements Exception {
  const CancelledImportException();
  @override
  String toString() => 'Đã hủy quá trình import tài liệu.';
}
