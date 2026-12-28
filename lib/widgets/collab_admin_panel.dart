import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/note.dart';
import '../services/collab_api_client.dart';
import '../services/note_share_helper.dart';
import '../theme/m3e_tokens.dart';
import 'collab_share_sheets.dart';

/// Unified Material 3 Expressive (M3E) **`Cộng tác`** panel inside
/// `QuillEditorScreen`.
///
/// Features:
/// - In-memory cache per `projectId` so reopening the tab is instant.
/// - Warm M3E skeleton loading placeholders while fetching invite/members.
/// - Minimal icon-free editorial styling aligned with Inkveil's `ColorScheme`.
class CollabAdminPanel extends StatefulWidget {
  final String projectId;
  final bool isOwner;
  final int refreshTick;
  final Note? note;
  final ValueChanged<Note>? onNoteMetaChanged;
  final VoidCallback? onClose;
  final VoidCallback? onOpenShareSheet;

  const CollabAdminPanel({
    super.key,
    required this.projectId,
    required this.isOwner,
    this.refreshTick = 0,
    this.note,
    this.onNoteMetaChanged,
    this.onClose,
    this.onOpenShareSheet,
  });

  static final Map<String, CollabMembersSnapshot> _snapshotCache = {};
  static final Map<String, CollabShareInvite> _inviteCache = {};

  static Future<void> showAsSheet(
    BuildContext context, {
    required String projectId,
    required bool isOwner,
    Note? note,
    ValueChanged<Note>? onNoteMetaChanged,
    VoidCallback? onOpenShareSheet,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.84,
        child: CollabAdminPanel(
          projectId: projectId,
          isOwner: isOwner,
          note: note,
          onNoteMetaChanged: onNoteMetaChanged,
          onClose: () => Navigator.pop(ctx),
          onOpenShareSheet: onOpenShareSheet,
        ),
      ),
    );
  }

  @override
  State<CollabAdminPanel> createState() => _CollabAdminPanelState();
}

class _CollabAdminPanelState extends State<CollabAdminPanel> {
  Timer? _pollTimer;
  Timer? _countdownTimer;
  bool _loading = true;
  bool _inviteBusy = false;
  String? _error;
  CollabMembersSnapshot? _snapshot;
  CollabShareInvite? _invite;
  String _selectedRole = 'contributor';
  Duration _remaining = Duration.zero;
  bool _codesRevealed = false;

