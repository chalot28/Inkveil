import 'package:connectivity_plus/connectivity_plus.dart';
import '../models/note.dart';
import 'local_database_service.dart';
import 'turso_service.dart';
import 'sync_metadata.dart';
import 'encryption_service.dart';
import 'auth_service.dart';
import 'payload_codec.dart';
import 'sync_policy.dart';

class SyncService {
  final LocalDatabaseService _localDb = LocalDatabaseService();
  final TursoService _tursoService = TursoService();
  final Connectivity _connectivity = Connectivity();
  final EncryptionService _encryptionService = EncryptionService();
  final AuthService _authService = AuthService();
  static Future<SyncResult>? _activeSyncFuture;


  Future<bool> hasInternetConnection() async {
    final connectivityResult = await _connectivity.checkConnectivity();
    return connectivityResult.contains(ConnectivityResult.mobile) ||
        connectivityResult.contains(ConnectivityResult.wifi) ||
        connectivityResult.contains(ConnectivityResult.ethernet);
  }


  Future<SyncResult> syncAll() async {
    final inFlight = _activeSyncFuture;
    if (inFlight != null) {
      print('⏳ Sync đang chạy — chờ hoàn tất thay vì chạy chồng');
      return await inFlight;
    }

    final future = _runSyncAll();
    _activeSyncFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_activeSyncFuture, future)) {
        _activeSyncFuture = null;
      }
    }
  }

  Future<SyncResult> _runSyncAll() async {
    print('🔄 Bắt đầu đồng bộ thông minh (có mã hóa)...');
    
    // Check if user is logged in
    if (!_authService.isLoggedIn) {
      print('❌ Không thể đồng bộ: Chưa đăng nhập');
      return SyncResult(
        success: false,
        message: 'Vui lòng đăng nhập để đồng bộ dữ liệu',
        changesCount: 0,
      );
    }
    
    final hasInternet = await hasInternetConnection();
    if (!hasInternet) {
      print('❌ Không có kết nối mạng');
      return SyncResult(
        success: false, 
        message: 'Offline',
        changesCount: 0,
      );
    }

    try {
      final startTime = DateTime.now();
      await SyncMetadata.saveSyncStatus('Đang đồng bộ...');
      
      // Ensure DB is initialized (will skip if already done)
      await _tursoService.initializeDatabase();


      final serverNotesRaw = await _tursoService.getAllNotesIncludingDeleted();
      final localNotes = await _localDb.getAllNotesIncludingDeleted();


      print('📊 Server: ${serverNotesRaw.length} notes, Local: ${localNotes.length} notes');


      final changes = _analyzeChanges(localNotes, serverNotesRaw);
      
      print('📈 Phân tích:');
      print('   - Tải về: ${changes.toDownload.length}');
      print('   - Upload: ${changes.toUpload.length}');
      print('   - Conflict: ${changes.conflicts.length}');
      print('   - Giống nhau: ${changes.unchanged.length}');

      int totalChanges = 0;


      for (final serverNote in changes.toDownload) {
        final encryptedContent = serverNote.content;
        String decryptedContent;
        try {
          final rawDecrypted = await _encryptionService.decrypt(encryptedContent);
          decryptedContent = PayloadCodec.decompress(rawDecrypted);
        } on CryptoAuthenticationException catch (e) {
          print('⚠️ Decryption failed for note #${serverNote.id}: $e');
          continue;
        } on FormatException catch (e) {
          print('⚠️ Decompression integrity failed for note #${serverNote.id}: $e');
          continue;
        }

        final noteToSave = serverNote.copyWith(
          content: decryptedContent,
          encryptedContent: encryptedContent,
        );

        await _localDb.upsertNote(noteToSave, isSynced: true);
        totalChanges++;
      }


      for (final localNote in changes.toUpload) {
        if (!SyncPolicy.isNoteAllowedForCloudSync(localNote)) {
          print('🔒 Skipping local-only Vault note #${localNote.id} from cloud upload');
          continue;
        }
        if (PayloadCodec.containsImageContent(localNote.title) ||
            PayloadCodec.containsImageContent(localNote.content)) {
          print('🖼️ Skipping note #${localNote.id}: cloud sync is text-only (no images)');
          continue;
        }
        Note noteToUpload = localNote;
        if (noteToUpload.encryptedContent == null || noteToUpload.encryptedContent!.isEmpty) {
           final compressed = PayloadCodec.compress(noteToUpload.content);
           final encrypted = await _encryptionService.encrypt(compressed);
           noteToUpload = noteToUpload.copyWith(encryptedContent: encrypted);
           await _localDb.upsertNote(noteToUpload, isSynced: false); 
        }

        // Use upsertNote to handle both new and existing notes
        print('📤 Uploading note #${localNote.id} (deleted_at: ${noteToUpload.deletedAt})');
        final success = await _tursoService.upsertNote(noteToUpload);
        if (success) {
          await _localDb.markAsSynced(localNote.id!);
          print('✅ Uploaded note #${localNote.id}');
          totalChanges++;
        } else {
          print('❌ Failed to upload note #${localNote.id}');
        }
      }


      for (final conflict in changes.conflicts) {
        final localNote = conflict['local'] as Note;
        final serverNote = conflict['server'] as Note;

        if (localNote.updatedAt.toUtc().isAfter(serverNote.updatedAt.toUtc())) {
          if (!SyncPolicy.isNoteAllowedForCloudSync(localNote)) {
            print('🔒 Skipping local-only Vault conflict #${localNote.id} from cloud upload');
            continue;
          }
          if (PayloadCodec.containsImageContent(localNote.title) ||
              PayloadCodec.containsImageContent(localNote.content)) {
            print('🖼️ Skipping conflict #${localNote.id}: cloud sync is text-only (no images)');
            continue;
          }
          // Local mới hơn - upload lên server
          print('📝 Conflict #${localNote.id}: Local mới hơn, upload');
          
          Note noteToUpload = localNote;
          if (noteToUpload.encryptedContent == null) {
             final compressed = PayloadCodec.compress(noteToUpload.content);
             final encrypted = await _encryptionService.encrypt(compressed);
             noteToUpload = noteToUpload.copyWith(encryptedContent: encrypted);
             await _localDb.upsertNote(noteToUpload, isSynced: false);
          }

          final uploaded = await _tursoService.updateNote(noteToUpload);
          if (uploaded) {
            await _localDb.markAsSynced(localNote.id!);
          } else {
            print('❌ Failed to upload conflict note #${localNote.id}');
            continue;
          }
        } else {
          // Server mới hơn - tải về và giải mã
          print('☁️  Conflict #${serverNote.id}: Server mới hơn, download');
          
          final encryptedContent = serverNote.content;
          String decryptedContent;
          try {
            final rawDecrypted = await _encryptionService.decrypt(encryptedContent);
            decryptedContent = PayloadCodec.decompress(rawDecrypted);
          } on CryptoAuthenticationException catch (e) {
            print('⚠️ Conflict decryption failed for note #${serverNote.id}: $e');
            continue;
          } on FormatException catch (e) {
            print('⚠️ Conflict decompression integrity failed for note #${serverNote.id}: $e');
            continue;
          }

          final noteToSave = serverNote.copyWith(
            content: decryptedContent,
            encryptedContent: encryptedContent,
          );
          
          await _localDb.upsertNote(noteToSave, isSynced: true);
        }
        totalChanges++;
      }


      await SyncMetadata.saveLastSyncTime(DateTime.now());
      await SyncMetadata.saveSyncStatus(
        totalChanges > 0 
          ? 'Đã đồng bộ $totalChanges thay đổi' 
          : 'Dữ liệu đã cập nhật'
      );

      final duration = DateTime.now().difference(startTime);
      print('✅ Đồng bộ xong trong ${duration.inMilliseconds}ms');

      return SyncResult(
        success: true,
        message: totalChanges > 0 
          ? 'Đã đồng bộ $totalChanges thay đổi' 
          : 'Dữ liệu đã cập nhật',
        changesCount: totalChanges,
      );
    } catch (e) {
      print('❌ Lỗi đồng bộ: $e');
      await SyncMetadata.saveSyncStatus('Lỗi đồng bộ');
      return SyncResult(
        success: false, 
        message: 'Lỗi: $e',
        changesCount: 0,
      );
    }
  }


  SyncChanges _analyzeChanges(List<Note> localNotes, List<Note> serverNotes) {
    final Map<int, Note> localMap = {
      for (var note in localNotes) 
        if (note.id != null) note.id!: note
    };
    final Map<int, Note> serverMap = {
      for (var note in serverNotes) 
        if (note.id != null) note.id!: note
    };

    final toDownload = <Note>[];
    final toUpload = <Note>[];
    final conflicts = <Map<String, Note>>[];
    final unchanged = <Note>[];

    // Kiểm tra từng note trên server
    for (final serverNote in serverNotes) {
      if (serverNote.id == null) continue;
      
      final localNote = localMap[serverNote.id!];
      
      if (localNote == null) {
        // Note chỉ có trên server - tải về
        toDownload.add(serverNote);
      } else {
        // Note có cả 2 bên - so sánh updated_at và deleted_at
        final localTime = localNote.updatedAt;
        final serverTime = serverNote.updatedAt;
        final localDeleted = localNote.deletedAt;
        final serverDeleted = serverNote.deletedAt;
        
        // Check if metadata and content are genuinely identical
        if (localTime.isAtSameMomentAs(serverTime) &&
            _areDatesEqual(localDeleted, serverDeleted) &&
            localNote.title == serverNote.title &&
            localNote.content == serverNote.content &&
            localNote.encryptedContent == serverNote.encryptedContent &&
            localNote.isFavorite == serverNote.isFavorite &&
            localNote.isPinned == serverNote.isPinned &&
            _areTagsEqual(localNote.tags, serverNote.tags)) {
            // Completely identical - no sync needed
            unchanged.add(serverNote);
        } else {
           // Different timestamp, metadata, or content - conflict
           conflicts.add({
            'local': localNote,
            'server': serverNote,
           });
        }
      }
    }

    // Kiểm tra note chỉ có ở local
    for (final localNote in localNotes) {
      if (localNote.id == null) continue;
      
      if (!serverMap.containsKey(localNote.id!)) {
        // Note chỉ có ở local - upload lên server
        toUpload.add(localNote);
      }
    }

    return SyncChanges(
      toDownload: toDownload,
      toUpload: toUpload,
      conflicts: conflicts,
      unchanged: unchanged,
    );
  }


  /// Helper method to compare nullable DateTime values
  bool _areDatesEqual(DateTime? date1, DateTime? date2) {
    if (date1 == null && date2 == null) return true;
    if (date1 == null || date2 == null) return false;
    return date1.isAtSameMomentAs(date2);
  }

  /// Helper method to compare two tag lists for order-independent equality.
  bool _areTagsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    final setB = b.toSet();
    return setA.length == setB.length && setA.containsAll(setB);
  }

  /// Helper to sync single note to server
  Future<NoteSaveResult> _syncNoteToServer(Note noteWithId, int localId, bool isNew) async {
    if (!SyncPolicy.isNoteAllowedForCloudSync(noteWithId)) {
      return NoteSaveResult(
        success: true,
        id: localId,
        isSynced: false,
        message: 'Đã lưu cục bộ (Vault không đồng bộ lên cloud)',
      );
    }
    if (!_authService.isLoggedIn) {
      return NoteSaveResult(
        success: true,
        id: localId,
        isSynced: false,
        message: 'Đã lưu cục bộ (chưa đăng nhập)',
      );
    }
    if (PayloadCodec.containsImageContent(noteWithId.title) ||
        PayloadCodec.containsImageContent(noteWithId.content)) {
      return NoteSaveResult(
        success: true,
        id: localId,
        isSynced: false,
        message: 'Đã lưu cục bộ (cloud sync chỉ hỗ trợ văn bản)',
      );
    }
    try {
      final serverSuccess = await _tursoService.upsertNote(noteWithId);
      if (serverSuccess) {
        await _localDb.markAsSynced(localId);
        print('☁️  Đã sync lên server: ID=$localId');
      }

      return NoteSaveResult(
        success: true,
        id: localId,
        isSynced: serverSuccess,
        message: serverSuccess ? 'Đã lưu và đồng bộ' : 'Đã lưu local, sẽ sync sau',
      );
    } catch (e) {
      print('⚠️  Không thể sync lên server: $e');
      return NoteSaveResult(
        success: true,
        id: localId,
        isSynced: false,
        message: 'Đã lưu local, sẽ sync sau',
      );
    }
  }


  Future<NoteSaveResult> saveNote(
    Note note, {
    bool isNew = false,
    bool waitForSync = true,
    bool syncToCloud = true,
  }) async {
    try {
      final compressed = PayloadCodec.compress(note.content);
      final encryptedContent = await _encryptionService.encrypt(compressed);
      final noteToSave = note.copyWith(encryptedContent: encryptedContent);

      final localId = await _localDb.upsertNote(noteToSave, isSynced: false);
      print('💾 Đã lưu local: ID=$localId');

      if (!syncToCloud) {
        return NoteSaveResult(
          success: true,
          id: localId,
          isSynced: false,
          message: 'Đã lưu cục bộ',
        );
      }

      // Cập nhật ID cho object nếu là mới
      final noteWithId = noteToSave.copyWith(id: localId);

      final hasInternet = await hasInternetConnection();
      
      if (hasInternet) {
        final syncFuture = _syncNoteToServer(noteWithId, localId, isNew);
        
        if (waitForSync) {
          return await syncFuture;
        } else {
          // Fire and forget
          syncFuture.ignore();
          return NoteSaveResult(
            success: true,
            id: localId,
            isSynced: false, // Chưa biết
            message: 'Đang đồng bộ ngầm...',
          );
        }
      } else {
        print('📵 Offline - chỉ lưu local');
        return NoteSaveResult(
          success: true,
          id: localId,
          isSynced: false,
          message: 'Đã lưu offline',
        );
      }
    } catch (e) {
      print('❌ Lỗi lưu note: $e');
      return NoteSaveResult(
        success: false,
        message: 'Lỗi: $e',
      );
    }
  }



  Future<bool> deleteNote(int id) async {
    try {
      print('🗑️  Deleting note #$id...');
      // Soft delete in local DB
      await _localDb.softDeleteNote(id);
      print('✅ Local soft delete completed');

      // Try to sync to server
      if (await hasInternetConnection()) {
        print('🌐 Syncing delete to server...');
        final success = await _tursoService.softDeleteNote(id);
        if (success) {
          await _localDb.markAsSynced(id);
          print('✅ Server soft delete completed');
        } else {
          print('⚠️  Server soft delete failed, will retry on next sync');
        }
      } else {
        print('📵 Offline - delete will sync later');
      }

      return true;
    } catch (e) {
      print('❌ Error in deleteNote: $e');
      return false;
    }
  }

  /// Get all deleted notes (in trash)
  Future<List<Note>> getDeletedNotes() async {
    return await _localDb.getDeletedNotes();
  }

  /// Restore a note from trash
  Future<bool> restoreNote(int id) async {
    try {
      print('♻️  Restoring note #$id...');
      // Restore in local DB
      await _localDb.restoreNote(id);
      print('✅ Local restore completed');

      // Try to sync to server
      if (await hasInternetConnection()) {
        print('🌐 Syncing restore to server...');
        final success = await _tursoService.restoreNote(id);
        if (success) {
          await _localDb.markAsSynced(id);
          print('✅ Server restore completed');
        } else {
          print('⚠️  Server restore failed, will retry on next sync');
        }
      } else {
        print('📵 Offline - restore will sync later');
      }

      return true;
    } catch (e) {
      print('❌ Error in restoreNote: $e');
      return false;
    }
  }

  /// Permanently delete a note
  Future<bool> permanentDeleteNote(int id) async {
    try {
      // Delete from local DB
      await _localDb.permanentDeleteNote(id);

      // Try to delete from server
      if (await hasInternetConnection()) {
        await _tursoService.permanentDeleteNote(id);
      }

      return true;
    } catch (e) {
      print('Error in permanentDeleteNote: $e');
      return false;
    }
  }

  /// Permanently delete all notes in trash
  Future<bool> permanentDeleteAllDeleted() async {
    try {
      print('🗑️ Permanently deleting ALL items in trash...');
      // Delete from local DB
      await _localDb.permanentDeleteAllDeleted();

      // Try to delete from server
      if (await hasInternetConnection()) {
        await _tursoService.permanentDeleteAllDeleted();
      }

      return true;
    } catch (e) {
      print('Error in permanentDeleteAllDeleted: $e');
      return false;
    }
  }

  Future<List<Note>> getAllNotes() async {
    return await _localDb.getAllNotes();
  }

  /// Get only favorite notes
  Future<List<Note>> getFavoriteNotes() async {
    return await _localDb.getFavoriteNotes();
  }

  /// Get only non-favorite notes
  Future<List<Note>> getNonFavoriteNotes() async {
    return await _localDb.getNonFavoriteNotes();
  }

  /// Toggle favorite status with sync
  Future<bool> toggleFavorite(int id, bool isFavorite) async {
    try {
      print('⭐ Toggling favorite for note #$id to $isFavorite');
      // Update local DB
      await _localDb.toggleFavorite(id, isFavorite);
      print('✅ Local DB updated successfully');

      // Try to sync to server
      if (await hasInternetConnection()) {
        print('🌐 Internet available, syncing to server...');
        final success = await _tursoService.toggleFavorite(id, isFavorite);
        if (success) {
          await _localDb.markAsSynced(id);
          print('✅ Server sync completed');
        } else {
          print('⚠️  Server sync failed');
        }
      } else {
        print('📵 Offline - will sync later');
      }

      return true;
    } catch (e) {
      print('❌ Error in toggleFavorite: $e');
      return false;
    }
  }
}



class SyncChanges {
  final List<Note> toDownload;
  final List<Note> toUpload;
  final List<Map<String, Note>> conflicts;
  final List<Note> unchanged;

  SyncChanges({
    required this.toDownload,
    required this.toUpload,
    required this.conflicts,
    required this.unchanged,
  });
}

class SyncResult {
  final bool success;
  final String message;
  final int changesCount;

  SyncResult({
    required this.success, 
    required this.message,
    required this.changesCount,
  });
}

class NoteSaveResult {
  final bool success;
  final int? id;
  final bool isSynced;
  final String? message;

  NoteSaveResult({
    required this.success,
    this.id,
    this.isSynced = false,
    this.message,
  });
}
