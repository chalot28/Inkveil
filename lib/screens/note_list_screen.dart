import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/note.dart';
import '../models/note_template.dart';
import '../services/auth_service.dart';
import '../services/biometric_service.dart';
import '../services/encryption_service.dart';
import '../services/export_service.dart';
import '../services/smart_folder_engine.dart';
import '../services/sync_metadata.dart';
import '../services/sync_service.dart';
import '../services/wiki_link_parser.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/rich_text_preview.dart';
import '../widgets/vpn_status_badge.dart';
import 'knowledge_graph_screen.dart';
import 'quill_editor_screen.dart';
import 'sketch_canvas_screen.dart';

class NoteListScreen extends StatefulWidget {
  final VoidCallback? onAskAi;
  final VoidCallback? onOpenVault;

  const NoteListScreen({
    super.key,
    this.onAskAi,
    this.onOpenVault,
  });

  @override
  State<NoteListScreen> createState() => _NoteListScreenState();
}

class _NoteListScreenState extends State<NoteListScreen> {
  final SyncService _syncService = SyncService();
  final AuthService _authService = AuthService();
  final BiometricService _biometricService = BiometricService();
  final TextEditingController _searchController = TextEditingController();

  List<Note> _notes = [];
  bool _isLoading = true;
  bool _isSyncing = false;
  String? _error;
  DateTime? _lastSyncTime;
  String _syncStatus = 'Chưa đồng bộ';
  DateTime? _lastUserActivityTime;
  Timer? _syncTimer;

  SmartFilter _activeFilter = SmartFilter.all;
  String _searchQuery = '';
  bool _isFabOpen = false;
  Note? _desktopSelectedNote;

  @override
  void initState() {
    super.initState();
    _authService.addListener(_loadNotesAndSync);
    _loadSyncInfo();
    _loadNotesAndSync();
    _startSmartSyncTimer();
  }

