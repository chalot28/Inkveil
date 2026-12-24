import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import '../models/note.dart';
import 'auth_service.dart';
import 'payload_codec.dart';
import 'worker_api_client.dart';

class TursoService {
  final WorkerApiClient _workerClient = WorkerApiClient();

  bool get useWorker => _workerClient.isConfigured;

  static String get _baseUrl {
    final url = (dotenv.env['url'] ?? '').trim();
    // Chuyển từ libsql:// sang https:// cho HTTP API
    return url.replaceFirst('libsql://', 'https://');
  }
  static String get _authToken => (dotenv.env['apikey'] ?? '').trim();

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_authToken',
    'Content-Type': 'application/json',
  };

  Future<String?> _getCurrentUserId() async {
    final user = await AuthService().getCurrentUser();
    return user?.id;
  }


  static bool _hasInitialized = false;

  Future<void> initializeDatabase() async {
    if (useWorker) {
      // Schema is managed securely by the Cloudflare Worker.
      _hasInitialized = true;
      return;
    }
    if (_hasInitialized) return;

    // Create notes table
    await _executeQuery('''
      CREATE TABLE IF NOT EXISTS notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        content TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        password TEXT,
        deleted_at TEXT,
        is_favorite INTEGER DEFAULT 0,
        user_id TEXT
      )
    ''');
    
    // Create vault_items table (encrypted data)
    await _executeQuery('''
      CREATE TABLE IF NOT EXISTS vault_items (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        username TEXT NOT NULL,
        password TEXT NOT NULL,
        notes TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        user_id TEXT
      )
    ''');
    
    // Create users table
    await _executeQuery('''
      CREATE TABLE IF NOT EXISTS users (
        id TEXT PRIMARY KEY,
        username TEXT UNIQUE NOT NULL,
        password TEXT NOT NULL,
        email TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    
    _hasInitialized = true;
  }

  /// Register a new user on Turso
  Future<bool> registerUser(String id, String username, String encryptedPassword) async {
    final response = await _executeQuery(
      'INSERT INTO users (id, username, password, created_at) VALUES (?, ?, ?, ?)',
      args: [id, username, encryptedPassword, DateTime.now().toIso8601String()],
    );
    return response != null;
  }

  /// Get user record from Turso
  Future<Map<String, dynamic>?> getUser(String username) async {
    final response = await _executeQuery(
      'SELECT id, username, password, email FROM users WHERE username = ?',
      args: [username],
    );

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty) {
        final result = results[0];
        final rows = result['rows'] as List? ?? [];
        if (rows.isNotEmpty) {
          final cols = result['cols'] as List? ?? [];
          final Map<String, dynamic> userMap = {};
          final rowData = rows[0] as List;
          for (int i = 0; i < cols.length; i++) {
            final colName = cols[i]['name'] as String;
            final cellValue = rowData[i];
            userMap[colName] = cellValue is Map ? cellValue['value'] : cellValue;
          }
          return userMap;
        }
      }
    }
    return null;
  }


  Future<List<Note>> getAllNotes() async {
    if (useWorker) {
      final rows = await _workerClient.listNotes(includeDeleted: false);
      return rows.map((row) => Note.fromJson(row)).toList();
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'SELECT id, title, content, created_at, updated_at, password, deleted_at, is_favorite, user_id FROM notes WHERE deleted_at IS NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'} ORDER BY updated_at DESC',
      args: userId == null ? [] : [userId],
    );

    print('Turso Response: $response');

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty) {
        final result = results[0];
        // Check for response structure
        if (result['response'] != null && result['response']['result'] != null) {
          // New format: results[0].response.result.rows/cols
          final resultData = result['response']['result'];
          final rows = resultData['rows'] as List? ?? [];
          final cols = resultData['cols'] as List? ?? [];
          
          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            final rowData = row as List;
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = rowData[i];
              // Handle different value formats
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        } else if (result['rows'] != null) {
          // Old format: results[0].rows/cols
          final rows = result['rows'] as List;
          final cols = result['cols'] as List;

          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = row[i];
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        }
      }
    }
    return [];
  }

  /// Get all notes including deleted ones (for sync purposes)
  Future<List<Note>> getAllNotesIncludingDeleted() async {
    if (useWorker) {
      final rows = await _workerClient.listNotes(includeDeleted: true);
      return rows.map((m) {
        return Note(
          id: m['id'] is int ? m['id'] as int : int.tryParse(m['id'].toString()),
          title: (m['title'] ?? '').toString(),
          content: (m['content'] ?? '').toString(),
          createdAt: DateTime.tryParse((m['created_at'] ?? '').toString()) ?? DateTime.now(),
          updatedAt: DateTime.tryParse((m['updated_at'] ?? '').toString()) ?? DateTime.now(),
          password: m['password']?.toString(),
          deletedAt: m['deleted_at'] != null
              ? DateTime.tryParse(m['deleted_at'].toString())
              : null,
          isFavorite: m['is_favorite'] == true || m['is_favorite'] == 1,
        );
      }).toList();
    }

    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'SELECT id, title, content, created_at, updated_at, password, deleted_at, is_favorite, user_id FROM notes WHERE user_id ${userId == null ? 'IS NULL' : '= ?'} ORDER BY updated_at DESC',
      args: userId == null ? [] : [userId],
    );

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty) {
        final result = results[0];
        // Check for response structure
        if (result['response'] != null && result['response']['result'] != null) {
          // New format: results[0].response.result.rows/cols
          final resultData = result['response']['result'];
          final rows = resultData['rows'] as List? ?? [];
          final cols = resultData['cols'] as List? ?? [];
          
          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            final rowData = row as List;
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = rowData[i];
              // Handle different value formats
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        } else if (result['rows'] != null) {
          // Old format: results[0].rows/cols
          final rows = result['rows'] as List;
          final cols = result['cols'] as List;

          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = row[i];
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        }
      }
    }
    return [];
  }


  Future<Note?> getNoteById(int id) async {
    if (useWorker) {
      final notes = await getAllNotesIncludingDeleted();
      for (final n in notes) {
        if (n.id == id) return n;
      }
      return null;
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'SELECT id, title, content, created_at, updated_at, password, deleted_at, is_favorite, user_id FROM notes WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [id] : [id, userId],
    );

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty && results[0]['rows'] != null) {
        final rows = results[0]['rows'] as List;
        if (rows.isNotEmpty) {
          final cols = results[0]['cols'] as List;
          final Map<String, dynamic> noteMap = {};
          for (int i = 0; i < cols.length; i++) {
            final colName = cols[i]['name'] as String;
            final value = rows[0][i]['value'];
            noteMap[colName] = value;
          }
          return Note.fromJson(noteMap);
        }
      }
    }
    return null;
  }


  Future<bool> createNote(Note note) async {
    if (useWorker) {
      return await upsertNote(note);
    }
    final now = DateTime.now().toIso8601String();
    final userId = await _getCurrentUserId();
    // Ưu tiên gửi nội dung đã mã hóa
    final contentToSend = note.encryptedContent ?? note.content;
    
    final response = await _executeQuery(
      'INSERT INTO notes (title, content, created_at, updated_at, password, deleted_at, is_favorite, user_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      args: [note.title, contentToSend, now, now, note.password, note.deletedAt?.toIso8601String(), note.isFavorite ? 1 : 0, note.userId ?? userId],
    );
    return response != null;
  }


  Future<bool> updateNote(Note note) async {
    if (useWorker) {
      return await upsertNote(note);
    }
    final now = DateTime.now().toIso8601String();
    final userId = await _getCurrentUserId();
    // Ưu tiên gửi nội dung đã mã hóa
    final contentToSend = note.encryptedContent ?? note.content;

    final response = await _executeQuery(
      'UPDATE notes SET title = ?, content = ?, updated_at = ?, password = ?, deleted_at = ?, is_favorite = ? WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: [note.title, contentToSend, now, note.password, note.deletedAt?.toIso8601String(), note.isFavorite ? 1 : 0, note.id, userId],
    );
    return response != null;
  }

  /// Upsert a note (create if not exists, update if exists)
  /// This uses INSERT OR REPLACE to handle both cases
  Future<bool> upsertNote(Note note) async {
    if (useWorker) {
      if (note.id == null) return false;
      final contentToSend = note.encryptedContent ?? note.content;
      if (PayloadCodec.containsImageContent(note.title) ||
          PayloadCodec.containsImageContent(contentToSend)) {
        return false;
      }
      final payloadHash = PayloadCodec.sha256Hex(contentToSend);
      return await _workerClient.syncCompact(
        notes: [
          {
            'id': note.id,
            'title': note.title,
            'content': contentToSend,
            'sha256_hash': payloadHash,
            'compression': 'zlib9+xchacha20',
            'password': note.password,
            'created_at': note.createdAt.toIso8601String(),
            'updated_at': note.updatedAt.toIso8601String(),
            'deleted_at': note.deletedAt?.toIso8601String(),
            'is_favorite': note.isFavorite,
          }
        ],
      );
    }

    if (note.id == null) {
      // No ID - must create new
      return await createNote(note);
    }

    // Check if note exists on server
    final existing = await getNoteById(note.id!);
    if (existing == null) {
      // Note doesn't exist - create it WITH the specified ID
      final now = DateTime.now().toIso8601String();
      final contentToSend = note.encryptedContent ?? note.content;
      
      final response = await _executeQuery(
        'INSERT INTO notes (id, title, content, created_at, updated_at, password, deleted_at, is_favorite, user_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        args: [note.id, note.title, contentToSend, note.createdAt.toIso8601String(), now, note.password, note.deletedAt?.toIso8601String(), note.isFavorite ? 1 : 0, note.userId ?? await _getCurrentUserId()],
      );
      return response != null;
    } else {
      // Note exists - update it
      return await updateNote(note);
    }
  }


  Future<bool> deleteNote(int id) async {
    if (useWorker) {
      return await _workerClient.deleteNote(id);
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'DELETE FROM notes WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [id] : [id, userId],
    );
    return response != null;
  }


  // === Trash Management Methods ===

  /// Get all deleted notes from server
  Future<List<Note>> getDeletedNotes() async {
    if (useWorker) {
      final all = await getAllNotesIncludingDeleted();
      return all.where((n) => n.deletedAt != null).toList();
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'SELECT id, title, content, created_at, updated_at, password, deleted_at, user_id FROM notes WHERE deleted_at IS NOT NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'} ORDER BY deleted_at DESC',
      args: userId == null ? [] : [userId],
    );

    if (response != null && response['results'] != null) {
      final results = response['results'] as List;
      if (results.isNotEmpty) {
        final result = results[0];
        if (result['response'] != null && result['response']['result'] != null) {
          final resultData = result['response']['result'];
          final rows = resultData['rows'] as List? ?? [];
          final cols = resultData['cols'] as List? ?? [];
          
          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            final rowData = row as List;
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = rowData[i];
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        } else if (result['rows'] != null) {
          final rows = result['rows'] as List;
          final cols = result['cols'] as List;

          return rows.map((row) {
            final Map<String, dynamic> noteMap = {};
            for (int i = 0; i < cols.length; i++) {
              final colName = cols[i]['name'] as String;
              final cellValue = row[i];
              if (cellValue is Map) {
                noteMap[colName] = cellValue['value'];
              } else {
                noteMap[colName] = cellValue;
              }
            }
            return Note.fromJson(noteMap);
          }).toList();
        }
      }
    }
    return [];
  }

  /// Soft delete a note on server
  Future<bool> softDeleteNote(int id) async {
    if (useWorker) {
      final existing = await getNoteById(id);
      if (existing == null) return false;
      final now = DateTime.now();
      return await upsertNote(existing.copyWith(deletedAt: now, updatedAt: now));
    }
    final now = DateTime.now().toIso8601String();
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'UPDATE notes SET deleted_at = ?, updated_at = ? WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [now, now, id] : [now, now, id, userId],
    );
    return response != null;
  }

  /// Restore a note from trash on server
  Future<bool> restoreNote(int id) async {
    if (useWorker) {
      final existing = await getNoteById(id);
      if (existing == null) return false;
      return await upsertNote(
        existing.copyWith(deletedAt: null, updatedAt: DateTime.now()),
      );
    }
    final now = DateTime.now().toIso8601String();
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'UPDATE notes SET deleted_at = NULL, updated_at = ? WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [now, id] : [now, id, userId],
    );
    return response != null;
  }

  /// Permanently delete a note on server
  Future<bool> permanentDeleteNote(int id) async {
    if (useWorker) {
      return await _workerClient.deleteNote(id);
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'DELETE FROM notes WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [id] : [id, userId],
    );
    return response != null;
  }

  /// Permanently delete all deleted notes on server
  Future<bool> permanentDeleteAllDeleted() async {
    if (useWorker) {
      final deleted = await getDeletedNotes();
      final purgeIds = deleted.where((n) => n.id != null).map((n) => n.id!).toList();
      if (purgeIds.isEmpty) return true;
      return await _workerClient.syncCompact(notes: const [], purgeIds: purgeIds);
    }
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'DELETE FROM notes WHERE deleted_at IS NOT NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [] : [userId],
    );
    return response != null;
  }

  /// Clean up old deleted notes (older than specified days)
  Future<int> cleanupOldDeletedNotes(int days) async {
    if (useWorker) {
      final ok = await _workerClient.cleanupOldDeletedNotes(days: days);
      return ok ? 1 : 0;
    }
    final cutoffDate = DateTime.now().subtract(Duration(days: days)).toIso8601String();
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'DELETE FROM notes WHERE deleted_at IS NOT NULL AND deleted_at < ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [cutoffDate] : [cutoffDate, userId],
    );
    // Note: Turso doesn't return affected rows count easily, so we return 0
    return 0;
  }

  /// Toggle favorite status on server
  Future<bool> toggleFavorite(int id, bool isFavorite) async {
    if (useWorker) {
      final existing = await getNoteById(id);
      if (existing == null) return false;
      return await upsertNote(
        existing.copyWith(isFavorite: isFavorite, updatedAt: DateTime.now()),
      );
    }
    final now = DateTime.now().toIso8601String();
    final userId = await _getCurrentUserId();
    final response = await _executeQuery(
      'UPDATE notes SET is_favorite = ?, updated_at = ? WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      args: userId == null ? [isFavorite ? 1 : 0, now, id] : [isFavorite ? 1 : 0, now, id, userId],
    );
    return response != null;
  }


  Future<Map<String, dynamic>?> _executeQuery(String sql, {List<dynamic>? args}) async {
    try {
      final body = {
        'requests': [
          {
            'type': 'execute',
            'stmt': {
              'sql': sql,
              if (args != null)
                'args': args.map((arg) {
                  if (arg is int) {
                    return {'type': 'integer', 'value': arg.toString()};
                  } else if (arg is double) {
                    return {'type': 'float', 'value': arg.toString()};
                  } else if (arg == null) {
                    return {'type': 'null'};
                  } else {
                    return {'type': 'text', 'value': arg.toString()};
                  }
                }).toList(),
            },
          },
          {'type': 'close'},
        ],
      };

      final response = await http.post(
        Uri.parse('$_baseUrl/v2/pipeline'),
        headers: _headers,
        body: jsonEncode(body),
      );

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      } else {
        print('Turso Error: ${response.statusCode} - ${response.body}');
        return null;
      }
    } catch (e) {
      print('Turso Exception: $e');
      return null;
    }
  }

  // ============== VAULT ITEMS SYNC METHODS ==============
  
  /// Sync vault item to server (already encrypted)
  Future<void> saveVaultItem(Map<String, dynamic> item) async {
    final userId = await _getCurrentUserId();
    await _executeQuery(
      '''INSERT OR REPLACE INTO vault_items 
         (id, title, username, password, notes, created_at, updated_at, user_id)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)''',
      args: [
        item['id'],
        item['title'],
        item['username'],
        item['password'],
        item['notes'],
        item['created_at'],
        item['updated_at'],
        item['user_id'] ?? userId,
      ],
    );
  }

  /// Delete vault item from server
  Future<void> deleteVaultItem(String id) async {
    final userId = await _getCurrentUserId();
    await _executeQuery(
      'DELETE FROM vault_items WHERE id = ? AND user_id ${userId == null ? 'IS NULL' : "= ?" }',
      args: userId == null ? [id] : [id, userId],
    );
  }
}

