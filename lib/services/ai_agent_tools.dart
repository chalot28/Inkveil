import '../models/note.dart';
import 'ai_context_filter.dart';
import 'export_service.dart';
import 'math_notes_parser.dart';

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
}