  @override
  void initState() {
    super.initState();
    _selectedRole = widget.note?.shareDefaultRole ?? 'contributor';
    _hydrateFromCache();
    _refresh(silent: _snapshot != null);
    if (widget.isOwner && widget.note != null && _invite == null) {
      _loadOrCreateInvite(role: _selectedRole);
    }
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted) _refresh(silent: true);
    });
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _invite == null) return;
      final diff = _invite!.expiresAt.toUtc().difference(DateTime.now().toUtc());
      setState(() => _remaining = diff.isNegative ? Duration.zero : diff);
    });
  }

  void _hydrateFromCache() {
    _snapshot = CollabAdminPanel._snapshotCache[widget.projectId];
    if (_snapshot != null) {
      _loading = false;
    }
    final cachedInvite = CollabAdminPanel._inviteCache[widget.projectId];
    if (cachedInvite != null &&
        cachedInvite.expiresAt.toUtc().isAfter(DateTime.now().toUtc())) {
      _invite = cachedInvite;
      _selectedRole = cachedInvite.defaultRole;
      _remaining =
          cachedInvite.expiresAt.toUtc().difference(DateTime.now().toUtc());
    } else {
      _invite = null;
      _remaining = Duration.zero;
    }
  }

  @override
  void didUpdateWidget(covariant CollabAdminPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) {
      _loading = true;
      _hydrateFromCache();
      _refresh(silent: _snapshot != null);
      if (widget.isOwner && widget.note != null && _invite == null) {
        _loadOrCreateInvite(role: widget.note?.shareDefaultRole ?? 'contributor');
      }
    } else if (oldWidget.refreshTick != widget.refreshTick) {
      _refresh(silent: true);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _copy(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        content: Text('Đã sao chép $label'),
      ),
    );
  }

  Future<void> _loadOrCreateInvite({required String role}) async {
    final note = widget.note;
    if (note == null || _inviteBusy) return;
    setState(() => _inviteBusy = true);
    try {
      final inv = await NoteShareHelper.createOrRotateInvite(
        note: note.copyWith(
          collabProjectId: widget.projectId,
          shareDefaultRole: role,
        ),
        defaultRole: role,
      );
      if (!mounted) return;
      CollabAdminPanel._inviteCache[widget.projectId] = inv;
      final diff = inv.expiresAt.toUtc().difference(DateTime.now().toUtc());
      setState(() {
        _invite = inv;
        _selectedRole = inv.defaultRole;
        _remaining = diff.isNegative ? Duration.zero : diff;
      });
      widget.onNoteMetaChanged?.call(
        note.copyWith(
          collabProjectId: widget.projectId,
          shareNoteId: inv.shareNoteId,
          shareDefaultRole: inv.defaultRole,
          myRole: note.myRole ?? 'owner',
          isShared: true,
        ),
      );
      _refresh(silent: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không tạo được mã chia sẻ: $e')),
      );
    } finally {
      if (mounted) setState(() => _inviteBusy = false);
    }
  }

  Future<void> _selectDefaultRole(String newRole) async {
    if (_inviteBusy || newRole == _selectedRole) return;
    final previous = _selectedRole;
    setState(() => _selectedRole = newRole);
    try {
      await NoteShareHelper.updateDefaultRole(
        projectId: widget.projectId,
        defaultRole: newRole,
      );
      if (!mounted) return;
      if (_invite != null) {
        final updatedInvite = CollabShareInvite(
          projectId: _invite!.projectId,
          shareNoteId: _invite!.shareNoteId,
          code: _invite!.code,
          defaultRole: newRole,
          expiresAt: _invite!.expiresAt,
          titleHint: _invite!.titleHint,
        );
        _invite = updatedInvite;
        CollabAdminPanel._inviteCache[widget.projectId] = updatedInvite;
      }
      if (widget.note != null) {
        widget.onNoteMetaChanged?.call(
          widget.note!.copyWith(shareDefaultRole: newRole),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _selectedRole = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không đổi được quyền: $e')),
      );
    }
  }

  Future<void> _revokeInvite() async {
    if (_inviteBusy) return;
    setState(() => _inviteBusy = true);
    try {
      await NoteShareHelper.revokeInvite(widget.projectId);
      if (!mounted) return;
      CollabAdminPanel._inviteCache.remove(widget.projectId);
      setState(() {
        _invite = null;
        _remaining = Duration.zero;
      });
      if (widget.note != null) {
        widget.onNoteMetaChanged?.call(widget.note!.copyWith(isShared: false));
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Đã hủy mã chia sẻ'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không hủy được mã: $e')),
      );
    } finally {
      if (mounted) setState(() => _inviteBusy = false);
    }
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final snap = await NoteShareHelper.fetchMembersSnapshot(widget.projectId);
      if (!mounted) return;
      CollabAdminPanel._snapshotCache[widget.projectId] = snap;
      setState(() {
        _snapshot = snap;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  Future<void> _changeRole(CollabMember member, String newRole) async {
    if (member.role == newRole || _snapshot == null) return;
    final previous = _snapshot!;
    final updated = CollabMembersSnapshot(
      onlineCount: previous.onlineCount,
      totalCount: previous.totalCount,
      members: previous.members
          .map((m) => m.userId == member.userId ? m.copyWith(role: newRole) : m)
          .toList(),
    );
    CollabAdminPanel._snapshotCache[widget.projectId] = updated;
    setState(() => _snapshot = updated);
    try {
      await NoteShareHelper.updateMemberRole(
        projectId: widget.projectId,
        userId: member.userId,
        role: newRole,
      );
    } catch (e) {
      if (!mounted) return;
      CollabAdminPanel._snapshotCache[widget.projectId] = previous;
      setState(() => _snapshot = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không đổi được quyền: $e')),
      );
    }
  }

  Future<void> _removeMember(CollabMember member) async {
    if (_snapshot == null) return;
    final previous = _snapshot!;
    try {
      await NoteShareHelper.removeMember(
        projectId: widget.projectId,
        userId: member.userId,
      );
      if (!mounted) return;
      final remaining =
          previous.members.where((m) => m.userId != member.userId).toList();
      final updated = CollabMembersSnapshot(
        onlineCount: remaining.where((m) => m.isOnline).length,
        totalCount: remaining.length,
        members: remaining,
      );
      CollabAdminPanel._snapshotCache[widget.projectId] = updated;
      setState(() => _snapshot = updated);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không xóa được thành viên: $e')),
      );
    }
  }

  Color _tintedSurface(ColorScheme cs, double alpha) {
    return Color.alphaBlend(
      cs.primary.withValues(alpha: alpha),
      cs.surfaceContainerLow,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final snap = _snapshot;
    final members = snap?.members ?? const [];
    final maxChars = members.fold<int>(
      1,
      (prev, m) => math.max(prev, m.charsContributed),
    );
    final totalWords = members.fold<int>(0, (sum, m) => sum + m.wordsContributed);

    return Container(
      decoration: BoxDecoration(
        color: _tintedSurface(cs, 0.03),
        border: Border(
          left: BorderSide(color: cs.primary.withValues(alpha: 0.12)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Minimal text-first header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Cộng tác',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: cs.onSurfaceVariant,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: _loading ? null : () => _refresh(),
                  child: const Text('Làm mới', style: TextStyle(fontSize: 12)),
                ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: 'Đóng bảng',
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                      foregroundColor: cs.onSurfaceVariant,
                    ),
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
              ],
            ),
          ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 18),
              children: [
                // Share Card (Owner) — skeleton while creating first invite
                if (widget.isOwner && widget.note != null) ...[
                  _invite == null && _inviteBusy
                      ? _buildShareSkeleton(cs)
                      : _buildShareCard(context),
                  const SizedBox(height: 12),
                ],

                // Live Stats Pills — skeleton while loading members
                if (snap == null && _loading)
                  _buildStatsSkeleton(cs)
                else if (snap != null)
                  Row(
                    children: [
                      Expanded(
                        child: _StatCard(
                          label: 'Đang mở',
                          value: '${snap.onlineCount}',
                          bgColor: cs.primaryContainer.withValues(alpha: 0.72),
                          fgColor: cs.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _StatCard(
                          label: 'Đã tham gia',
                          value: '${snap.totalCount}',
                          bgColor: cs.secondaryContainer.withValues(alpha: 0.78),
                          fgColor: cs.onSecondaryContainer,
                        ),
                      ),
                    ],
                  ),

                // Section label
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Text(
                        'Thành viên',
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const Spacer(),
                      if (snap != null && totalWords > 0)
                        Text(
                          '$totalWords từ',
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Member Tiles or Skeletons
                if (_loading && snap == null) ...[
                  _buildMemberSkeleton(cs),
                  const SizedBox(height: 8),
                  _buildMemberSkeleton(cs),
                ] else if (_error != null && snap == null)
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.error, fontSize: 12.5),
                    ),
                  )
                else
                  for (final m in members) ...[
                    _buildMemberTile(context, m, maxChars),
                    const SizedBox(height: 8),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShareSkeleton(ColorScheme cs) {
    final bar = _tintedSurface(cs, 0.10);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        border: Border.all(color: cs.primary.withValues(alpha: 0.10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _SkeletonBox(width: 76, height: 12, color: bar),
              const Spacer(),
              _SkeletonBox(width: 46, height: 18, radius: 999, color: bar),
            ],
          ),
          const SizedBox(height: 12),
          _SkeletonBox(height: 68, radius: 16, color: bar),
          const SizedBox(height: 10),
          _SkeletonBox(height: 36, radius: 999, color: bar),
          const SizedBox(height: 10),
          _SkeletonBox(height: 38, radius: 999, color: bar),
        ],
      ),
    );
  }

  Widget _buildStatsSkeleton(ColorScheme cs) {
    final bar = _tintedSurface(cs, 0.09);
    return Row(
      children: [
        Expanded(
          child: _SkeletonBox(
            height: 62,
            radius: M3ETokens.cardRadius,
            color: bar,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _SkeletonBox(
            height: 62,
            radius: M3ETokens.cardRadius,
            color: bar,
          ),
        ),
      ],
    );
  }

  Widget _buildMemberSkeleton(ColorScheme cs) {
    final bar = _tintedSurface(cs, 0.09);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        border: Border.all(color: cs.primary.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _SkeletonBox(width: 32, height: 32, radius: 999, color: bar),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SkeletonBox(width: 96, height: 12, color: bar),
                  const SizedBox(height: 6),
                  _SkeletonBox(width: 72, height: 10, color: bar),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          _SkeletonBox(width: 130, height: 10, color: bar),
          const SizedBox(height: 6),
          _SkeletonBox(height: 4, radius: 999, color: bar),
        ],
      ),
    );
  }

  Widget _buildShareCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final inv = _invite;
    final isExpired = inv != null && _remaining == Duration.zero;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        border: Border.all(color: cs.primary.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Mã chia sẻ',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
              ),
              const Spacer(),
              if (inv != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: isExpired
                        ? cs.errorContainer
                        : cs.secondaryContainer.withValues(alpha: 0.85),
                    borderRadius:
                        BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                  child: Text(
                    isExpired ? 'Hết hạn' : _formatDuration(_remaining),
                    style: M3ETokens.monoStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isExpired
                          ? cs.onErrorContainer
                          : cs.onSecondaryContainer,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (inv == null)
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.circular(M3ETokens.chipPillRadius),
                ),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: _inviteBusy
                  ? null
                  : () => _loadOrCreateInvite(role: _selectedRole),
              child: const Text('Tạo mã chia sẻ'),
            )
          else ...[
            // Expressive combined ID + Code warm container
            // Tap to reveal; tap anywhere outside (TapRegion) to hide again.
            TapRegion(
              onTapOutside: (_) {
                if (_codesRevealed) {
                  setState(() => _codesRevealed = false);
                }
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    if (!_codesRevealed) {
                      setState(() => _codesRevealed = true);
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Text(
                              'ID',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: cs.onPrimaryContainer
                                        .withValues(alpha: 0.72),
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                layoutBuilder: (current, previous) => Stack(
                                  alignment: Alignment.centerLeft,
                                  children: [...previous, ?current],
                                ),
                                child: Text(
                                  _codesRevealed
                                      ? formatNineDigitId(inv.shareNoteId)
                                      : '••• ••• •••',
                                  key: ValueKey('id_$_codesRevealed'),
                                  style: M3ETokens.monoStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: _codesRevealed
                                        ? cs.onPrimaryContainer
                                        : cs.onPrimaryContainer
                                            .withValues(alpha: 0.45),
                                  ).copyWith(
                                    letterSpacing: _codesRevealed ? 0.4 : 1.6,
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Sao chép ID',
                              visualDensity: VisualDensity.compact,
                              color: cs.onPrimaryContainer,
                              onPressed: () =>
                                  _copy(inv.shareNoteId, 'ID ghi chú'),
                              icon: const Icon(Icons.copy_rounded, size: 16),
                            ),
                          ],
                        ),
                        Divider(
                          height: 6,
                          endIndent: 8,
                          color: cs.onPrimaryContainer.withValues(alpha: 0.12),
                        ),
                        Row(
                          children: [
                            Text(
                              'Mã',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: cs.onPrimaryContainer
                                        .withValues(alpha: 0.72),
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 200),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                layoutBuilder: (current, previous) => Stack(
                                  alignment: Alignment.centerLeft,
                                  children: [...previous, ?current],
                                ),
                                child: Text(
                                  _codesRevealed
                                      ? formatEightDigitCode(inv.code)
                                      : '•••• ••••',
                                  key: ValueKey('code_$_codesRevealed'),
                                  style: M3ETokens.monoStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: _codesRevealed
                                        ? cs.onPrimaryContainer
                                        : cs.onPrimaryContainer
                                            .withValues(alpha: 0.45),
                                  ).copyWith(
                                    letterSpacing: _codesRevealed ? 1.4 : 2.2,
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Tạo mã mới',
                              visualDensity: VisualDensity.compact,
                              color: cs.onPrimaryContainer,
                              onPressed: _inviteBusy
                                  ? null
                                  : () =>
                                      _loadOrCreateInvite(role: _selectedRole),
                              icon: const Icon(Icons.refresh_rounded, size: 17),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Expressive sliding M3E pill role selector
            Container(
              height: 38,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: _tintedSurface(cs, 0.06),
                borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final segWidth = constraints.maxWidth / 3;
                  final idx = _selectedRole == 'viewer'
                      ? 0
                      : _selectedRole == 'proposer'
                          ? 1
                          : 2;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        left: idx * segWidth,
                        top: 0,
                        bottom: 0,
                        width: segWidth,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: cs.primaryContainer,
                            borderRadius: BorderRadius.circular(
                              M3ETokens.chipPillRadius,
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (final opt in const [
                            (value: 'viewer', label: 'Xem'),
                            (value: 'proposer', label: 'Gợi ý'),
                            (value: 'contributor', label: 'Sửa'),
                          ])
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _inviteBusy
                                    ? null
                                    : () => _selectDefaultRole(opt.value),
                                child: Center(
                                  child: AnimatedDefaultTextStyle(
                                    duration: const Duration(milliseconds: 180),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium!
                                        .copyWith(
                                          fontWeight: _selectedRole == opt.value
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: _selectedRole == opt.value
                                              ? cs.onPrimaryContainer
                                              : cs.onSurfaceVariant,
                                        ),
                                    child: Text(opt.label),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 10),

            // Clean text-first tonal pill actions
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.primaryContainer,
                      foregroundColor: cs.onPrimaryContainer,
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(M3ETokens.chipPillRadius),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: () => _copy(
                      'ID: ${inv.shareNoteId}\nMã: ${inv.code}',
                      'ID & mã',
                    ),
                    child: const Text(
                      'Sao chép',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        cs.secondaryContainer.withValues(alpha: 0.75),
                    foregroundColor: cs.onSecondaryContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(M3ETokens.chipPillRadius),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                  onPressed: _inviteBusy ? null : _revokeInvite,
                  child: const Text(
                    'Hủy',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMemberTile(
    BuildContext context,
    CollabMember m,
    int maxChars,
  ) {
    final cs = Theme.of(context).colorScheme;
    final progress = (m.charsContributed / maxChars).clamp(0.0, 1.0);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        border: Border.all(color: cs.primary.withValues(alpha: 0.10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: cs.primaryContainer,
                child: Text(
                  (m.displayName.isNotEmpty ? m.displayName[0] : '?')
                      .toUpperCase(),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.displayName.isNotEmpty ? m.displayName : m.userId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                    ),
                    Text(
                      m.isOnline ? 'Đang ở trong ghi chú' : 'Ngoại tuyến',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color:
                                m.isOnline ? cs.primary : cs.onSurfaceVariant,
                            fontWeight:
                                m.isOnline ? FontWeight.w600 : FontWeight.w400,
                          ),
                    ),
                  ],
                ),
              ),
              if (widget.isOwner && m.role != 'owner')
                IconButton(
                  tooltip: 'Xóa quyền',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                  onPressed: () => _removeMember(m),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${m.wordsContributed} từ • ${m.charsContributed} ký tự',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                ),
              ),
              const SizedBox(width: 6),
              if (m.role == 'owner')
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer.withValues(alpha: 0.7),
                    borderRadius:
                        BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                  child: Text(
                    'Chủ ghi chú',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: cs.onPrimaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                )
              else if (widget.isOwner)
                DropdownButton<String>(
                  value: const {'viewer', 'proposer', 'contributor'}
                          .contains(m.role)
                      ? m.role
                      : 'contributor',
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  borderRadius: BorderRadius.circular(14),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                  items: const [
                    DropdownMenuItem(value: 'viewer', child: Text('Chỉ xem')),
                    DropdownMenuItem(value: 'proposer', child: Text('Gợi ý')),
                    DropdownMenuItem(
                        value: 'contributor', child: Text('Chỉnh sửa')),
                  ],
                  onChanged: (val) {
                    if (val != null) _changeRole(m, val);
                  },
                )
              else
                Text(
                  m.role == 'viewer'
                      ? 'Chỉ xem'
                      : m.role == 'proposer'
                          ? 'Gợi ý'
                          : 'Chỉnh sửa',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 4,
              backgroundColor: cs.primary.withValues(alpha: 0.12),
              valueColor: AlwaysStoppedAnimation<Color>(cs.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final Color bgColor;
  final Color fgColor;

  const _StatCard({
    required this.label,
    required this.value,
    required this.bgColor,
    required this.fgColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: fgColor.withValues(alpha: 0.85),
                  fontWeight: FontWeight.w600,
                ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: fgColor,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                ),
          ),
        ],
      ),
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;
  final Color color;

  const _SkeletonBox({
    this.width,
    required this.height,
    this.radius = 8,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.45, end: 0.9),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeInOut,
      builder: (context, opacity, _) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: color.withValues(alpha: opacity),
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }
}
