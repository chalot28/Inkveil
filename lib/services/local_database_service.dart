import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart';
import '../models/imported_document.dart';
import '../models/note.dart';
import '../models/note_revision.dart';
import '../models/research_space.dart';
import '../models/session_summary.dart';
import 'auth_service.dart';
import 'embedding_service.dart';
import 'package:path_provider/path_provider.dart';

class LocalDatabaseService {
  static Database? _database;
  
  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    String dbPath;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final directory = await getApplicationSupportDirectory();
      dbPath = directory.path;
      // Ensure directory exists
      await Directory(dbPath).create(recursive: true);
    } else {
      dbPath = await getDatabasesPath();
    }
    
    final path = join(dbPath, 'notes.db');

    return await openDatabase(
      path,
      version: 16,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE notes (
            id INTEGER PRIMARY KEY,
            title TEXT NOT NULL,
            content TEXT,
            encrypted_content TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            is_synced INTEGER DEFAULT 0,
            password TEXT,
            password_hash TEXT,
            deleted_at TEXT,
            is_favorite INTEGER DEFAULT 0,
            is_pinned INTEGER DEFAULT 0,
            is_vault INTEGER DEFAULT 0,
            tags TEXT DEFAULT '[]',
            user_id TEXT,
            collab_project_id TEXT,
            share_note_id TEXT,
            my_role TEXT,
            share_default_role TEXT DEFAULT 'contributor',
            is_shared INTEGER DEFAULT 0
          )
        ''');
        // AI Tables
        await db.execute('''
          CREATE TABLE ai_settings (
            key TEXT,
            value TEXT,
            user_id TEXT,
            PRIMARY KEY (key, user_id)
          )
        ''');
        
        // Chat Sessions Table
        await db.execute('''
          CREATE TABLE chat_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            created_at TEXT NOT NULL,
            user_id TEXT,
            space_id INTEGER
          )
        ''');

        // Chat History Table with Session ID
        await db.execute('''
          CREATE TABLE chat_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER,
            role TEXT NOT NULL,
            message TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            model_used TEXT,
            image_path TEXT,
            user_id TEXT,
            FOREIGN KEY(session_id) REFERENCES chat_sessions(id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE note_revisions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            note_id INTEGER NOT NULL,
            title TEXT NOT NULL,
            content TEXT NOT NULL,
            label TEXT NOT NULL,
            saved_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE chunk_embeddings (
            source_type TEXT NOT NULL,
            source_id INTEGER NOT NULL,
            chunk_index INTEGER NOT NULL,
            content_hash TEXT NOT NULL,
            embedding BLOB NOT NULL,
            model TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            user_id TEXT,
            PRIMARY KEY (source_type, source_id, chunk_index, model)
          )
        ''');

        await db.execute('''
          CREATE TABLE imported_documents (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            file_path TEXT NOT NULL,
            file_type TEXT NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0,
            sha256 TEXT NOT NULL,
            page_count INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'ready',
            error_message TEXT,
            created_at TEXT NOT NULL,
            user_id TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE document_chunks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            doc_id INTEGER NOT NULL,
            page_or_sheet TEXT NOT NULL,
            heading TEXT,
            content TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            FOREIGN KEY(doc_id) REFERENCES imported_documents(id) ON DELETE CASCADE
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_document_chunks_doc_id ON document_chunks(doc_id)',
        );

        await db.execute('''
          CREATE TABLE research_spaces (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            description TEXT DEFAULT '',
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            user_id TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE space_documents (
            space_id INTEGER NOT NULL,
            doc_id INTEGER NOT NULL,
            added_at TEXT NOT NULL,
            PRIMARY KEY (space_id, doc_id),
            FOREIGN KEY(space_id) REFERENCES research_spaces(id) ON DELETE CASCADE,
            FOREIGN KEY(doc_id) REFERENCES imported_documents(id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE space_memories (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            space_id INTEGER NOT NULL,
            session_id INTEGER,
            category TEXT NOT NULL DEFAULT 'fact',
            topic TEXT NOT NULL,
            content TEXT NOT NULL,
            created_at TEXT NOT NULL,
            user_id TEXT,
            FOREIGN KEY(space_id) REFERENCES research_spaces(id) ON DELETE CASCADE
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_space_memories_space_id ON space_memories(space_id)',
        );

        await db.execute('''
          CREATE TABLE session_summaries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER NOT NULL,
            space_id INTEGER,
            level INTEGER NOT NULL DEFAULT 1,
            start_msg_id INTEGER NOT NULL,
            end_msg_id INTEGER NOT NULL,
            content TEXT NOT NULL,
            is_merged INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_session_summaries_session_id ON session_summaries(session_id)',
        );
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE notes ADD COLUMN password TEXT');
        }
        if (oldVersion < 3) {
          await db.execute('ALTER TABLE notes ADD COLUMN encrypted_content TEXT');
        }
        if (oldVersion < 4) {
          await db.execute('ALTER TABLE notes ADD COLUMN deleted_at TEXT');
        }
        if (oldVersion < 5) {
          await db.execute('ALTER TABLE notes ADD COLUMN is_favorite INTEGER DEFAULT 0');
        }
        if (oldVersion < 6) {
          await db.execute('''
            CREATE TABLE ai_settings (
              key TEXT PRIMARY KEY,
              value TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE chat_history (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              role TEXT NOT NULL,
              message TEXT NOT NULL,
              timestamp TEXT NOT NULL,
              model_used TEXT
            )
          ''');
        }
        if (oldVersion < 7) {
          var tables = await db.query('sqlite_master', where: 'type = ? AND name = ?', whereArgs: ['table', 'ai_settings']);
          if (tables.isEmpty) {
             await db.execute('''
              CREATE TABLE ai_settings (
                key TEXT PRIMARY KEY,
                value TEXT
              )
            ''');
          }
          
          tables = await db.query('sqlite_master', where: 'type = ? AND name = ?', whereArgs: ['table', 'chat_history']);
          if (tables.isEmpty) {
            await db.execute('''
              CREATE TABLE chat_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                role TEXT NOT NULL,
                message TEXT NOT NULL,
                timestamp TEXT NOT NULL,
                model_used TEXT
              )
            ''');
          }
        }
        if (oldVersion < 8) {
          // Add chat_sessions table
          await db.execute('''
            CREATE TABLE chat_sessions (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');

          // Add session_id to chat_history
          // Since SQLite doesn't support adding a column with foreign key constraint easily in one go,
          // we'll just add the column.
          // Check if column exists first (paranoid check)
          try {
             await db.execute('ALTER TABLE chat_history ADD COLUMN session_id INTEGER');
          } catch (e) {
            // Column might already exist if dev version messed up
            print('Column session_id might already exist: $e');
          }
          
          // Create a default session for existing chats
          final now = DateTime.now().toIso8601String();
          final defaultSessionId = await db.insert('chat_sessions', {
            'title': 'Đoạn chat cũ',
            'created_at': now
          });
          
          // Update existing chats to belong to default session
          await db.update('chat_history', {'session_id': defaultSessionId}, where: 'session_id IS NULL');
        }
        if (oldVersion < 9) {
          try {
             await db.execute('ALTER TABLE chat_history ADD COLUMN image_path TEXT');
          } catch (e) {
            print('Column image_path might already exist: $e');
          }
        }
        if (oldVersion < 10) {
          // Upgrade to handle multiple users
          try { await db.execute('ALTER TABLE notes ADD COLUMN user_id TEXT'); } catch (_) {}
          try { await db.execute('ALTER TABLE chat_sessions ADD COLUMN user_id TEXT'); } catch (_) {}
          try { await db.execute('ALTER TABLE chat_history ADD COLUMN user_id TEXT'); } catch (_) {}
          
          // Update ai_settings to include user_id in primary key
          // This is tricky because you can't easily change PK in SQLite.
          // We'll rename, recreate, and copy.
          await db.execute('ALTER TABLE ai_settings RENAME TO ai_settings_old');
          await db.execute('''
            CREATE TABLE ai_settings (
              key TEXT,
              value TEXT,
              user_id TEXT,
              PRIMARY KEY (key, user_id)
            )
          ''');
          await db.execute('INSERT INTO ai_settings (key, value) SELECT key, value FROM ai_settings_old');
          await db.execute('DROP TABLE ai_settings_old');
        }
        if (oldVersion < 11) {
          try { await db.execute('ALTER TABLE notes ADD COLUMN password_hash TEXT'); } catch (_) {}
          try { await db.execute('ALTER TABLE notes ADD COLUMN is_pinned INTEGER DEFAULT 0'); } catch (_) {}
          try { await db.execute('ALTER TABLE notes ADD COLUMN is_vault INTEGER DEFAULT 0'); } catch (_) {}
          try { await db.execute("ALTER TABLE notes ADD COLUMN tags TEXT DEFAULT '[]'"); } catch (_) {}
        }
        if (oldVersion < 12) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS note_revisions (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              note_id INTEGER NOT NULL,
              title TEXT NOT NULL,
              content TEXT NOT NULL,
              label TEXT NOT NULL,
              saved_at TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 13) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS chunk_embeddings (
              source_type TEXT NOT NULL,
              source_id INTEGER NOT NULL,
              chunk_index INTEGER NOT NULL,
              content_hash TEXT NOT NULL,
              embedding BLOB NOT NULL,
              model TEXT NOT NULL,
              updated_at TEXT NOT NULL,
              user_id TEXT,
              PRIMARY KEY (source_type, source_id, chunk_index, model)
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS imported_documents (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              file_path TEXT NOT NULL,
              file_type TEXT NOT NULL,
              file_size INTEGER NOT NULL DEFAULT 0,
              sha256 TEXT NOT NULL,
              page_count INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL DEFAULT 'ready',
              error_message TEXT,
              created_at TEXT NOT NULL,
              user_id TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS document_chunks (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              doc_id INTEGER NOT NULL,
              page_or_sheet TEXT NOT NULL,
              heading TEXT,
              content TEXT NOT NULL,
              chunk_index INTEGER NOT NULL,
              FOREIGN KEY(doc_id) REFERENCES imported_documents(id) ON DELETE CASCADE
            )
          ''');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_document_chunks_doc_id ON document_chunks(doc_id)',
          );
        }
        if (oldVersion < 14) {
          try {
            await db.execute('ALTER TABLE chat_sessions ADD COLUMN space_id INTEGER');
          } catch (_) {}
          await db.execute('''
            CREATE TABLE IF NOT EXISTS research_spaces (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              description TEXT DEFAULT '',
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL,
              user_id TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS space_documents (
              space_id INTEGER NOT NULL,
              doc_id INTEGER NOT NULL,
              added_at TEXT NOT NULL,
              PRIMARY KEY (space_id, doc_id),
              FOREIGN KEY(space_id) REFERENCES research_spaces(id) ON DELETE CASCADE,
              FOREIGN KEY(doc_id) REFERENCES imported_documents(id) ON DELETE CASCADE
            )
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS space_memories (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              space_id INTEGER NOT NULL,
              session_id INTEGER,
              category TEXT NOT NULL DEFAULT 'fact',
              topic TEXT NOT NULL,
              content TEXT NOT NULL,
              created_at TEXT NOT NULL,
              user_id TEXT,
              FOREIGN KEY(space_id) REFERENCES research_spaces(id) ON DELETE CASCADE
            )
          ''');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_space_memories_space_id ON space_memories(space_id)',
          );
        }
        if (oldVersion < 15) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS session_summaries (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              session_id INTEGER NOT NULL,
              space_id INTEGER,
              level INTEGER NOT NULL DEFAULT 1,
              start_msg_id INTEGER NOT NULL,
              end_msg_id INTEGER NOT NULL,
              content TEXT NOT NULL,
              is_merged INTEGER NOT NULL DEFAULT 0,
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_session_summaries_session_id ON session_summaries(session_id)',
          );
        }
        if (oldVersion < 16) {
          final alters = [
            'ALTER TABLE notes ADD COLUMN collab_project_id TEXT',
            'ALTER TABLE notes ADD COLUMN share_note_id TEXT',
            'ALTER TABLE notes ADD COLUMN my_role TEXT',
            "ALTER TABLE notes ADD COLUMN share_default_role TEXT DEFAULT 'contributor'",
            'ALTER TABLE notes ADD COLUMN is_shared INTEGER DEFAULT 0',
          ];
          for (final sql in alters) {
            try {
              await db.execute(sql);
            } catch (_) {
              // Column may already exist on upgraded dev databases.
            }
          }
        }
      },
    );
  }


  Future<String?> _getCurrentUserId() async {
    final user = await AuthService().getCurrentUser();
    return user?.id;
  }

  Future<List<Note>> getAllNotes() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'deleted_at IS NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'updated_at DESC',
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }

  /// Get all notes including deleted ones (for sync purposes)
  Future<List<Note>> getAllNotesIncludingDeleted() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'updated_at DESC',
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }


  Future<Note?> getNoteById(int id) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'id = ?',
      whereArgs: [id],
    );

    if (maps.isEmpty) return null;
    return Note.fromJson(maps.first);
  }


  Future<int> upsertNote(Note note, {bool isSynced = false}) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final noteMap = {
      'id': note.id,
      'title': note.title,
      'content': note.content,
      'encrypted_content': note.encryptedContent,
      'created_at': note.createdAt.toUtc().toIso8601String(),
      'updated_at': note.updatedAt.toUtc().toIso8601String(),
      'is_synced': isSynced ? 1 : 0,
      'password': note.password,
      'password_hash': note.passwordHash,
      'deleted_at': note.deletedAt?.toUtc().toIso8601String(),
      'is_favorite': note.isFavorite ? 1 : 0,
      'is_pinned': note.isPinned ? 1 : 0,
      'is_vault': note.isVault ? 1 : 0,
      'tags': jsonEncode(note.tags),
      'user_id': note.userId ?? userId,
      'collab_project_id': note.collabProjectId,
      'share_note_id': note.shareNoteId,
      'my_role': note.myRole,
      'share_default_role': note.shareDefaultRole,
      'is_shared': note.isShared ? 1 : 0,
    };

    if (note.id != null) {

      final existing = await getNoteById(note.id!);
      if (existing != null) {
        await db.update(
          'notes',
          noteMap,
          where: 'id = ?',
          whereArgs: [note.id],
        );
        return note.id!;
      }
    }


    return await db.insert(
      'notes',
      noteMap,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }


  Future<void> deleteNote(int id) async {
    final db = await database;
    await db.delete(
      'notes',
      where: 'id = ?',
      whereArgs: [id],
    );
  }


  Future<List<Note>> getUnsyncedNotes() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'is_synced = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [0] : [0, userId],
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }




  Future<void> markAsSynced(int id) async {
    final db = await database;
    await db.update(
      'notes',
      {'is_synced': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }


  // === Trash Management Methods ===
  
  /// Get all deleted notes (in trash)
  Future<List<Note>> getDeletedNotes() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'deleted_at IS NOT NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'deleted_at DESC',
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }

  /// Soft delete a note (move to trash)
  Future<void> softDeleteNote(int id) async {
    final db = await database;
    final nowUtc = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'notes',
      {
        'deleted_at': nowUtc,
        'updated_at': nowUtc,
        'is_synced': 0, // Mark as unsynced to sync the deletion
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Restore a note from trash
  Future<void> restoreNote(int id) async {
    final db = await database;
    final nowUtc = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'notes',
      {
        'deleted_at': null,
        'updated_at': nowUtc,
        'is_synced': 0, // Mark as unsynced to sync the restoration
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Permanently delete a note (hard delete)
  Future<void> permanentDeleteNote(int id) async {
    final db = await database;
    await db.delete(
      'notes',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Permanently delete all notes in trash
  Future<void> permanentDeleteAllDeleted() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    await db.delete(
      'notes',
      where: 'deleted_at IS NOT NULL AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
    );
  }

  /// Get deleted notes older than specified days
  Future<List<Note>> getDeletedNotesOlderThan(int days) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final cutoffDate = DateTime.now().toUtc().subtract(Duration(days: days));
    
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'deleted_at IS NOT NULL AND deleted_at < ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [cutoffDate.toIso8601String()] : [cutoffDate.toIso8601String(), userId],
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }


  Future<void> clearAll() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    await db.delete(
      'notes',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
    );
  }

  /// Get only favorite notes (not deleted)
  Future<List<Note>> getFavoriteNotes() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'deleted_at IS NULL AND is_favorite = 1 AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'updated_at DESC',
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }

  /// Get only non-favorite notes (not deleted)
  Future<List<Note>> getNonFavoriteNotes() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'notes',
      where: 'deleted_at IS NULL AND (is_favorite = 0 OR is_favorite IS NULL) AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'updated_at DESC',
    );

    return maps.map((map) => Note.fromJson(map)).toList();
  }

  /// Toggle favorite status of a note
  Future<void> toggleFavorite(int id, bool isFavorite) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    
    final updateCount = await db.update(
      'notes',
      {
        'is_favorite': isFavorite ? 1 : 0,
        'updated_at': now,
        'is_synced': 0, // Mark as unsynced to sync the change
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    
    print('💾 Local DB: Updated $updateCount row(s)');
  }

  // === AI Settings Methods ===

  Future<void> saveAiSetting(String key, String value) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    await db.insert(
      'ai_settings',
      {'key': key, 'value': value, 'user_id': userId},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String?> getAiSetting(String key) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final List<Map<String, dynamic>> maps = await db.query(
      'ai_settings',
      where: 'key = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [key] : [key, userId],
    );
    if (maps.isEmpty) return null;
    return maps.first['value'] as String;
  }

  Future<void> deleteAiSetting(String key) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    await db.delete(
      'ai_settings',
      where: 'key = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [key] : [key, userId],
    );
  }

  // === Chat Session Methods ===

  Future<int> createChatSession(String title, {int? spaceId}) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    return await db.insert('chat_sessions', {
      'title': title,
      'created_at': DateTime.now().toIso8601String(),
      'user_id': userId,
      'space_id': spaceId,
    });
  }

  Future<List<Map<String, dynamic>>> getChatSessions({
    int? spaceId,
    bool filterBySpace = false,
  }) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final whereParts = <String>[
      'user_id ${userId == null ? 'IS NULL' : '= ?'}',
    ];
    final args = <Object?>[if (userId != null) userId];
    if (filterBySpace) {
      if (spaceId == null) {
        whereParts.add('space_id IS NULL');
      } else {
        whereParts.add('space_id = ?');
        args.add(spaceId);
      }
    }
    return await db.query(
      'chat_sessions',
      where: whereParts.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at DESC',
    );
  }

  Future<void> deleteChatSession(int sessionId) async {
    final db = await database;
    await db.delete(
      'chat_sessions',
      where: 'id = ?',
      whereArgs: [sessionId],
    );
    await db.delete(
      'chat_history',
      where: 'session_id = ?',
      whereArgs: [sessionId],
    );
    await deleteSummariesForSession(sessionId);
  }

  Future<void> renameChatSession(int sessionId, String newTitle) async {
    final db = await database;
    await db.update(
      'chat_sessions',
      {'title': newTitle},
      where: 'id = ?',
      whereArgs: [sessionId],
    );
  }

  // === Chat History Methods ===

  Future<void> addChatMessage(String role, String message, String model, {int? sessionId, String? imagePath}) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    await db.insert(
      'chat_history',
      {
        'session_id': sessionId,
        'role': role,
        'message': message,
        'timestamp': DateTime.now().toIso8601String(),
        'model_used': model,
        'image_path': imagePath,
        'user_id': userId,
      },
    );
  }

  Future<List<Map<String, dynamic>>> getChatHistory({int? sessionId}) async {
    final db = await database;
    if (sessionId != null) {
      return await db.query(
        'chat_history',
        where: 'session_id = ?',
        whereArgs: [sessionId],
        orderBy: 'id ASC',
      );
    }
    // Backward compatibility or get all (though usually we want by session)
    return await db.query(
      'chat_history',
      orderBy: 'id ASC',
    );
  }

  // Get recent messages for context (limited to last 10)
  Future<List<Map<String, dynamic>>> getRecentSessionMessages(int sessionId, {int limit = 10}) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'chat_history',
      where: 'session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'id DESC', // Get latest first
      limit: limit,
    );
    
    // Reverse to chronological order for AI context
    return maps.reversed.toList();
  }

  Future<void> clearChatHistory({int? sessionId}) async {
    final db = await database;
    if (sessionId != null) {
      await db.delete(
        'chat_history',
        where: 'session_id = ?',
        whereArgs: [sessionId],
      );
    } else {
      await db.delete('chat_history');
    }
  }

  // === Time Machine (Note Revisions) ===

  Future<void> saveNoteRevision(NoteRevision revision) async {
    final db = await database;
    await db.insert('note_revisions', {
      'note_id': revision.noteId,
      'title': revision.title,
      'content': revision.content,
      'label': revision.label,
      'saved_at': revision.savedAt.toIso8601String(),
    });
    // Keep at most 20 recent revisions per note
    await db.rawDelete('''
      DELETE FROM note_revisions
      WHERE note_id = ? AND id NOT IN (
        SELECT id FROM note_revisions WHERE note_id = ? ORDER BY id DESC LIMIT 20
      )
    ''', [revision.noteId, revision.noteId]);
  }

  Future<List<NoteRevision>> getNoteRevisions(int noteId) async {
    final db = await database;
    final rows = await db.query(
      'note_revisions',
      where: 'note_id = ?',
      whereArgs: [noteId],
      orderBy: 'id DESC',
    );
    return rows.map((r) => NoteRevision.fromJson(r)).toList();
  }

  // === Hybrid RAG Chunk Embeddings (Compact Float32 BLOB Cache) ===

  Future<void> upsertChunkEmbeddings(
    List<ChunkEmbeddingRecord> records,
  ) async {
    if (records.isEmpty) return;
    final db = await database;
    final userId = await _getCurrentUserId();
    final batch = db.batch();
    for (final rec in records) {
      batch.insert(
        'chunk_embeddings',
        {
          'source_type': rec.sourceType,
          'source_id': rec.sourceId,
          'chunk_index': rec.chunkIndex,
          'content_hash': rec.contentHash,
          'embedding': EmbeddingService.encodeVector(rec.vector),
          'model': rec.model,
          'updated_at': rec.updatedAt.toIso8601String(),
          'user_id': userId,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<Map<String, ChunkEmbeddingRecord>> getChunkEmbeddings({
    String? sourceType,
    String model = EmbeddingService.defaultModel,
  }) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final whereParts = <String>[
      'model = ?',
      'user_id ${userId == null ? 'IS NULL' : '= ?'}',
    ];
    final args = <Object?>[
      model,
      if (userId != null) userId,
    ];
    if (sourceType != null) {
      whereParts.add('source_type = ?');
      args.add(sourceType);
    }
    final rows = await db.query(
      'chunk_embeddings',
      where: whereParts.join(' AND '),
      whereArgs: args,
    );
    final result = <String, ChunkEmbeddingRecord>{};
    for (final row in rows) {
      final blob = row['embedding'];
      if (blob is! Uint8List || blob.isEmpty) continue;
      final rec = ChunkEmbeddingRecord(
        sourceType: (row['source_type'] ?? 'note').toString(),
        sourceId: (row['source_id'] as num).toInt(),
        chunkIndex: (row['chunk_index'] as num).toInt(),
        contentHash: (row['content_hash'] ?? '').toString(),
        vector: EmbeddingService.decodeVector(blob),
        model: (row['model'] ?? model).toString(),
        updatedAt: DateTime.tryParse((row['updated_at'] ?? '').toString()) ??
            DateTime.now(),
      );
      result[rec.key] = rec;
    }
    return result;
  }

  Future<void> deleteEmbeddingsForSource(String sourceType, int sourceId) async {
    final db = await database;
    await db.delete(
      'chunk_embeddings',
      where: 'source_type = ? AND source_id = ?',
      whereArgs: [sourceType, sourceId],
    );
  }

  // === Imported Documents (NotebookLM-Local) ===

  Future<ImportedDocument?> getImportedDocumentBySha256(String sha256Hex) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final rows = await db.query(
      'imported_documents',
      where: 'sha256 = ? AND user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [sha256Hex] : [sha256Hex, userId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ImportedDocument.fromMap(rows.first);
  }

  Future<int> insertImportedDocument(
    ImportedDocument doc,
    List<DocumentChunk> chunks,
  ) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    return await db.transaction((txn) async {
      final map = doc.toMap();
      map['user_id'] = doc.userId ?? userId;
      map.remove('id');
      final docId = await txn.insert('imported_documents', map);

      final batch = txn.batch();
      for (final chunk in chunks) {
        batch.insert('document_chunks', {
          'doc_id': docId,
          'page_or_sheet': chunk.pageOrSheet,
          'heading': chunk.heading,
          'content': chunk.content,
          'chunk_index': chunk.chunkIndex,
        });
      }
      await batch.commit(noResult: true);
      return docId;
    });
  }

  Future<List<ImportedDocument>> getAllImportedDocuments() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final rows = await db.query(
      'imported_documents',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'created_at DESC',
    );
    return rows.map(ImportedDocument.fromMap).toList();
  }

  Future<List<DocumentChunk>> getDocumentChunks(int docId) async {
    final db = await database;
    final rows = await db.query(
      'document_chunks',
      where: 'doc_id = ?',
      whereArgs: [docId],
      orderBy: 'chunk_index ASC',
    );
    return rows.map(DocumentChunk.fromMap).toList();
  }

  Future<List<DocumentChunk>> getAllDocumentChunks() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final rows = await db.rawQuery('''
      SELECT c.*
      FROM document_chunks c
      INNER JOIN imported_documents d ON d.id = c.doc_id
      WHERE d.status = 'ready' AND d.user_id ${userId == null ? 'IS NULL' : '= ?'}
      ORDER BY c.doc_id ASC, c.chunk_index ASC
    ''', userId == null ? [] : [userId]);
    return rows.map(DocumentChunk.fromMap).toList();
  }

  Future<void> deleteImportedDocument(int docId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('document_chunks', where: 'doc_id = ?', whereArgs: [docId]);
      await txn.delete(
        'chunk_embeddings',
        where: 'source_type = ? AND source_id = ?',
        whereArgs: ['doc', docId],
      );
      await txn.delete('imported_documents', where: 'id = ?', whereArgs: [docId]);
    });
  }

  // === Research Spaces (Multi-Thread Workspaces + Self-Learning Notebook) ===

  Future<int> createResearchSpace(String title, {String description = ''}) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final now = DateTime.now().toIso8601String();
    return await db.insert('research_spaces', {
      'title': title.trim(),
      'description': description.trim(),
      'created_at': now,
      'updated_at': now,
      'user_id': userId,
    });
  }

  Future<List<ResearchSpace>> getAllResearchSpaces() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    final rows = await db.query(
      'research_spaces',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
      orderBy: 'updated_at DESC',
    );
    return rows.map(ResearchSpace.fromMap).toList();
  }

  Future<void> deleteResearchSpace(int spaceId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('space_documents', where: 'space_id = ?', whereArgs: [spaceId]);
      await txn.delete('space_memories', where: 'space_id = ?', whereArgs: [spaceId]);
      // Detach chat sessions back to general space rather than losing history
      await txn.update(
        'chat_sessions',
        {'space_id': null},
        where: 'space_id = ?',
        whereArgs: [spaceId],
      );
      await txn.delete('research_spaces', where: 'id = ?', whereArgs: [spaceId]);
    });
  }

  Future<void> attachDocumentToSpace(int spaceId, int docId) async {
    final db = await database;
    await db.insert(
      'space_documents',
      {
        'space_id': spaceId,
        'doc_id': docId,
        'added_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> detachDocumentFromSpace(int spaceId, int docId) async {
    final db = await database;
    await db.delete(
      'space_documents',
      where: 'space_id = ? AND doc_id = ?',
      whereArgs: [spaceId, docId],
    );
  }

  Future<Set<int>> getDocumentIdsForSpace(int spaceId) async {
    final db = await database;
    final rows = await db.query(
      'space_documents',
      columns: ['doc_id'],
      where: 'space_id = ?',
      whereArgs: [spaceId],
    );
    return rows.map((r) => (r['doc_id'] as num).toInt()).toSet();
  }

  Future<int> addSpaceMemory(SpaceMemoryEntry entry) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    // Deduplicate identical topic+content in same space
    final existing = await db.query(
      'space_memories',
      where: 'space_id = ? AND lower(topic) = ? AND lower(content) = ?',
      whereArgs: [
        entry.spaceId,
        entry.topic.trim().toLowerCase(),
        entry.content.trim().toLowerCase(),
      ],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return (existing.first['id'] as num).toInt();
    }
    return await db.insert('space_memories', {
      'space_id': entry.spaceId,
      'session_id': entry.sessionId,
      'category': entry.category,
      'topic': entry.topic.trim(),
      'content': entry.content.trim(),
      'created_at': entry.createdAt.toIso8601String(),
      'user_id': entry.userId ?? userId,
    });
  }

  Future<List<SpaceMemoryEntry>> getSpaceMemories(int spaceId) async {
    final db = await database;
    final rows = await db.query(
      'space_memories',
      where: 'space_id = ?',
      whereArgs: [spaceId],
      orderBy: 'created_at DESC',
    );
    return rows.map(SpaceMemoryEntry.fromMap).toList();
  }

  Future<void> deleteSpaceMemory(int memoryId) async {
    final db = await database;
    await db.delete('space_memories', where: 'id = ?', whereArgs: [memoryId]);
  }

  /// Fetches messages across sibling threads inside the same Research Space
  /// (excluding [excludeSessionId] if provided) for cross-thread Agentic RAG.
  Future<List<Map<String, dynamic>>> getSiblingThreadMessages({
    required int spaceId,
    int? excludeSessionId,
    int limit = 200,
  }) async {
    final db = await database;
    final whereParts = <String>['s.space_id = ?'];
    final args = <Object?>[spaceId];
    if (excludeSessionId != null) {
      whereParts.add('h.session_id != ?');
      args.add(excludeSessionId);
    }
    args.add(limit);
    return await db.rawQuery('''
      SELECT h.id, h.session_id, s.title AS session_title, h.role, h.message, h.timestamp
      FROM chat_history h
      INNER JOIN chat_sessions s ON s.id = h.session_id
      WHERE ${whereParts.join(' AND ')}
      ORDER BY h.id DESC
      LIMIT ?
    ''', args);
  }

  // === Hierarchical Rolling Summaries (Never deletes chat_history) ===

  Future<int> insertSessionSummary(SessionSummary summary) async {
    final db = await database;
    final map = summary.toMap()..remove('id');
    return await db.insert('session_summaries', map);
  }

  Future<List<SessionSummary>> getActiveSessionSummaries(int sessionId) async {
    final db = await database;
    final rows = await db.query(
      'session_summaries',
      where: 'session_id = ? AND is_merged = 0',
      whereArgs: [sessionId],
      orderBy: 'level DESC, start_msg_id ASC',
    );
    return rows.map(SessionSummary.fromMap).toList();
  }

  Future<void> markSummariesMerged(List<int> summaryIds) async {
    if (summaryIds.isEmpty) return;
    final db = await database;
    final placeholders = List.filled(summaryIds.length, '?').join(',');
    await db.rawUpdate(
      'UPDATE session_summaries SET is_merged = 1 WHERE id IN ($placeholders)',
      summaryIds,
    );
  }

  Future<int> getMaxSummarizedMsgId(int sessionId) async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COALESCE(MAX(end_msg_id), 0) AS max_id FROM session_summaries WHERE session_id = ?',
      [sessionId],
    );
    if (rows.isEmpty) return 0;
    return (rows.first['max_id'] as num?)?.toInt() ?? 0;
  }

  Future<void> deleteSummariesForSession(int sessionId) async {
    final db = await database;
    await db.delete(
      'session_summaries',
      where: 'session_id = ?',
      whereArgs: [sessionId],
    );
  }

  /// Fetches verbatim messages in a session starting from [startMsgId] for exact recall.
  Future<List<Map<String, dynamic>>> getChatMessagesRange({
    required int sessionId,
    required int startMsgId,
    int count = 10,
  }) async {
    final db = await database;
    return await db.query(
      'chat_history',
      where: 'session_id = ? AND id >= ?',
      whereArgs: [sessionId, startMsgId],
      orderBy: 'id ASC',
      limit: count.clamp(1, 25),
    );
  }
}
