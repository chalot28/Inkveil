import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/imported_document.dart';
import 'document_parser_service.dart';
import 'local_database_service.dart';

class ImportProgress {
  final double progress; // 0.0 -> 1.0
  final String label;

  const ImportProgress(this.progress, this.label);
}

class DocumentImportResult {
  final ImportedDocument document;
  final bool wasDuplicate;
  final int chunkCount;
  final String? warningMessage;

  const DocumentImportResult({
    required this.document,
    required this.wasDuplicate,
    required this.chunkCount,
    this.warningMessage,
  });
}

String _computeFileSha256InIsolate(String filePath) {
  final bytes = File(filePath).readAsBytesSync();
  return sha256.convert(bytes).toString();
}

/// Manages NotebookLM-local document importing:
/// - Copies file into private app storage
/// - Deduplicates by SHA-256
/// - Parses & chunks in background Isolates with progress & cancellation
/// - Persists metadata + chunks transactionally in SQLite
class DocumentImportService {
  static final DocumentImportService _instance = DocumentImportService._internal();
  factory DocumentImportService() => _instance;
  DocumentImportService._internal();

  static const Set<String> supportedExtensions = {
    'pdf',
    'docx',
    'xlsx',
    'txt',
    'md',
    'csv',
    'json',
    'log',
  };

  final LocalDatabaseService _db = LocalDatabaseService();

  /// Opens native OS file picker and returns selected file paths.
  Future<List<String>> pickDocumentPaths() async {
    const typeGroup = XTypeGroup(
      label: 'Tài liệu (PDF, Word, Excel, TXT, MD, CSV)',
      extensions: ['pdf', 'docx', 'xlsx', 'txt', 'md', 'csv', 'json', 'log'],
    );
    final files = await openFiles(acceptedTypeGroups: [typeGroup]);
    return files.map((f) => f.path).where((path) => path.isNotEmpty).toList();
  }

  /// Imports a single document from [sourcePath] into local storage & SQLite index.
  Future<DocumentImportResult> importFile({
    required String sourcePath,
    String? displayName,
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancelToken,
    Directory? storageDirOverride,
  }) async {
    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Không tìm thấy file nguồn.', sourcePath);
    }

    final ext = p.extension(sourcePath).toLowerCase().replaceFirst('.', '');
    if (!supportedExtensions.contains(ext)) {
      throw FormatException(
        'Định dạng .$ext chưa được hỗ trợ. Hỗ trợ: PDF, DOCX, XLSX, TXT, MD.',
      );
    }

    onProgress?.call(const ImportProgress(0.08, 'Đang kiểm tra tệp...'));
    final fileSize = await sourceFile.length();
    final sha256Hex = await compute(_computeFileSha256InIsolate, sourcePath);

    if (cancelToken?.isCancelled ?? false) {
      throw const CancelledImportException();
    }

    // Deduplicate by SHA-256
    final existing = await _db.getImportedDocumentBySha256(sha256Hex);
    if (existing != null && await File(existing.filePath).exists()) {
      final existingChunks = await _db.getDocumentChunks(existing.id!);
      onProgress?.call(const ImportProgress(1.0, 'Tài liệu đã có sẵn trong kho'));
      return DocumentImportResult(
        document: existing,
        wasDuplicate: true,
        chunkCount: existingChunks.length,
      );
    }

    // Copy to private internal folder so moving/deleting original never breaks viewer
    onProgress?.call(const ImportProgress(0.18, 'Đang lưu bản sao cục bộ...'));
    final docsDir = storageDirOverride ?? await _getDocumentsStorageDir();
    await docsDir.create(recursive: true);
    final destPath = p.join(docsDir.path, '$sha256Hex.$ext');
    if (sourcePath != destPath) {
      await sourceFile.copy(destPath);
    }

    if (cancelToken?.isCancelled ?? false) {
      try {
        await File(destPath).delete();
      } catch (_) {}
      throw const CancelledImportException();
    }

    // Parse & chunk in background Isolate / PDFium
    onProgress?.call(ImportProgress(0.3, 'Đang trích xuất nội dung .$ext...'));
    ParsedDocumentResult parsed;
    try {
      switch (ext) {
        case 'pdf':
          parsed = await DocumentParserService.parsePdfFile(
            destPath,
            cancelToken: cancelToken,
            onPageProgress: (cur, total) {
              final ratio = total > 0 ? (cur / total) : 0.0;
              onProgress?.call(
                ImportProgress(
                  0.3 + ratio * 0.58,
                  'Đang đọc PDF trang $cur/$total...',
                ),
              );
            },
          );
        case 'docx':
          final docx = await DocumentParserService.parseDocxFile(destPath);
          parsed = ParsedDocumentResult(
            chunks: docx.chunks,
            pageCount: docx.sectionCount,
            warningMessage: docx.chunks.isEmpty ? 'File Word không có văn bản.' : null,
          );
        case 'xlsx':
          final xlsx = await DocumentParserService.parseXlsxFile(destPath);
          parsed = ParsedDocumentResult(
            chunks: xlsx.chunks,
            pageCount: xlsx.sheets.length,
            warningMessage: xlsx.chunks.isEmpty ? 'File Excel không có dữ liệu.' : null,
          );
        case 'txt':
        case 'md':
        case 'csv':
        case 'json':
        case 'log':
          parsed = await DocumentParserService.parsePlainTextFile(destPath);
        default:
          throw FormatException('Định dạng .$ext không được hỗ trợ.');
      }
    } catch (e) {
      // Clean up copied file on cancellation or fatal parse error
      try {
        await File(destPath).delete();
      } catch (_) {}
      rethrow;
    }

    if (cancelToken?.isCancelled ?? false) {
      try {
        await File(destPath).delete();
      } catch (_) {}
      throw const CancelledImportException();
    }

    onProgress?.call(const ImportProgress(0.92, 'Đang lưu chỉ mục tìm kiếm...'));
    final title = (displayName ?? p.basename(sourcePath)).trim();
    final doc = ImportedDocument(
      title: title.isEmpty ? 'Tài liệu.$ext' : title,
      filePath: destPath,
      fileType: ext,
      fileSize: fileSize,
      sha256: sha256Hex,
      pageCount: parsed.pageCount,
      status: 'ready',
      errorMessage: parsed.warningMessage,
      createdAt: DateTime.now(),
    );

    final docId = await _db.insertImportedDocument(doc, parsed.chunks);
    final savedDoc = ImportedDocument(
      id: docId,
      title: doc.title,
      filePath: doc.filePath,
      fileType: doc.fileType,
      fileSize: doc.fileSize,
      sha256: doc.sha256,
      pageCount: doc.pageCount,
      status: doc.status,
      errorMessage: doc.errorMessage,
      createdAt: doc.createdAt,
      userId: doc.userId,
    );

    onProgress?.call(const ImportProgress(1.0, 'Hoàn tất!'));
    return DocumentImportResult(
      document: savedDoc,
      wasDuplicate: false,
      chunkCount: parsed.chunks.length,
      warningMessage: parsed.warningMessage,
    );
  }

  Future<List<ImportedDocument>> getAllDocuments() =>
      _db.getAllImportedDocuments();

  Future<void> deleteDocument(ImportedDocument doc) async {
    if (doc.id != null) {
      await _db.deleteImportedDocument(doc.id!);
    }
    try {
      final f = File(doc.filePath);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }

  Future<Directory> _getDocumentsStorageDir() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'imported_docs'));
  }
}
