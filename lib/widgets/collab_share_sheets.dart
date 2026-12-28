import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/collab_api_client.dart';
import '../theme/m3e_tokens.dart';

String formatNineDigitId(String raw) {
  final d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.length != 9) return raw;
  return '${d.substring(0, 3)} ${d.substring(3, 6)} ${d.substring(6, 9)}';
}

String formatEightDigitCode(String raw) {
  final d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.length != 8) return raw;
  return '${d.substring(0, 4)} ${d.substring(4, 8)}';
}

String shareRoleLabel(String role) {
  switch (role) {
    case 'owner':
      return 'Chủ ghi chú';
    case 'viewer':
      return 'Chỉ xem';
    case 'proposer':
      return 'Gợi ý sửa';
    case 'contributor':
    default:
      return 'Chỉnh sửa';
  }
}

/// Material 3 Expressive (M3E) bottom sheet to share a note via:
/// - Permanent 9-digit Note ID
/// - Rotating 8-digit Code (30-minute TTL)
/// - Default permission role picker (`Chỉ xem` / `Gợi ý sửa` / `Chỉnh sửa`)
/// - Member list with inline role change & remove
class ShareNoteSheet extends StatefulWidget {
  final String titleHint;
  final CollabShareInvite initialInvite;
  final Future<CollabShareInvite> Function() onRotateCode;
  final Future<CollabShareInvite> Function(String defaultRole)? onRotateCodeWithRole;
  final Future<void> Function(String defaultRole)? onChangeDefaultRole;
  final Future<void> Function() onRevoke;
  final Future<List<CollabMember>> Function()? onLoadMembers;
  final Future<void> Function(String userId, String role)? onChangeMemberRole;
  final Future<void> Function(String userId)? onRemoveMember;

  const ShareNoteSheet({
    super.key,
    required this.titleHint,
    required this.initialInvite,
    required this.onRotateCode,
    this.onRotateCodeWithRole,
    this.onChangeDefaultRole,
    required this.onRevoke,
    this.onLoadMembers,
    this.onChangeMemberRole,
    this.onRemoveMember,
  });

  static Future<void> show(
    BuildContext context, {
    required String titleHint,
    required CollabShareInvite initialInvite,
    required Future<CollabShareInvite> Function() onRotateCode,
    Future<CollabShareInvite> Function(String defaultRole)? onRotateCodeWithRole,
    Future<void> Function(String defaultRole)? onChangeDefaultRole,
    required Future<void> Function() onRevoke,
    Future<List<CollabMember>> Function()? onLoadMembers,
    Future<void> Function(String userId, String role)? onChangeMemberRole,
    Future<void> Function(String userId)? onRemoveMember,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
      builder: (_) => ShareNoteSheet(
        titleHint: titleHint,
        initialInvite: initialInvite,
        onRotateCode: onRotateCode,
        onRotateCodeWithRole: onRotateCodeWithRole,
        onChangeDefaultRole: onChangeDefaultRole,
        onRevoke: onRevoke,
        onLoadMembers: onLoadMembers,
        onChangeMemberRole: onChangeMemberRole,
        onRemoveMember: onRemoveMember,
      ),
    );
  }

  @override
  State<ShareNoteSheet> createState() => _ShareNoteSheetState();
}

class _ShareNoteSheetState extends State<ShareNoteSheet> {
  late CollabShareInvite _invite;
  late String _selectedRole;
  Timer? _timer;
  Duration _remaining = Duration.zero;
  bool _busy = false;
  bool _loadingMembers = false;
  List<CollabMember> _members = const [];
  double _codeScale = 1.0;

