import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/note.dart';
import '../services/encryption_service.dart';
import '../services/sync_service.dart';
import '../widgets/rich_text_preview.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../services/auth_service.dart';
import 'quill_editor_screen.dart';

class FavoritesScreen extends StatefulWidget {
  const FavoritesScreen({super.key});

  @override
  State<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  final SyncService _syncService = SyncService();
  List<Note> _favoriteNotes = [];
  bool _isLoading = true;
  final AuthService _authService = AuthService();

  @override
  void initState() {
    super.initState();
    _authService.addListener(_loadFavoriteNotesAndSync);
    _loadFavoriteNotesAndSync();
  }

  @override
  void dispose() {
    _authService.removeListener(_loadFavoriteNotesAndSync);
    super.dispose();
  }

  Future<void> _loadFavoriteNotesAndSync() async {
    // Show loading initially only if we have no data
    if (_favoriteNotes.isEmpty) {
      setState(() => _isLoading = true);
    }

    try {
      // 1. Load local data first
      final localNotes = await _syncService.getFavoriteNotes();
      if (!mounted) return;
      setState(() {
        _favoriteNotes = localNotes;
        _isLoading = false;
      });

      // 2. Sync with server
      final syncResult = await _syncService.syncAll();

      if (syncResult.success && mounted) {
        // 3. Reload local data after sync
        final updatedNotes = await _syncService.getFavoriteNotes();
        setState(() {
          _favoriteNotes = updatedNotes;
        });
        
        if (syncResult.changesCount > 0) {
          AppSnackBar.success(context, syncResult.message);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        // Only show error if we have no data, otherwise just log it
        if (_favoriteNotes.isEmpty) {
          print('Error loading favorite notes: $e');
        }
      }
    }
  }

  Future<void> _unfavoriteNote(Note note) async {
    if (note.id == null) return;
    
    final success = await _syncService.toggleFavorite(note.id!, false);
    if (success) {
      _loadFavoriteNotesAndSync();
      if (mounted) {
        AppSnackBar.success(context, 'Đã bỏ yêu thích');
      }
    }
  }

  void _navigateToEditor({Note? note}) async {
    if (note != null && note.isLocked) {
      final unlocked = await _showUnlockDialog(note);
      if (!unlocked || !mounted) return;
    }

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => QuillEditorScreen(note: note),
      ),
    );

    if (result == true && mounted) {
      _loadFavoriteNotesAndSync();
    }
  }

  Future<bool> _showUnlockDialog(Note note) async {
    final passwordController = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Ghi chú đã khóa'),
        content: TextField(
          controller: passwordController,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Mật khẩu',
            hintText: 'Nhập mật khẩu để mở',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () {
              final input = passwordController.text;
              final validHash = note.passwordHash != null &&
                  PasswordHasher.verifyPassword(input, note.passwordHash!);
              final validLegacy = note.password != null && input == note.password;
              if (validHash || validLegacy) {
                Navigator.pop(context, true);
              } else {
                AppSnackBar.error(context, 'Mật khẩu không đúng');
              }
            },
            child: const Text('Mở khóa'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Yêu Thích'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadFavoriteNotesAndSync,
            tooltip: 'Làm mới',
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: M3ELoadingIndicator(
          size: 46,
          contained: true,
          label: 'Đang đồng bộ...',
        ),
      );
    }

    if (_favoriteNotes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.star_outline,
              size: 64,
              color: Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              'Chưa có ghi chú yêu thích',
              style: TextStyle(
                fontSize: 18,
                color: Colors.grey[600],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              !kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
                  ? 'Nhấn biểu tượng ngôi sao trên ghi chú để thêm vào yêu thích'
                  : 'Vuốt sang trái ghi chú để thêm vào yêu thích',
              style: TextStyle(color: Colors.grey[500]),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadFavoriteNotesAndSync,
      child: ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: _favoriteNotes.length,
        itemBuilder: (context, index) {
          final note = _favoriteNotes[index];
          return _buildFavoriteCard(note);
        },
      ),
    );
  }

  Widget _buildFavoriteCard(Note note) {
    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    return Dismissible(
      key: Key('favorite_${note.id}'),
      direction: DismissDirection.endToStart,
      onDismissed: (direction) {
        _unfavoriteNote(note);
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: Colors.grey[600],
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.star_outline, color: Colors.white, size: 32),
            SizedBox(height: 4),
            Text(
              'Bỏ yêu thích',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        child: ListTile(
          leading: const Icon(
            Icons.star,
            color: Colors.amber,
          ),
          title: Text(
            note.title.isEmpty ? 'Không có tiêu đề' : note.title,
            style: const TextStyle(fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (note.password != null && note.password!.isNotEmpty)
                Icon(
                  Icons.lock_outline,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (note.content.isNotEmpty) ...[
                const SizedBox(height: 4),
                Builder(
                  builder: (context) {
                    String previewText = note.content;

                    if (note.password != null && note.password!.isNotEmpty) {
                      previewText = '***';
                    } else if (note.content.trim().startsWith('[')) {
                      try {
                        final List<dynamic> json = jsonDecode(note.content);
                        final buffer = StringBuffer();
                        for (final op in json) {
                          if (op['insert'] is String) {
                            buffer.write(op['insert']);
                          }
                        }
                        previewText = buffer.toString().trim();
                      } catch (e) {
                        // ignore error
                      }
                    }
                    
                    return RichTextPreview(
                      content: previewText,
                      maxLines: 2,
                    );
                  }
                ),
              ],
              const SizedBox(height: 4),
              Text(
                'Cập nhật: ${dateFormat.format(note.updatedAt)}',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey[500],
                ),
              ),
            ],
          ),
          isThreeLine: true,
          onTap: () => _navigateToEditor(note: note),
        ),
      ),
    );
  }
}
