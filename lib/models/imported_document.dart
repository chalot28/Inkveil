import 'dart:typed_data';

/// Represents a locally imported document (PDF, DOCX, XLSX, TXT, MD)
/// stored and indexed privately for NotebookLM-style Q&A and read-only viewing.
class ImportedDocument {
  final int? id;
  final String title;
  final String filePath;
  final String fileType; // 'pdf', 'docx', 'xlsx', 'txt', 'md'
  final int fileSize;
  final String sha256;
  final int pageCount;
  final String status; // 'processing', 'ready', 'error'
  final String? errorMessage;
  final DateTime createdAt;
  final String? userId;

  const ImportedDocument({
    this.id,
    required this.title,
    required this.filePath,
    required this.fileType,
    required this.fileSize,
    required this.sha256,
    this.pageCount = 0,
    this.status = 'ready',
    this.errorMessage,
    required this.createdAt,
    this.userId,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'title': title,
        'file_path': filePath,
        'file_type': fileType,
        'file_size': fileSize,
        'sha256': sha256,
        'page_count': pageCount,
        'status': status,
        'error_message': errorMessage,
        'created_at': createdAt.toIso8601String(),
        'user_id': userId,
      };

  factory ImportedDocument.fromMap(Map<String, dynamic> map) {
    return ImportedDocument(
      id: map['id'] as int?,
      title: (map['title'] ?? '').toString(),
      filePath: (map['file_path'] ?? '').toString(),
      fileType: (map['file_type'] ?? 'txt').toString(),
      fileSize: (map['file_size'] as num?)?.toInt() ?? 0,
      sha256: (map['sha256'] ?? '').toString(),
      pageCount: (map['page_count'] as num?)?.toInt() ?? 0,
      status: (map['status'] ?? 'ready').toString(),
      errorMessage: map['error_message']?.toString(),
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now(),
      userId: map['user_id']?.toString(),
    );
  }
}

/// A single extracted text chunk from an [ImportedDocument] with page/sheet citation.
class DocumentChunk {
  final int? id;
  final int docId;
  final String pageOrSheet; // e.g., "Trang 3" or "Sheet: DoanhThu"
  final String? heading;
  final String content;
  final int chunkIndex;

  const DocumentChunk({
    this.id,
    required this.docId,
    required this.pageOrSheet,
    this.heading,
    required this.content,
    required this.chunkIndex,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'doc_id': docId,
        'page_or_sheet': pageOrSheet,
        'heading': heading,
        'content': content,
        'chunk_index': chunkIndex,
      };

  factory DocumentChunk.fromMap(Map<String, dynamic> map) {
    return DocumentChunk(
      id: map['id'] as int?,
      docId: (map['doc_id'] as num).toInt(),
      pageOrSheet: (map['page_or_sheet'] ?? '').toString(),
      heading: map['heading']?.toString(),
      content: (map['content'] ?? '').toString(),
      chunkIndex: (map['chunk_index'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Cached embedding vector stored in SQLite as a compact binary Float32 BLOB.
class ChunkEmbeddingRecord {
  final String sourceType; // 'note' or 'doc'
  final int sourceId;
  final int chunkIndex;
  final String contentHash;
  final Float32List vector;
  final String model;
  final DateTime updatedAt;

  const ChunkEmbeddingRecord({
    required this.sourceType,
    required this.sourceId,
    required this.chunkIndex,
    required this.contentHash,
    required this.vector,
    required this.model,
    required this.updatedAt,
  });

  String get key => '$sourceType:$sourceId:$chunkIndex';
}

/// Deterministic verbatim citation extracted directly from a local document chunk
/// (never hallucinated by the LLM) for hover-preview & jump-to-source in chat.
class CitedDocumentChunk {
  final int docId;
  final String title;
  final String filePath;
  final String fileType;
  final String pageOrSheet;
  final int chunkIndex;
  final String exactExcerpt;

  const CitedDocumentChunk({
    required this.docId,
    required this.title,
    required this.filePath,
    required this.fileType,
    required this.pageOrSheet,
    required this.chunkIndex,
    required this.exactExcerpt,
  });

  String get label => '$title · $pageOrSheet';

  String get uniqueKey => '$docId:$chunkIndex';
}