  @override
  void initState() {
    super.initState();
    _invite = widget.initialInvite;
    _selectedRole = _invite.defaultRole;
    _updateRemaining();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _updateRemaining();
    });
    _fetchMembers();
  }

  Future<void> _fetchMembers() async {
    final loader = widget.onLoadMembers;
    if (loader == null) return;
    setState(() => _loadingMembers = true);
    try {
      final list = await loader();
      if (!mounted) return;
      setState(() => _members = list);
    } catch (_) {
      // Keep UI quiet if offline or local sandbox.
    } finally {
      if (mounted) setState(() => _loadingMembers = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _updateRemaining() {
    final diff = _invite.expiresAt.toUtc().difference(DateTime.now().toUtc());
    setState(() {
      _remaining = diff.isNegative ? Duration.zero : diff;
    });
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _selectDefaultRole(String newRole) async {
    if (_busy || newRole == _selectedRole) return;
    final previous = _selectedRole;
    setState(() => _selectedRole = newRole);
    final cb = widget.onChangeDefaultRole;
    if (cb == null) return;
    try {
      await cb(newRole);
    } catch (e) {
      if (!mounted) return;
      setState(() => _selectedRole = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không đổi được quyền: $e')),
      );
    }
  }

  Future<void> _rotate({String? overrideRole}) async {
    if (_busy) return;
    final targetRole = overrideRole ?? _selectedRole;
    setState(() {
      _busy = true;
      _codeScale = 0.92;
      _selectedRole = targetRole;
    });
    try {
      final next = widget.onRotateCodeWithRole != null
          ? await widget.onRotateCodeWithRole!(targetRole)
          : await widget.onRotateCode();
      if (!mounted) return;
      setState(() {
        _invite = next;
        _selectedRole = next.defaultRole;
        _codeScale = 1.0;
      });
      _updateRemaining();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _codeScale = 1.0;
        });
      }
    }
  }

  Future<void> _updateRole(CollabMember member, String newRole) async {
    final cb = widget.onChangeMemberRole;
    if (cb == null || member.role == newRole) return;
    try {
      await cb(member.userId, newRole);
      if (!mounted) return;
      setState(() {
        _members = _members
            .map((m) => m.userId == member.userId
                ? CollabMember(
                    userId: m.userId,
                    displayName: m.displayName,
                    role: newRole,
                    joinedAt: m.joinedAt,
                  )
                : m)
            .toList();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không đổi được quyền: $e')),
      );
    }
  }

  Future<void> _removeMember(CollabMember member) async {
    final cb = widget.onRemoveMember;
    if (cb == null) return;
    try {
      await cb(member.userId);
      if (!mounted) return;
      setState(() {
        _members = _members.where((m) => m.userId != member.userId).toList();
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không xóa được thành viên: $e')),
      );
    }
  }

  Future<void> _revoke() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRevoke();
      if (!mounted) return;
      Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isExpired = _remaining == Duration.zero;
    final isExpiringSoon = !isExpired && _remaining.inMinutes < 5;
    final badgeColor = isExpired
        ? cs.error
        : (isExpiringSoon ? M3ETokens.vaultOpenAmber : M3ETokens.vaultSafeEmerald);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: cs.outlineVariant,
                  borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Chia sẻ ghi chú',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      if (widget.titleHint.isNotEmpty &&
                          widget.titleHint != 'Không có tiêu đề')
                        Text(
                          widget.titleHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                        ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isExpired ? Icons.timer_off_outlined : Icons.timer_outlined,
                        size: 16,
                        color: badgeColor,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isExpired ? 'Hết hạn' : _formatDuration(_remaining),
                        style: M3ETokens.monoStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: badgeColor,
                        ).copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // Permanent 9-digit Note ID card
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ID ghi chú',
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatNineDigitId(_invite.shareNoteId),
                          style: M3ETokens.monoStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ).copyWith(
                            letterSpacing: 1.4,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Sao chép ID',
                    onPressed: () => _copy(_invite.shareNoteId, 'ID ghi chú'),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // Rotating 8-digit code card (30-min TTL)
            AnimatedScale(
              scale: _codeScale,
              duration: M3ETokens.springDuration,
              curve: M3ETokens.springCurve,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      'Mã truy cập',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: cs.onPrimaryContainer,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formatEightDigitCode(_invite.code),
                      style: M3ETokens.monoStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        color: cs.onPrimaryContainer,
                      ).copyWith(
                        letterSpacing: 2.2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Default permission picker for new joiners (does NOT rotate code)
            Text(
              'Quyền truy cập',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'viewer', label: Text('Chỉ xem')),
                ButtonSegment(value: 'proposer', label: Text('Gợi ý')),
                ButtonSegment(value: 'contributor', label: Text('Chỉnh sửa')),
              ],
              selected: {_selectedRole},
              onSelectionChanged: _busy
                  ? null
                  : (sel) => _selectDefaultRole(sel.first),
            ),
            const SizedBox(height: 14),

            // Expressive pill actions
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: () => _copy(
                      'ID: ${_invite.shareNoteId}\nMã: ${_invite.code}',
                      'ID và mã chia sẻ',
                    ),
                    icon: const Icon(Icons.copy_all_rounded, size: 19),
                    label: const Text('Sao chép'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: _busy ? null : _rotate,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 19),
                    label: const Text('Tạo mã mới'),
                  ),
                ),
              ],
            ),

            // Member list (when loaded or loading)
            if (widget.onLoadMembers != null &&
                (_loadingMembers || _members.any((m) => m.role != 'owner'))) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Text(
                    'Thành viên',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                  ),
                  const Spacer(),
                  if (_loadingMembers)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              for (final m in _members)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 14,
                          child: Text(
                            (m.displayName.isNotEmpty ? m.displayName[0] : '?')
                                .toUpperCase(),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            m.displayName.isNotEmpty ? m.displayName : m.userId,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                        if (m.role == 'owner')
                          Text(
                            'Chủ ghi chú',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                          )
                        else ...[
                          DropdownButton<String>(
                            value: const {'viewer', 'proposer', 'contributor'}
                                    .contains(m.role)
                                ? m.role
                                : 'contributor',
                            underline: const SizedBox.shrink(),
                            isDense: true,
                            items: const [
                              DropdownMenuItem(value: 'viewer', child: Text('Chỉ xem')),
                              DropdownMenuItem(value: 'proposer', child: Text('Gợi ý')),
                              DropdownMenuItem(value: 'contributor', child: Text('Chỉnh sửa')),
                            ],
                            onChanged: (val) {
                              if (val != null) _updateRole(m, val);
                            },
                          ),
                          if (widget.onRemoveMember != null)
                            IconButton(
                              tooltip: 'Xóa quyền',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.close_rounded, size: 18, color: cs.error),
                              onPressed: () => _removeMember(m),
                            ),
                        ],
                      ],
                    ),
                  ),
            ],
            const SizedBox(height: 8),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: cs.error,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                ),
              ),
              onPressed: _busy ? null : _revoke,
              icon: const Icon(Icons.link_off_rounded, size: 18),
              label: const Text('Hủy chia sẻ'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Material 3 Expressive (M3E) bottom sheet for joining a shared note
/// immediately by entering its permanent 9-digit ID + active 8-digit code.
class JoinShareSheet extends StatefulWidget {
  final Future<CollabJoinResult> Function(String shareNoteId, String code) onJoin;

  const JoinShareSheet({super.key, required this.onJoin});

  static Future<CollabJoinResult?> show(
    BuildContext context, {
    required Future<CollabJoinResult> Function(String shareNoteId, String code) onJoin,
  }) {
    return showModalBottomSheet<CollabJoinResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
      builder: (_) => JoinShareSheet(onJoin: onJoin),
    );
  }

  @override
  State<JoinShareSheet> createState() => _JoinShareSheetState();
}