  @override
  void dispose() {
    _authService.removeListener(_loadNotesAndSync);
    _syncTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _startSmartSyncTimer() {
    _syncTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _checkAndSync();
    });
  }

  void _checkAndSync() {
    if (_lastUserActivityTime == null) return;
    if (DateTime.now().difference(_lastUserActivityTime!).inMinutes >= 5) {
      _loadNotesAndSync();
      _lastUserActivityTime = null;
    }
  }

  void _updateUserActivity() {
    _lastUserActivityTime = DateTime.now();
  }

  Future<void> _loadSyncInfo() async {
    final lastSync = await SyncMetadata.getLastSyncTime();
    final status = await SyncMetadata.getSyncStatus();
    if (!mounted) return;
    setState(() {
      _lastSyncTime = lastSync;
      _syncStatus = status ?? 'Chưa đồng bộ';
    });
  }

  Future<void> _loadNotesAndSync() async {
    if (!mounted) return;
    setState(() {
      _isLoading = _notes.isEmpty;
      _isSyncing = true;
      _error = null;
    });

    try {
      final localNotes = await _syncService.getAllNotes();
      if (mounted) {
        setState(() {
          _notes = localNotes;
          _isLoading = false;
        });
      }

      final syncResult = await _syncService.syncAll();
      if (syncResult.success) {
        HapticFeedback.lightImpact();
        final updatedNotes = await _syncService.getAllNotes();
        final lastSync = await SyncMetadata.getLastSyncTime();
        if (mounted) {
          setState(() {
            _notes = updatedNotes;
            _lastSyncTime = lastSync;
            _syncStatus = 'Đã đồng bộ';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  List<Note> get _filteredNotes {
    var list = SmartFolderEngine.filter(_notes, _activeFilter);
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      list = list.where((n) {
        if (n.isLocked) return n.title.toLowerCase().contains(q);
        final readable = ExportService.extractReadableContent(n.content).toLowerCase();
        return n.title.toLowerCase().contains(q) ||
            readable.contains(q) ||
            n.tags.any((t) => t.toLowerCase().contains(q));
      }).toList();
    }
    // Pinned notes always float to top
    list.sort((a, b) {
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  Future<void> _deleteNote(Note note) async {
    if (note.id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Chuyển vào thùng rác'),
        content: Text('Ghi chú "${note.title}" sẽ được giữ trong 30 ngày trước khi xóa vĩnh viễn.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Hủy')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      _updateUserActivity();
      final success = await _syncService.deleteNote(note.id!);
      if (success) {
        _loadNotesAndSync();
        if (mounted) AppSnackBar.success(context, 'Đã chuyển vào thùng rác (30 ngày)');
      }
    }
  }

  Future<void> _toggleFavorite(Note note) async {
    if (note.id == null) return;
    _updateUserActivity();
    final success = await _syncService.toggleFavorite(note.id!, !note.isFavorite);
    if (success) {
      _loadNotesAndSync();
      if (mounted) {
        AppSnackBar.success(
          context,
          !note.isFavorite ? 'Đã thêm vào yêu thích' : 'Đã bỏ yêu thích',
        );
      }
    }
  }

  Future<void> _navigateToEditor({Note? note, NoteTemplate? template, bool isVault = false}) async {
    if (note != null && note.isLocked) {
      final unlocked = await _authenticateLockedNote(note);
      if (!unlocked) return;
    }

    Note? initialNote = note;
    if (initialNote == null && (template != null || isVault)) {
      final now = DateTime.now();
      initialNote = Note(
        title: template?.defaultTitle ?? '',
        content: template != null
            ? jsonEncode([{'insert': template.content}])
            : '',
        tags: template?.tags ?? const [],
        isVault: isVault,
        createdAt: now,
        updatedAt: now,
      );
    }

    if (!mounted) return;
    final isDesktop = MediaQuery.of(context).size.width >= 1024;
    if (isDesktop && initialNote != null) {
      setState(() => _desktopSelectedNote = initialNote);
      return;
    }

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => QuillEditorScreen(note: initialNote),
      ),
    );

    if (result == true) {
      _loadNotesAndSync();
    }
  }

  Future<bool> _authenticateLockedNote(Note note) async {
    // 1. Try Biometric authentication first
    final canBio = await _biometricService.canAuthenticate();
    if (canBio) {
      final ok = await _biometricService.authenticate(
        reason: 'Xác thực để mở ghi chú "${note.title}"',
      );
      if (ok == AuthResult.success) return true;
    }

    // 2. Fallback to PBKDF2 hash or legacy password dialog
    if (!mounted) return false;
    final passwordController = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Ghi chú đã khóa 🔒'),
        content: TextField(
          controller: passwordController,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Mật khẩu / PIN',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Hủy')),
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

  Future<void> _exportMarkdownZip() async {
    try {
      final bytes = ExportService.buildMarkdownZip(_notes);
      final dir = await getApplicationDocumentsDirectory();
      final outFile = File(p.join(
        dir.path,
        'inkveil_export_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.zip',
      ));
      await outFile.writeAsBytes(bytes);
      if (mounted) {
        AppSnackBar.success(context, 'Đã xuất .zip Markdown tại: ${outFile.path}');
      }
    } catch (e) {
      if (mounted) AppSnackBar.error(context, 'Lỗi xuất dữ liệu: $e');
    }
  }

  void _showTemplatePicker() {
    setState(() => _isFabOpen = false);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Chọn mẫu ghi chú 1 chạm', style: Theme.of(ctx).textTheme.headlineSmall),
              const SizedBox(height: 12),
              ...NoteTemplate.presets.map(
                (t) => ListTile(
                  leading: Text(t.icon, style: const TextStyle(fontSize: 22)),
                  title: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(t.tags.map((e) => '#$e').join(' • ')),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _navigateToEditor(template: t);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final visibleNotes = _filteredNotes;
    final tags = SmartFolderEngine.collectTags(_notes);
    final isDesktop = MediaQuery.of(context).size.width >= 1024;

    final feedColumn = Column(
      children: [
        _buildHeader(colorScheme),
        _buildAiSearchBar(colorScheme),
        _buildFilterChips(colorScheme, tags),
        Expanded(child: _buildNotesBody(visibleNotes, colorScheme)),
      ],
    );

    return Scaffold(
      body: SafeArea(
        child: isDesktop
            ? Row(
                children: [
                  SizedBox(width: 340, child: feedColumn),
                  VerticalDivider(width: 1, thickness: 1, color: colorScheme.outlineVariant.withValues(alpha: 0.25)),
                  Expanded(
                    child: _desktopSelectedNote == null
                        ? Center(
                            child: Text(
                              'Chọn một ghi chú bên trái để chỉnh sửa hoặc nhấn + Ghi chú mới',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          )
                        : QuillEditorScreen(
                            key: ValueKey(_desktopSelectedNote?.id ?? _desktopSelectedNote.hashCode),
                            note: _desktopSelectedNote,
                            embedded: true,
                            onSavedInWorkspace: _loadNotesAndSync,
                          ),
                  ),
                ],
              )
            : feedColumn,
      ),
      floatingActionButton: _buildSpeedDialFab(colorScheme),
    );
  }

  Widget _buildHeader(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Inkveil', style: Theme.of(context).textTheme.displaySmall),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _isSyncing ? 'Đang đồng bộ...' : _getSyncTimeText(),
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                    const VpnStatusBadge(),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Biểu đồ Tri thức (Graph)',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => KnowledgeGraphScreen(notes: _notes)),
              );
            },
            icon: const Icon(Icons.hub_outlined),
          ),
          IconButton(
            tooltip: 'Xuất Markdown (.zip)',
            onPressed: _exportMarkdownZip,
            icon: const Icon(Icons.archive_outlined),
          ),
          IconButton(
            tooltip: 'Đồng bộ ngay',
            onPressed: _isSyncing ? null : _loadNotesAndSync,
            icon: _isSyncing
                ? const M3ELoadingIndicator(size: 18)
                : const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: 'Mở Vault',
            onPressed: widget.onOpenVault,
            icon: Icon(Icons.lock_outline, color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildAiSearchBar(ColorScheme colorScheme) {
    final activeCount = _notes.where((n) => n.deletedAt == null && !n.isVault).length;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: 14),
            Icon(Icons.search, size: 20, color: colorScheme.onSurfaceVariant),
            Expanded(
              child: TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _searchQuery = v),
                decoration: InputDecoration(
                  hintText: 'Tìm trong $activeCount ghi chú...',
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
              ),
            ),
            if (_searchQuery.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
              )
            else
              IconButton(
                tooltip: 'Hỏi trợ lý AI',
                icon: const Icon(Icons.auto_awesome_outlined, size: 20, color: M3ETokens.aiIndigo),
                onPressed: widget.onAskAi,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChips(ColorScheme colorScheme, List<String> tags) {
    final chips = <({String label, IconData? icon, SmartFilter filter})>[
      (label: 'Tất cả', icon: null, filter: SmartFilter.all),
      (label: 'Đã ghim', icon: Icons.push_pin_outlined, filter: SmartFilter.pinned),
      (label: 'Liên kết', icon: Icons.link, filter: SmartFilter.hasLinks),
      ...tags.take(8).map((t) => (label: '#$t', icon: null, filter: SmartFilter.byTag(t))),
    ];

    return SizedBox(
      height: 44,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = chips[index];
          final selected = _activeFilter == item.filter;
          return GestureDetector(
            onTap: () => setState(() => _activeFilter = item.filter),
            child: AnimatedContainer(
              duration: M3ETokens.springDuration,
              curve: M3ETokens.springCurve,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: selected ? colorScheme.primaryContainer : colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(
                  selected ? M3ETokens.chipSelectedRadius : M3ETokens.chipPillRadius,
                ),
                border: selected
                    ? null
                    : Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.35)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (item.icon != null) ...[
                    Icon(
                      item.icon,
                      size: 15,
                      color: selected ? colorScheme.onPrimaryContainer : colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? colorScheme.onPrimaryContainer : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNotesBody(List<Note> visibleNotes, ColorScheme colorScheme) {
    if (_isLoading) {
      return const M3ENoteSkeletonList();
    }
    if (_error != null && _notes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 12),
            Text('Lỗi: $_error'),
            const SizedBox(height: 12),
            FilledButton(onPressed: _loadNotesAndSync, child: const Text('Thử lại')),
          ],
        ),
      );
    }
    if (visibleNotes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.note_add_outlined, size: 64, color: colorScheme.outline),
            const SizedBox(height: 12),
            Text('Chưa có ghi chú phù hợp', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text('Nhấn + để tạo ghi chú mới hoặc chọn từ mẫu', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadNotesAndSync,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
        itemCount: visibleNotes.length,
        itemBuilder: (context, index) => _buildNoteCard(visibleNotes[index], colorScheme, index),
      ),
    );
  }

  Widget _buildNoteCard(Note note, ColorScheme colorScheme, int index) {
    final linkCount = WikiLinkParser.extractLinks(note.content).length;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        onTap: () => _navigateToEditor(note: note),
        onLongPress: () => _showNoteActions(note),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (note.isPinned) ...[
                    Icon(Icons.push_pin, size: 16, color: colorScheme.primary),
                    const SizedBox(width: 6),
                  ],
                  if (note.isLocked) ...[
                    const Icon(Icons.lock, size: 16, color: M3ETokens.vaultSafeEmerald),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      note.title.isEmpty ? 'Không có tiêu đề' : note.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      note.isFavorite ? Icons.star : Icons.star_border,
                      size: 20,
                      color: note.isFavorite ? M3ETokens.vaultOpenAmber : colorScheme.outline,
                    ),
                    onPressed: () => _toggleFavorite(note),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (note.isLocked)
                Text(
                  'Nội dung được bảo vệ bằng khóa riêng tư',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
                )
              else
                RichTextPreview(content: note.content, maxLines: 2),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        ...note.tags.take(3).map(
                              (t) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: colorScheme.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text('#$t', style: const TextStyle(fontSize: 11)),
                              ),
                            ),
                      ],
                    ),
                  ),
                  if (linkCount > 0) ...[
                    Icon(Icons.link, size: 14, color: M3ETokens.aiIndigo),
                    const SizedBox(width: 2),
                    Text('$linkCount', style: TextStyle(fontSize: 11, color: M3ETokens.aiIndigo, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    DateFormat('dd/MM/yyyy').format(note.updatedAt),
                    style: TextStyle(fontSize: 11, color: colorScheme.outline),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ).animate().fadeIn(duration: 220.ms, delay: (index * 25).clamp(0, 200).ms).slideY(
          begin: 0.04,
          end: 0,
          duration: 240.ms,
          curve: Curves.easeOutCubic,
        );
  }

  void _showNoteActions(Note note) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(note.isFavorite ? Icons.star_border : Icons.star),
              title: Text(note.isFavorite ? 'Bỏ yêu thích' : 'Thêm yêu thích'),
              onTap: () {
                Navigator.pop(ctx);
                _toggleFavorite(note);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: const Text('Chuyển vào thùng rác', style: TextStyle(color: Colors.red)),
              onTap: () {
                Navigator.pop(ctx);
                _deleteNote(note);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedDialFab(ColorScheme colorScheme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (_isFabOpen) ...[
          _buildMiniFab(
            label: 'Phác thảo vẽ tay',
            icon: Icons.draw_outlined,
            color: M3ETokens.vaultOpenAmber,
            onTap: () async {
              setState(() => _isFabOpen = false);
              final result = await Navigator.push<SketchResult>(
                context,
                MaterialPageRoute(builder: (_) => const SketchCanvasScreen()),
              );
              if (result != null && mounted) {
                final now = DateTime.now();
                final hasText = result.recognizedText != null && result.recognizedText!.isNotEmpty;
                _navigateToEditor(
                  note: Note(
                    title: hasText
                        ? 'Viết tay ${DateFormat('dd/MM HH:mm').format(now)}'
                        : 'Phác thảo ${DateFormat('dd/MM HH:mm').format(now)}',
                    content: jsonEncode([
                      {
                        'insert': hasText
                            ? '${result.recognizedText}\n'
                            : 'Bản vẽ tay đã lưu tại:\n${result.imagePath}\n'
                      }
                    ]),
                    tags: hasText ? const ['viết-tay'] : const ['phác-thảo'],
                    createdAt: now,
                    updatedAt: now,
                  ),
                );
              }
            },
          ),
          const SizedBox(height: 10),
          _buildMiniFab(
            label: 'Vault Note (Ẩn AI)',
            icon: Icons.shield,
            color: M3ETokens.vaultSafeEmerald,
            onTap: () {
              setState(() => _isFabOpen = false);
              _navigateToEditor(isVault: true);
            },
          ),
          const SizedBox(height: 10),
          _buildMiniFab(
            label: 'Từ mẫu 1 chạm',
            icon: Icons.dashboard_customize,
            color: M3ETokens.aiIndigo,
            onTap: _showTemplatePicker,
          ),
          const SizedBox(height: 12),
        ],
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FloatingActionButton.small(
              heroTag: 'fab_speed_toggle',
              onPressed: () => setState(() => _isFabOpen = !_isFabOpen),
              child: AnimatedRotation(
                turns: _isFabOpen ? 0.125 : 0,
                duration: M3ETokens.springDuration,
                curve: M3ETokens.springCurve,
                child: Icon(_isFabOpen ? Icons.close : Icons.keyboard_arrow_up),
              ),
            ),
            const SizedBox(width: 8),
            FloatingActionButton.extended(
              heroTag: 'fab_new_note',
              onPressed: () {
                setState(() => _isFabOpen = false);
                _navigateToEditor();
              },
              icon: const Icon(Icons.add),
              label: const Text('Ghi chú'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMiniFab({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          elevation: 2,
          borderRadius: BorderRadius.circular(10),
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        FloatingActionButton.small(
          heroTag: 'mini_$label',
          backgroundColor: color,
          foregroundColor: Colors.white,
          onPressed: onTap,
          child: Icon(icon, size: 18),
        ),
      ],
    ).animate().fadeIn(duration: 180.ms).scale(begin: const Offset(0.85, 0.85), curve: Curves.easeOutBack);
  }

  String _getSyncTimeText() {
    if (_lastSyncTime == null) return _syncStatus;
    final diff = DateTime.now().difference(_lastSyncTime!);
    if (diff.inMinutes < 1) return 'Vừa đồng bộ';
    if (diff.inMinutes < 60) return 'Đồng bộ ${diff.inMinutes}p trước';
    if (diff.inHours < 24) return 'Đồng bộ ${diff.inHours}h trước';
    return 'Đồng bộ ${diff.inDays}d trước';
  }
}
