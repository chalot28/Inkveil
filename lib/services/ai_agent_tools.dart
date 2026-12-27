import 'dart:math';
import '../models/imported_document.dart';
import '../models/note.dart';
import '../models/research_space.dart';
import 'ai_context_filter.dart';
import 'export_service.dart';
import 'math_notes_parser.dart';
import 'rag_index_service.dart';

/// Sandboxed tool definitions and pure executors for Inkveil's AI Agent Harness.
/// All read/search tools strictly enforce Zero-Knowledge isolation via [AiContextFilter].
class AiAgentTools {
  static const List<Map<String, dynamic>> toolDefinitions = [
    {
      'type': 'function',
      'function': {
        'name': 'search_notes',
        'description':
            'Tìm kiếm trong kho ghi chú cá nhân (không bao gồm ghi chú Vault/Khóa). Dùng khi người dùng hỏi về thông tin đã ghi chú.',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Từ khóa hoặc #tag cần tìm trong tiêu đề, nội dung hoặc thẻ.',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'list_recent_notes',
        'description': 'Liệt kê danh sách các ghi chú gần đây nhất của người dùng.',
        'parameters': {
          'type': 'object',
          'properties': {
            'limit': {
              'type': 'integer',
              'description': 'Số lượng ghi chú tối đa muốn xem (mặc định 10).',
            },
          },
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'read_note',
        'description': 'Đọc toàn bộ nội dung chi tiết của một ghi chú theo ID.',
        'parameters': {
          'type': 'object',
          'properties': {
            'note_id': {
              'type': 'integer',
              'description': 'ID của ghi chú cần đọc.',
            },
          },
          'required': ['note_id'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'create_note',
        'description':
            'Tạo một ghi chú mới trong Inkveil khi người dùng yêu cầu lưu, ghi lại, hoặc tạo note/todo mới.',
        'parameters': {
          'type': 'object',
          'properties': {
            'title': {'type': 'string', 'description': 'Tiêu đề ghi chú.'},
            'content': {'type': 'string', 'description': 'Nội dung ghi chú.'},
            'tags': {
              'type': 'array',
              'items': {'type': 'string'},
              'description': 'Danh sách tag ngắn không có dấu # (tùy chọn).',
            },
          },
          'required': ['title', 'content'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'calculate_math',
        'description':
            'Tính toán biểu thức số học chính xác (hỗ trợ đơn vị tiền Việt k = nghìn, tr/m = triệu).',
        'parameters': {
          'type': 'object',
          'properties': {
            'expression': {
              'type': 'string',
              'description': 'Biểu thức cần tính, ví dụ: "2.2tr + 800k + 1.5tr".',
            },
          },
          'required': ['expression'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'list_documents',
        'description':
            'Liệt kê danh sách các tài liệu (PDF, Word, Excel, TXT, MD, CSV) người dùng đang bật trong mục Nguồn tài liệu. Luôn gọi tool này trước nếu chưa biết tên/ID tài liệu.',
        'parameters': {
          'type': 'object',
          'properties': {},
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'search_documents',
        'description':
            'Tìm kiếm ngữ cảnh/từ khóa (hỗ trợ tiếng Việt không dấu) bên trong các tài liệu PDF/Word/Excel/TXT đang chọn. Trả về doc_id, chunk_index, số trang/sheet và đoạn trích khớp. Có thể gọi nhiều lần với từ khóa khác nhau nếu lần đầu chưa đủ.',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Từ khóa hoặc cụm từ cần tìm trong tài liệu.',
            },
            'doc_id': {
              'type': 'integer',
              'description': 'Tùy chọn: chỉ tìm trong 1 tài liệu cụ thể theo ID.',
            },
            'limit': {
              'type': 'integer',
              'description': 'Số đoạn kết quả tối đa (mặc định 8, tối đa 15).',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'read_document_section',
        'description':
            'Đọc chi tiết nội dung nguyên văn của một vùng liên tiếp trong tài liệu theo doc_id và start_chunk (giống read_file). Dùng sau khi search_documents để đọc sâu xung quanh đoạn khớp.',
        'parameters': {
          'type': 'object',
          'properties': {
            'doc_id': {
              'type': 'integer',
              'description': 'ID của tài liệu cần đọc.',
            },
            'start_chunk': {
              'type': 'integer',
              'description': 'Chỉ số chunk bắt đầu (0-indexed, mặc định 0).',
            },
            'count': {
              'type': 'integer',
              'description': 'Số chunk liên tiếp muốn đọc (mặc định 3, tối đa 6).',
            },
          },
          'required': ['doc_id'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'search_space_memory',
        'description':
            'Tra cứu Sổ tay Kinh nghiệm & Sự thật của Không gian nghiên cứu hiện tại (gồm các sự thật người dùng từng cung cấp như ai làm dự án nào, quyết định đã chốt, và các lỗi/bài học từng gặp để tránh lặp lại).',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Từ khóa cần tra cứu trong Sổ tay (để trống để xem các bài học/sự thật gần nhất).',
            },
            'category': {
              'type': 'string',
              'enum': ['fact', 'lesson', 'decision', 'open_question'],
              'description': 'Tùy chọn lọc theo loại: fact (sự thật), lesson (kinh nghiệm/lỗi), decision (quyết định), open_question (câu hỏi mở).',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'record_space_memory',
        'description':
            'Tự động ghi một sự thật quan trọng người dùng vừa cung cấp (VD: "Hằng phụ trách dự án A"), quyết định đã chốt, hoặc bài học/lỗi cần tránh vào Sổ tay chung của Không gian nghiên cứu để các đoạn chat khác dùng lại.',
        'parameters': {
          'type': 'object',
          'properties': {
            'category': {
              'type': 'string',
              'enum': ['fact', 'lesson', 'decision', 'open_question'],
              'description': 'Loại mục ghi nhớ.',
            },
            'topic': {
              'type': 'string',
              'description': 'Chủ đề ngắn gọn (VD: "Nhân sự - Hằng", "Cách tìm chi phí").',
            },
            'content': {
              'type': 'string',
              'description': 'Nội dung sự thật, quyết định hoặc kinh nghiệm cần ghi nhớ.',
            },
          },
          'required': ['category', 'topic', 'content'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'search_space_threads',
        'description':
            'Tìm kiếm trong các đoạn chat con khác thuộc cùng Không gian nghiên cứu xem người dùng đã từng nhắc tới thông tin/người/dự án đó chưa. Luôn gọi trước khi kết luận "không có thông tin".',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Từ khóa cần rà trong các đoạn chat con cùng Không gian.',
            },
            'limit': {
              'type': 'integer',
              'description': 'Số đoạn kết quả tối đa (mặc định 6, tối đa 12).',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'search_chat_history',
        'description':
            'Tìm kiếm trong TOÀN BỘ lịch sử tin nhắn cũ của cuộc trò chuyện hiện tại (kể cả các tin đã được nén tóm tắt, dù cũ bao lâu). Trả về msg_id để có thể gọi read_chat_history_range đọc nguyên văn.',
        'parameters': {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Từ khóa cần tìm lại nguyên văn trong lịch sử chat.',
            },
            'limit': {
              'type': 'integer',
              'description': 'Số tin kết quả tối đa (mặc định 6, tối đa 12).',
            },
          },
          'required': ['query'],
        },
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'read_chat_history_range',
        'description':
            'Đọc lại NGUYÊN VĂN một đoạn tin nhắn cũ trong cuộc trò chuyện hiện tại bắt đầu từ msg_id (không bị mất bất kỳ số liệu hay chi tiết nào sau khi nén).',
        'parameters': {
          'type': 'object',
          'properties': {
            'start_msg_id': {
              'type': 'integer',
              'description': 'ID tin nhắn bắt đầu đọc lại (lấy từ search_chat_history hoặc [Đoạn cũ #X-#Y]).',
            },
            'count': {
              'type': 'integer',
              'description': 'Số tin nhắn liên tiếp muốn đọc lại (mặc định 6, tối đa 15).',
            },
          },
          'required': ['start_msg_id'],
        },
      },
    },
  ];

  static Map<String, dynamic> executeSearchNotes(String query, List<Note> allNotes) {
    final safeNotes = AiContextFilter.filterAllowedNotes(allNotes);
    final q = query.trim().toLowerCase();
    final terms = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

    final matches = safeNotes.where((note) {
      if (terms.isEmpty) return true;
      final readable = ExportService.extractReadableContent(note.content).toLowerCase();
      final haystack = '${note.title} $readable ${note.tags.join(' ')}'.toLowerCase();
      return terms.any((t) => haystack.contains(t));
    }).take(6).toList();

    return {
      'count': matches.length,
      'results': matches.map((n) {
        final readable = ExportService.extractReadableContent(n.content);
        final snippet = readable.length > 220 ? '${readable.substring(0, 220)}...' : readable;
        return {
          'id': n.id,
          'title': n.title,
          'tags': n.tags,
          'snippet': snippet,
          'updated_at': n.updatedAt.toIso8601String(),
        };
      }).toList(),
    };
  }

  static Map<String, dynamic> executeListRecentNotes(List<Note> allNotes, {int limit = 10}) {
    final safeNotes = AiContextFilter.filterAllowedNotes(allNotes)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final top = safeNotes.take(limit.clamp(1, 20)).toList();

    return {
      'count': top.length,
      'notes': top
          .map((n) => {
                'id': n.id,
                'title': n.title,
                'tags': n.tags,
                'updated_at': n.updatedAt.toIso8601String(),
              })
          .toList(),
    };
  }

  static Map<String, dynamic> executeReadNote(int noteId, List<Note> allNotes) {
    Note? found;
    for (final n in allNotes) {
      if (n.id == noteId) {
        found = n;
        break;
      }
    }
    if (found == null) {
      return {'error': 'Không tìm thấy ghi chú ID $noteId.'};
    }
    if (!AiContextFilter.isNoteAllowedForAi(found)) {
      return {'error': 'Access denied: ghi chú được bảo vệ bởi Vault/Khóa hoặc đã xóa.'};
    }
    return {
      'id': found.id,
      'title': found.title,
      'tags': found.tags,
      'content': ExportService.extractReadableContent(found.content),
      'updated_at': found.updatedAt.toIso8601String(),
    };
  }

  static Map<String, dynamic> executeCalculateMath(String expression) {
    final normalized = expression.trim().endsWith('=') ? expression.trim() : '${expression.trim()} =';
    final res = MathNotesParser.evaluateLine(normalized);
    if (res == null) {
      return {'error': 'Không thể tính biểu thức: $expression'};
    }
    return {'expression': expression, 'value': res.value, 'result': res.formatted};
  }

  /// Lists ready imported documents currently scoped for AI research.
  static Map<String, dynamic> executeListDocuments(
    List<ImportedDocument> documents,
    List<DocumentChunk> allChunks,
  ) {
    final ready = documents.where((d) => d.id != null && d.status == 'ready').toList();
    final chunkCounts = <int, int>{};
    for (final c in allChunks) {
      chunkCounts[c.docId] = (chunkCounts[c.docId] ?? 0) + 1;
    }

    return {
      'count': ready.length,
      'documents': ready
          .map(
            (d) => {
              'doc_id': d.id,
              'title': d.title,
              'file_type': d.fileType,
              'page_count': d.pageCount,
              'chunk_count': chunkCounts[d.id!] ?? 0,
            },
          )
          .toList(),
    };
  }

  /// Searches across scoped imported document chunks using Vietnamese diacritic folding + scoring.
  static Map<String, dynamic> executeSearchDocuments({
    required String query,
    required List<ImportedDocument> documents,
    required List<DocumentChunk> allChunks,
    int? docId,
    int limit = 8,
  }) {
    final readyById = <int, ImportedDocument>{
      for (final d in documents)
        if (d.id != null && d.status == 'ready' && (docId == null || d.id == docId))
          d.id!: d,
    };
    if (readyById.isEmpty) {
      return {'count': 0, 'results': const <Map<String, dynamic>>[]};
    }

    final foldedQuery = RagIndexService.normalizeText(query);
    final tokens = RagIndexService.tokenize(query);
    final terms = (tokens.isNotEmpty ? tokens : RagIndexService.tokenizeRaw(query)).toSet();

    final scored = <({ImportedDocument doc, DocumentChunk chunk, double score})>[];
    for (final chunk in allChunks) {
      final doc = readyById[chunk.docId];
      if (doc == null) continue;
      final folded = RagIndexService.normalizeText(
        '${doc.title} ${chunk.heading ?? ''} ${chunk.content}',
      );
      var score = 0.0;
      for (final t in terms) {
        if (folded.contains(t)) score += 1.5;
      }
      if (foldedQuery.length >= 3 && folded.contains(foldedQuery)) {
        score += 3.0;
      }
      if (score > 0) {
        scored.add((doc: doc, chunk: chunk, score: score));
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final cap = limit.clamp(1, 15);
    final top = scored.take(cap).toList();

    return {
      'count': top.length,
      'total_matches': scored.length,
      'results': top.map((hit) {
        final compact = hit.chunk.content.replaceAll(RegExp(r'\s+'), ' ').trim();
        final snippet = compact.length > 320 ? '${compact.substring(0, 320)}…' : compact;
        return {
          'doc_id': hit.doc.id,
          'title': hit.doc.title,
          'page_or_sheet': hit.chunk.pageOrSheet,
          'chunk_index': hit.chunk.chunkIndex,
          'citation': '${hit.doc.title} · ${hit.chunk.pageOrSheet}',
          'snippet': snippet,
        };
      }).toList(),
    };
  }

  /// Reads consecutive chunks from a specific document (paginated like read_file).
  static Map<String, dynamic> executeReadDocumentSection({
    required int docId,
    required List<ImportedDocument> documents,
    required List<DocumentChunk> allChunks,
    int startChunk = 0,
    int count = 3,
  }) {
    ImportedDocument? doc;
    for (final d in documents) {
      if (d.id == docId && d.status == 'ready') {
        doc = d;
        break;
      }
    }
    if (doc == null) {
      return {'error': 'Không tìm thấy tài liệu ID $docId trong nguồn đang chọn.'};
    }

    final docChunks = allChunks.where((c) => c.docId == docId).toList()
      ..sort((a, b) => a.chunkIndex.compareTo(b.chunkIndex));
    if (docChunks.isEmpty) {
      return {'error': 'Tài liệu "${doc.title}" chưa có nội dung văn bản.'};
    }

    final safeStart = startChunk.clamp(0, max(0, docChunks.length - 1)).toInt();
    final safeCount = count.clamp(1, 6).toInt();
    final end = min(safeStart + safeCount, docChunks.length);
    final slice = docChunks.sublist(safeStart, end);

    return {
      'doc_id': doc.id,
      'title': doc.title,
      'file_type': doc.fileType,
      'start_chunk': safeStart,
      'returned_chunks': slice.length,
      'total_chunks': docChunks.length,
      'has_more': end < docChunks.length,
      'sections': slice
          .map(
            (c) => {
              'chunk_index': c.chunkIndex,
              'page_or_sheet': c.pageOrSheet,
              'heading': c.heading,
              'content': c.content,
            },
          )
          .toList(),
    };
  }

  /// Searches the Research Space's Notebook (facts, lessons, decisions, open questions).
  static Map<String, dynamic> executeSearchSpaceMemory({
    required String query,
    required List<SpaceMemoryEntry> memories,
    String? category,
    int limit = 8,
  }) {
    final scoped = category == null || category.trim().isEmpty
        ? memories
        : memories.where((m) => m.category == category).toList();
    if (scoped.isEmpty) {
      return {'count': 0, 'memories': const <Map<String, dynamic>>[]};
    }

    final foldedQuery = RagIndexService.normalizeText(query);
    if (foldedQuery.isEmpty) {
      final recent = scoped.take(limit.clamp(1, 15)).toList();
      return {
        'count': recent.length,
        'memories': recent
            .map((m) => {
                  'id': m.id,
                  'category': m.category,
                  'topic': m.topic,
                  'content': m.content,
                })
            .toList(),
      };
    }

    final tokens = RagIndexService.tokenize(query);
    final terms = (tokens.isNotEmpty ? tokens : RagIndexService.tokenizeRaw(query)).toSet();

    final scored = <({SpaceMemoryEntry entry, double score})>[];
    for (final m in scoped) {
      final folded = RagIndexService.normalizeText('${m.topic} ${m.content}');
      var score = 0.0;
      for (final t in terms) {
        if (folded.contains(t)) score += 1.6;
      }
      if (foldedQuery.length >= 3 && folded.contains(foldedQuery)) {
        score += 3.0;
      }
      if (score > 0) {
        scored.add((entry: m, score: score));
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    final top = scored.take(limit.clamp(1, 15)).toList();

    return {
      'count': top.length,
      'memories': top
          .map((h) => {
                'id': h.entry.id,
                'category': h.entry.category,
                'topic': h.entry.topic,
                'content': h.entry.content,
              })
          .toList(),
    };
  }

  /// Searches sibling chat threads inside the same Research Space for prior facts/context.
  static Map<String, dynamic> executeSearchSpaceThreads({
    required String query,
    required List<Map<String, dynamic>> siblingMessages,
    int limit = 6,
  }) {
    if (siblingMessages.isEmpty) {
      return {'count': 0, 'results': const <Map<String, dynamic>>[]};
    }

    final foldedQuery = RagIndexService.normalizeText(query);
    final tokens = RagIndexService.tokenize(query);
    final terms = (tokens.isNotEmpty ? tokens : RagIndexService.tokenizeRaw(query)).toSet();
    if (terms.isEmpty) {
      return {'count': 0, 'results': const <Map<String, dynamic>>[]};
    }

    final scored = <({Map<String, dynamic> msg, double score})>[];
    for (final m in siblingMessages) {
      final text = (m['message'] ?? '').toString();
      final title = (m['session_title'] ?? '').toString();
      if (text.trim().isEmpty) continue;
      final folded = RagIndexService.normalizeText('$title $text');
      final foldedTokens = folded.split(' ').toSet();
      var score = 0.0;
      for (final t in terms) {
        if (foldedTokens.contains(t)) {
          score += 2.0;
        } else if (t.length >= 5 && folded.contains(t)) {
          score += 0.8;
        }
      }
      if (foldedQuery.length >= 3 && folded.contains(foldedQuery)) {
        score += 2.5;
      }
      // Slightly prefer user-stated facts over long assistant boilerplate
      if (score > 0 && m['role'] == 'user') {
        score += 0.6;
      }
      if (score > 0) {
        scored.add((msg: m, score: score));
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final top = scored.take(limit.clamp(1, 12)).toList();

    return {
      'count': top.length,
      'results': top.map((h) {
        final raw = (h.msg['message'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        final snippet = raw.length > 320 ? '${raw.substring(0, 320)}…' : raw;
        return {
          'session_id': h.msg['session_id'],
          'session_title': h.msg['session_title'] ?? 'Đoạn chat khác',
          'role': h.msg['role'] ?? 'user',
          'snippet': snippet,
        };
      }).toList(),
    };
  }

  /// Searches ALL verbatim messages in the current session (even messages already compressed into summaries).
  static Map<String, dynamic> executeSearchChatHistory({
    required String query,
    required List<Map<String, dynamic>> allSessionMessages,
    int limit = 6,
  }) {
    if (allSessionMessages.isEmpty) {
      return {'count': 0, 'results': const <Map<String, dynamic>>[]};
    }

    final foldedQuery = RagIndexService.normalizeText(query);
    final tokens = RagIndexService.tokenize(query);
    final terms = (tokens.isNotEmpty ? tokens : RagIndexService.tokenizeRaw(query)).toSet();
    if (terms.isEmpty) {
      return {'count': 0, 'results': const <Map<String, dynamic>>[]};
    }

    final scored = <({Map<String, dynamic> msg, double score})>[];
    for (final m in allSessionMessages) {
      final text = (m['message'] ?? '').toString();
      if (text.trim().isEmpty) continue;
      final folded = RagIndexService.normalizeText(text);
      final foldedTokens = folded.split(' ').toSet();
      var score = 0.0;
      for (final t in terms) {
        if (foldedTokens.contains(t)) {
          score += 2.0;
        } else if (t.length >= 5 && folded.contains(t)) {
          score += 0.8;
        }
      }
      if (foldedQuery.length >= 3 && folded.contains(foldedQuery)) {
        score += 2.5;
      }
      if (score > 0) {
        scored.add((msg: m, score: score));
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final top = scored.take(limit.clamp(1, 12)).toList();

    return {
      'count': top.length,
      'results': top.map((h) {
        final raw = (h.msg['message'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        final snippet = raw.length > 360 ? '${raw.substring(0, 360)}…' : raw;
        return {
          'msg_id': h.msg['id'],
          'role': h.msg['role'] ?? 'user',
          'snippet': snippet,
        };
      }).toList(),
    };
  }
}