class _JoinShareSheetState extends State<JoinShareSheet> {
  final TextEditingController _idCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _idCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final id = _idCtrl.text.replaceAll(RegExp(r'\D'), '');
    final code = _codeCtrl.text.replaceAll(RegExp(r'\D'), '');
    if (id.length != 9) {
      setState(() => _errorText = 'ID ghi chú phải gồm đúng 9 chữ số.');
      return;
    }
    if (code.length != 8) {
      setState(() => _errorText = 'Mã chia sẻ phải gồm đúng 8 chữ số.');
      return;
    }

    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final result = await widget.onJoin(id, code);
      if (!mounted) return;
      Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = e.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: cs.outlineVariant,
                  borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                ),
              ),
            ),
            Text(
              'Tham gia ghi chú',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Nhập ID ghi chú (9 số) và mã truy cập (8 số) để mở ngay.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _idCtrl,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(9),
              ],
              style: M3ETokens.monoStyle(fontSize: 20, fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                labelText: 'ID ghi chú (9 số)',
                hintText: '482910537',
                prefixIcon: const Icon(Icons.tag_rounded),
                filled: true,
                fillColor: cs.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _codeCtrl,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              style: M3ETokens.monoStyle(fontSize: 22, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                labelText: 'Mã truy cập (8 số)',
                hintText: '12345678',
                prefixIcon: const Icon(Icons.pin_outlined),
                filled: true,
                fillColor: cs.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _errorText!,
                  style: TextStyle(color: cs.onErrorContainer, fontSize: 13),
                ),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                ),
                padding: const EdgeInsets.symmetric(vertical: 15),
              ),
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login_rounded, size: 20),
              label: const Text('Tham gia ngay'),
            ),
          ],
        ),
      ),
    );
  }
}
