import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart';
import '../models/note.dart';
import '../models/note_revision.dart';
import 'auth_service.dart';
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
      version: 12,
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
            user_id TEXT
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
            user_id TEXT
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
      'created_at': note.createdAt.toIso8601String(),
      'updated_at': note.updatedAt.toIso8601String(),
      'is_synced': isSynced ? 1 : 0,
      'password': note.password,
      'deleted_at': note.deletedAt?.toIso8601String(),
      'is_favorite': note.isFavorite ? 1 : 0,
      'user_id': note.userId ?? userId,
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
    await db.update(
      'notes',
      {
        'deleted_at': DateTime.now().toIso8601String(),
        'is_synced': 0, // Mark as unsynced to sync the deletion
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Restore a note from trash
  Future<void> restoreNote(int id) async {
    final db = await database;
    await db.update(
      'notes',
      {
        'deleted_at': null,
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
    final cutoffDate = DateTime.now().subtract(Duration(days: days));
    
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
    final now = DateTime.now().toIso8601String();
    
    print('💾 Local DB: Updating note #$id - is_favorite=$isFavorite, updated_at=$now');
    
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

  Future<int> createChatSession(String title) async {
    final db = await database;
    final userId = await _getCurrentUserId();
    return await db.insert('chat_sessions', {
      'title': title,
      'created_at': DateTime.now().toIso8601String(),
      'user_id': userId,
    });
  }

  Future<List<Map<String, dynamic>>> getChatSessions() async {
    final db = await database;
    final userId = await _getCurrentUserId();
    return await db.query(
      'chat_sessions',
      where: 'user_id ${userId == null ? 'IS NULL' : '= ?'}',
      whereArgs: userId == null ? [] : [userId],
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
}
