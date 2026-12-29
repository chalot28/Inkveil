import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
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
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/rich_text_preview.dart';
import '../services/note_share_helper.dart';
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
  static DateTime? _lastGlobalSyncAttemptTime;
  Timer? _syncTimer;
  Timer? _debounceSyncTimer;
  static const Duration _autoSyncCooldown = Duration(seconds: 60);
  static const Duration _editDebounce = Duration(seconds: 15);

  SmartFilter _activeFilter = SmartFilter.all;
  String _searchQuery = '';
  bool _isFabOpen = false;
  Note? _desktopSelectedNote;
  Object _desktopEditorKey = Object();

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
    _debounceSyncTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _startSmartSyncTimer() {
    _syncTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      _checkAndSync();
    });
  }

  void _checkAndSync() {
    if (_lastUserActivityTime == null || _isSyncing) return;
    if (DateTime.now().difference(_lastUserActivityTime!).inMinutes >= 2) {
      _loadNotesAndSync(force: false);
      _lastUserActivityTime = null;
    }
  }

  void _updateUserActivity() {
    _lastUserActivityTime = DateTime.now();
    _debounceSyncTimer?.cancel();
    _debounceSyncTimer = Timer(_editDebounce, () {
      if (mounted && !_isSyncing) {
        _loadNotesAndSync(force: false);
      }
    });
  }

  Future<void> _reloadLocalNotes() async {
    final localNotes = await _syncService.getAllNotes();
    if (!mounted) return;
    setState(() {
      _notes = localNotes;
      _isLoading = false;
    });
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

  Future<void> _loadNotesAndSync({bool force = false}) async {
    if (!mounted || _isSyncing) return;

    // Always refresh local SQLite immediately so UI stays instant.
    await _reloadLocalNotes();

    final user = await _authService.getCurrentUser();
    if (user == null) {
      if (mounted) setState(() => _syncStatus = 'Chưa đăng nhập');
      return;
    }

    // Respect global cooldown on automatic/pull syncs so switching tabs
    // never hammers the server or reloads unnecessarily.
    final now = DateTime.now();
    if (!force &&
        _lastGlobalSyncAttemptTime != null &&
        now.difference(_lastGlobalSyncAttemptTime!) < _autoSyncCooldown) {
      return;
    }

    _lastGlobalSyncAttemptTime = now;
    if (!mounted) return;
    setState(() {
      _isLoading = _notes.isEmpty;
      _isSyncing = true;
      _error = null;
    });

    try {
      final syncResult = await _syncService.syncAll();
      if (syncResult.success) {
        if (force) HapticFeedback.lightImpact();
        await _reloadLocalNotes();
        final lastSync = await SyncMetadata.getLastSyncTime();
        if (mounted) {
          setState(() {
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

    if (_isFabOpen) {
      setState(() => _isFabOpen = false);
    }
    Note? initialNote = note;
    if (initialNote == null && (template != null || isVault)) {
      final now = DateTime.now().toUtc();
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
    if (isDesktop) {
      final now = DateTime.now().toUtc();
      final desktopNote = initialNote ??
          Note(
            title: '',
            content: '',
            createdAt: now,
            updatedAt: now,
          );
      setState(() {
        _desktopSelectedNote = desktopNote;
        _desktopEditorKey = Object();
      });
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
    final hasUnsavedDesktopDraft =
        isDesktop &&
        _desktopSelectedNote != null &&
        _desktopSelectedNote!.id == null &&
        _searchQuery.isEmpty;
    final sidebarNotes = hasUnsavedDesktopDraft
        ? [_desktopSelectedNote!, ...visibleNotes]
        : visibleNotes;

    final feedColumn = Column(
      children: [
        _buildHeader(colorScheme),
        _buildAiSearchBar(colorScheme),
        _buildFilterChips(colorScheme, tags),
        Expanded(child: _buildNotesBody(sidebarNotes, colorScheme)),
      ],
    );

    return Scaffold(
      body: SafeArea(
        child: isDesktop
            ? Row(
                children: [
                  SizedBox(
                    width: 340,
                    child: Stack(
                      children: [
                        feedColumn,
                        Positioned(
                          right: 16,
                          bottom: 16,
                          child: _buildSpeedDialFab(colorScheme),
                        ),
                      ],
                    ),
                  ),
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
                            key: ValueKey(_desktopEditorKey),
                            note: _desktopSelectedNote,
                            embedded: true,
                            onNoteSaved: (savedNote) {
                              if (!mounted) return;
                              final changedMeta =
                                  _desktopSelectedNote?.id != savedNote.id ||
                                  _desktopSelectedNote?.title != savedNote.title;
                              _desktopSelectedNote = savedNote;
                              if (changedMeta) {
                                setState(() {});
                              }
                              _reloadLocalNotes();
                            },
                            onSavedInWorkspace: _reloadLocalNotes,
                          ),
                  ),
                ],
              )
            : feedColumn,
      ),
      floatingActionButton: isDesktop ? null : _buildSpeedDialFab(colorScheme),
    );
  }

  Widget _buildHeader(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                ColorFiltered(
                  colorFilter: ColorFilter.mode(
                    colorScheme.primary,
                    BlendMode.srcIn,
                  ),
                  child: Image.asset(
                    'assets/icon/inkveil_wordmark.png',
                    height: 38,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                    semanticLabel: 'Inkveil',
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _isSyncing ? 'Đang đồng bộ…' : _getSyncTimeText(),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Đồng bộ ngay',
            onPressed: _isSyncing ? null : () => _loadNotesAndSync(force: true),
            style: IconButton.styleFrom(
              minimumSize: const Size(38, 38),
              maximumSize: const Size(38, 38),
              padding: EdgeInsets.zero,
            ),
            icon: _isSyncing
                ? M3ELoadingIndicator(size: 18, color: colorScheme.primary)
                : Icon(
                    Icons.sync_rounded,
                    size: 21,
                    color: colorScheme.onSurfaceVariant,
                  ),
          ),
          const SizedBox(width: 2),
          PopupMenuButton<String>(
            tooltip: 'Thêm tùy chọn',
            icon: Icon(
              Icons.more_vert_rounded,
              size: 21,
              color: colorScheme.onSurfaceVariant,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            onSelected: (value) {
              if (value == 'graph') {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => KnowledgeGraphScreen(notes: _notes),
                  ),
                );
              } else if (value == 'export') {
                _exportMarkdownZip();
              } else if (value == 'vault') {
                widget.onOpenVault?.call();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'graph',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.hub_outlined, size: 20),
                  title: Text('Biểu đồ Tri thức'),
                ),
              ),
              PopupMenuItem(
                value: 'export',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.archive_outlined, size: 20),
                  title: Text('Xuất Markdown (.zip)'),
                ),
              ),
              PopupMenuItem(
                value: 'vault',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.lock_outline, size: 20),
                  title: Text('Mở Veil Keep'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAiSearchBar(ColorScheme colorScheme) {
    final activeCount = _notes.where((n) => n.deletedAt == null && !n.isVault).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Container(
        height: 50,
        padding: const EdgeInsets.only(left: 16, right: 6),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.22),
            width: 0.8,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.search_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _searchQuery = v),
                style: TextStyle(
                  fontSize: 14,
                  color: colorScheme.onSurface,
                ),
                decoration: InputDecoration(
                  hintText: 'Tìm trong $activeCount ghi chú…',
                  hintStyle: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w400,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.78),
                  ),
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            const SizedBox(width: 4),
            if (_searchQuery.isNotEmpty)
              IconButton(
                tooltip: 'Xóa tìm kiếm',
                icon: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: colorScheme.onSurfaceVariant,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
              )
            else ...[
              IconButton(
                tooltip: 'Nhập mã ghi chú chia sẻ',
                icon: Icon(
                  Icons.group_add_outlined,
                  size: 21,
                  color: colorScheme.onSurfaceVariant,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () async {
                  final joined = await NoteShareHelper.openJoinSheetAndSaveNote(context);
                  if (joined != null && mounted) {
                    await _loadNotesAndSync();
                    if (mounted) _navigateToEditor(note: joined);
                  }
                },
              ),
              IconButton.filledTonal(
                tooltip: 'Hỏi trợ lý AI',
                style: IconButton.styleFrom(
                  backgroundColor: colorScheme.primaryContainer.withValues(alpha: 0.85),
                  foregroundColor: colorScheme.onPrimaryContainer,
                  minimumSize: const Size(38, 38),
                  maximumSize: const Size(38, 38),
                  padding: EdgeInsets.zero,
                  shape: const CircleBorder(),
                ),
                icon: InkveilAiMark(
                  size: 22,
                  color: colorScheme.onPrimaryContainer,
                ),
                onPressed: widget.onAskAi,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChips(ColorScheme colorScheme, List<String> tags) {
    final mainChips = <({
      String label,
      SmartFilter filter,
      IconData icon,
      IconData selectedIcon,
    })>[
      (
        label: 'Tất cả',
        filter: SmartFilter.all,
        icon: Icons.grid_view_outlined,
        selectedIcon: Icons.grid_view_rounded,
      ),
      (
        label: 'Đã ghim',
        filter: SmartFilter.pinned,
        icon: Icons.push_pin_outlined,
        selectedIcon: Icons.push_pin_rounded,
      ),
      (
        label: 'Đang chia sẻ',
        filter: SmartFilter.sharedByMe,
        icon: Icons.share_outlined,
        selectedIcon: Icons.share_rounded,
      ),
      (
        label: 'Được chia sẻ',
        filter: SmartFilter.shared,
        icon: Icons.group_outlined,
        selectedIcon: Icons.group_rounded,
      ),
      (
        label: 'Liên kết',
        filter: SmartFilter.hasLinks,
        icon: Icons.link_rounded,
        selectedIcon: Icons.link_rounded,
      ),
    ];

    Widget buildChip(({
      String label,
      SmartFilter filter,
      IconData? icon,
      IconData? selectedIcon,
    }) item) {
      final selected = _activeFilter == item.filter;
      final hasIcon = item.icon != null;
      final radius = selected
          ? M3ETokens.chipSelectedRadius
          : M3ETokens.chipPillRadius;
      final fg = selected
          ? colorScheme.onPrimaryContainer
          : colorScheme.onSurfaceVariant;
      final bg = selected
          ? colorScheme.primaryContainer
          : colorScheme.surfaceContainerHighest.withValues(alpha: 0.48);

      return Tooltip(
        message: item.label,
        waitDuration: const Duration(milliseconds: 300),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            splashColor: colorScheme.primary.withValues(alpha: 0.14),
            highlightColor: colorScheme.primary.withValues(alpha: 0.08),
            onTap: () => setState(() => _activeFilter = item.filter),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              height: 36,
              alignment: Alignment.center,
              padding: EdgeInsets.symmetric(
                horizontal: hasIcon ? (selected ? 12 : 10) : 12,
              ),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(radius),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (hasIcon)
                    Icon(
                      selected
                          ? (item.selectedIcon ?? item.icon)
                          : item.icon,
                      size: 17,
                      color: fg,
                    ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.centerLeft,
                    child: (!hasIcon || selected)
                        ? Padding(
                            padding: EdgeInsets.only(left: hasIcon ? 6 : 0),
                            child: Text(
                              item.label,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: fg,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // When there are no tags, animate flex + label reveal on a constant widget
    // tree (never toggling Expanded on/off) for silky 60fps transitions.
    if (tags.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SizedBox(
          height: 40,
          child: Row(
            children: [
              for (var i = 0; i < mainChips.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Builder(
                  builder: (context) {
                    final item = mainChips[i];
                    final selected = _activeFilter == item.filter;
                    return TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: selected ? 1.0 : 0.0),
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      builder: (context, t, _) {
                        final radius =
                            M3ETokens.chipPillRadius * (1 - t) +
                                M3ETokens.chipSelectedRadius * t;
                        final bg = Color.lerp(
                          colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.48),
                          colorScheme.primaryContainer,
                          t,
                        )!;
                        final fg = Color.lerp(
                          colorScheme.onSurfaceVariant,
                          colorScheme.onPrimaryContainer,
                          t,
                        )!;
                        return Expanded(
                          flex: (100 + t * 180).round(),
                          child: Tooltip(
                            message: item.label,
                            waitDuration: const Duration(milliseconds: 300),
                            child: Material(
                              color: bg,
                              borderRadius: BorderRadius.circular(radius),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(radius),
                                splashColor:
                                    colorScheme.primary.withValues(alpha: 0.14),
                                highlightColor:
                                    colorScheme.primary.withValues(alpha: 0.08),
                                onTap: () =>
                                    setState(() => _activeFilter = item.filter),
                                child: SizedBox(
                                  height: 36,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        t > 0.5 ? item.selectedIcon : item.icon,
                                        size: 17,
                                        color: fg,
                                      ),
                                      if (t > 0.01)
                                        Flexible(
                                          child: ClipRect(
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              widthFactor: t.clamp(0.0, 1.0),
                                              child: Opacity(
                                                opacity:
                                                    ((t - 0.15) / 0.85)
                                                        .clamp(0.0, 1.0),
                                                child: Padding(
                                                  padding: const EdgeInsets.only(
                                                    left: 6,
                                                  ),
                                                  child: Text(
                                                    item.label,
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    overflow: TextOverflow.clip,
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      fontWeight: t > 0.5
                                                          ? FontWeight.w600
                                                          : FontWeight.w500,
                                                      color: fg,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      );
    }

    final allItems = <({
      String label,
      SmartFilter filter,
      IconData? icon,
      IconData? selectedIcon,
    })>[
      ...mainChips.map((c) => (
            label: c.label,
            filter: c.filter,
            icon: c.icon,
            selectedIcon: c.selectedIcon,
          )),
      ...tags.take(8).map((t) => (
            label: '#$t',
            filter: SmartFilter.byTag(t),
            icon: null,
            selectedIcon: null,
          )),
    ];

    return SizedBox(
      height: 40,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: const {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
          },
        ),
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          itemCount: allItems.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, index) => buildChip(allItems[index]),
        ),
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

    return NotificationListener<OverscrollNotification>(
      onNotification: (notification) {
        if (!_isSyncing && notification.overscroll < -48) {
          _loadNotesAndSync(force: true);
        }
        return false;
      },
      child: Stack(
        children: [
          ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
            itemCount: visibleNotes.length,
            itemBuilder: (context, index) =>
                _buildNoteCard(visibleNotes[index], colorScheme, index),
          ),
        ],
      ),
    );
  }

  Widget _buildNoteCard(Note note, ColorScheme colorScheme, int index) {
    final linkCount = WikiLinkParser.extractLinks(note.content).length;
    return Dismissible(
      key: ValueKey('note_${note.id ?? index}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        await _deleteNote(note);
        return false;
      },
      background: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 24),
        alignment: Alignment.centerRight,
        decoration: BoxDecoration(
          color: colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
        child: Icon(Icons.delete_outline_rounded, color: colorScheme.onErrorContainer),
      ),
      child: Card(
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
                    if (note.isShared) ...[
                      Tooltip(
                        message: (note.myRole == null || note.myRole == 'owner')
                            ? 'Bạn đang chia sẻ'
                            : 'Được chia sẻ với bạn',
                        child: Icon(
                          (note.myRole == null || note.myRole == 'owner')
                              ? Icons.share_rounded
                              : Icons.group_rounded,
                          size: 16,
                          color: (note.myRole == null || note.myRole == 'owner')
                              ? colorScheme.primary
                              : colorScheme.tertiary,
                        ),
                      ),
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
                    PopupMenuButton<String>(
                      tooltip: 'Tùy chọn / Xóa',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 20,
                        color: colorScheme.outline,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      onSelected: (value) async {
                        if (value == 'share') {
                          final updated = await NoteShareHelper.openShareSheetForNote(context, note);
                          if (updated != null && mounted) _loadNotesAndSync();
                        } else if (value == 'favorite') {
                          _toggleFavorite(note);
                        } else if (value == 'delete') {
                          _deleteNote(note);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'share',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.share_outlined, size: 20),
                            title: Text('Chia sẻ & phân quyền'),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'favorite',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              note.isFavorite ? Icons.star_border : Icons.star,
                              size: 20,
                            ),
                            title: Text(
                              note.isFavorite ? 'Bỏ yêu thích' : 'Thêm yêu thích',
                            ),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'delete',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                              color: colorScheme.error,
                            ),
                            title: Text(
                              'Chuyển vào thùng rác',
                              style: TextStyle(
                                color: colorScheme.error,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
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
      useRootNavigator: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: const Text('Chia sẻ & phân quyền'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final updated = await NoteShareHelper.openShareSheetForNote(context, note);
                  if (updated != null && mounted) _loadNotesAndSync();
                },
              ),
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
                final now = DateTime.now().toUtc();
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
            label: 'Veil Keep Note (Ẩn AI)',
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
