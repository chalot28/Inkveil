import 'local_database_service.dart';
import 'turso_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'dart:async';
import 'dart:io';

/// Service to automatically cleanup old deleted notes
class CleanupService {
  final LocalDatabaseService _localDb = LocalDatabaseService();
  final TursoService _tursoService = TursoService();

  /// Cleanup deleted notes older than the specified number of days
  /// Runs in background without blocking UI
  Future<void> cleanupOldDeletedNotes({int days = 30}) async {
    try {
      print('🗑️ Starting auto-cleanup for notes deleted over $days days ago...');
      
      // Get old deleted notes from local database
      final oldNotes = await _localDb.getDeletedNotesOlderThan(days);
      
      if (oldNotes.isEmpty) {
        print('✅ No old deleted notes to cleanup');
        return;
      }

      print('📋 Found ${oldNotes.length} notes to permanently delete');

      // Delete from local database first
      for (final note in oldNotes) {
        if (note.id != null) {
          await _localDb.permanentDeleteNote(note.id!);
          print('   ✓ Deleted note ID ${note.id} from local DB');
        }
      }

      // Try to delete from server (don't wait, don't block on errors)
      _tursoService.cleanupOldDeletedNotes(days).then((_) {
        print('✅ Server cleanup completed');
      }).catchError((e) {
        print('⚠️ Server cleanup error (non-critical): $e');
      });

      print('✅ Auto-cleanup completed: ${oldNotes.length} notes permanently deleted');
    } catch (e) {
      print('⚠️ Cleanup error: $e');
      // Don't rethrow - cleanup failure shouldn't crash the app
    }
  }

  /// Cleanup chat images older than specified days
  Future<void> cleanupOldChatImages({int days = 5}) async {
    try {
      print('🗑️ Starting cleanup for chat images older than $days days...');
      final appDir = await getApplicationSupportDirectory();
      final chatImagesDir = Directory(p.join(appDir.path, 'chat_images'));
      
      if (!await chatImagesDir.exists()) {
         print('✅ Chat images directory does not exist yet.');
         return;
      }

      final cutoffDate = DateTime.now().subtract(Duration(days: days));
      int deletedCount = 0;

      await for (final entity in chatImagesDir.list()) {
        if (entity is File) {
          final stats = await entity.stat();
          if (stats.modified.isBefore(cutoffDate)) {
             try {
               await entity.delete();
               deletedCount++;
             } catch (e) {
               print('   Could not delete file ${entity.path}: $e');
             }
          }
        }
      }
      
      print('✅ Chat image cleanup completed: $deletedCount images deleted');
    } catch (e) {
      print('⚠️ Chat image cleanup error: $e');
    }
  }

  /// Check and cleanup on app start (silent background task)
  Future<void> cleanupOnAppStart() async {
    // Run in background without await
    Future.delayed(const Duration(seconds: 2), () {
      cleanupOldDeletedNotes();
      cleanupOldChatImages(days: 5);
    });
  }
}
