import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/quill_delta.dart';
import 'package:uuid/uuid.dart';
import '../models/collab_models.dart';
import '../services/collab_api_client.dart';
import '../services/collab_crypto.dart';
import '../services/collab_sync_engine.dart';
import '../widgets/collab_share_sheets.dart';

/// Full interactive workspace UI for Inkveil's team collaboration engine.
///
/// Features:
/// - Epoch badge, sync cursor (`Seq #N`), and online/local sync button.
/// - Active member switcher (Owner / An / Bình) to test permissions,
///   auto-commit vs. proposal queue, and stale-epoch quarantine.
/// - Inline presence indicator (`HMAC-SHA256` opaque slot token).
/// - In-context **Ghost Swap Preview** (`Xem thử`) that swaps the block text
///   in place without mutating `main`, with 1-tap `Chấp thuận` / `Từ chối`.
/// - Isolated `TABLE_CELL_DELTA` editing per `(rowId, colId)`.
/// - Per-block blame history sheet (`BlockEvent`).
/// - Quarantine sheet for malformed / invalid-signature / stale-epoch packets.
class CollabWorkspaceScreen extends StatefulWidget {
  final String projectId;
  final CollabApiClient? apiClient;

  const CollabWorkspaceScreen({
    super.key,
    this.projectId = 'proj_inkveil_team_demo',
    this.apiClient,
  });

  @override
  State<CollabWorkspaceScreen> createState() => _CollabWorkspaceScreenState();
}

class _CollabWorkspaceScreenState extends State<CollabWorkspaceScreen> {
  final Uuid _uuid = const Uuid();
  late final CollabApiClient _api;

  bool _initializing = true;
  bool _syncing = false;
  int _localSeq = 0;
  String _activeUserId = 'owner';
  String? _statusMessage;

  CollabSyncEngine? _engine;
  final Map<String, SimpleKeyPair> _signingKeys = {};
  final Map<String, SimpleKeyPair> _exchangeKeys = {};
  final Map<String, String> _activePreviewByBlock = {};
  final Map<String, String> _presenceBySlot = {};
  String? _localShareNoteId;
  CollabShareInvite? _localActiveInvite;

  static const List<String> _memberOrder = ['owner', 'userA', 'userB'];
  static const Map<String, String> _memberNames = {
    'owner': 'Chủ dự án',
    'userA': 'An (Mục 1)',
    'userB': 'Bình (Mục 2)',
  };

  @override
  void initState() {
    super.initState();
    _api = widget.apiClient ?? CollabApiClient();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final ownerSign = await CollabCrypto.generateSigningKeyPair();
    final aSign = await CollabCrypto.generateSigningKeyPair();
    final bSign = await CollabCrypto.generateSigningKeyPair();
    _signingKeys['owner'] = ownerSign;
    _signingKeys['userA'] = aSign;
    _signingKeys['userB'] = bSign;

    _exchangeKeys['owner'] = await CollabCrypto.generateExchangeKeyPair();
    _exchangeKeys['userA'] = await CollabCrypto.generateExchangeKeyPair();
    _exchangeKeys['userB'] = await CollabCrypto.generateExchangeKeyPair();

    final pubKeys = {
      'owner': await CollabCrypto.exportPublicKeyB64(ownerSign),
      'userA': await CollabCrypto.exportPublicKeyB64(aSign),
      'userB': await CollabCrypto.exportPublicKeyB64(bSign),
    };

    final epoch1Key = CollabCrypto.generateEpochKey();
    final epoch1 = EpochRecord(
      epochId: 1,
      publishedAtSeq: 0,
      keyBytes: epoch1Key,
      memberRoles: const {
        'owner': CollabRole.owner,
        'userA': CollabRole.contributor,
        'userB': CollabRole.contributor,
      },
      sectionAssignments: const {
        'userA': {'sec_1'},
        'userB': {'sec_2'},
      },
    );

    final engine = CollabSyncEngine(
      projectId: widget.projectId,
      localUserId: 'owner',
      initialEpoch: epoch1,
      memberPublicKeys: pubKeys,
      localExchangeKeyPair: _exchangeKeys['owner'],
    );
    _engine = engine;

    // Seed initial collaborative document blocks (text + table)
    final seed1 = await _buildSignedMutation(
      authorId: 'owner',
      epochId: 1,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_intro',
        'section_id': 'sec_1',
        'order_key': 'a',
        'delta': (Delta()..insert('Mục tiêu quý 3: Hoàn thiện đồng bộ E2EE cho nhóm 30 người.\n')).toJson(),
      },
    );
    final seed2 = await _buildSignedMutation(
      authorId: 'owner',
      epochId: 1,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_arch',
        'section_id': 'sec_2',
        'order_key': 'b',
        'delta': (Delta()..insert('Kiến trúc: Append-only server_seq + chữ ký Ed25519 + Epoch Key.\n')).toJson(),
      },
    );
    final seedTable = await _buildSignedMutation(
      authorId: 'owner',
      epochId: 1,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_table',
        'section_id': 'sec_1',
        'order_key': 'c',
        'delta': (Delta()..insert('[Bảng tiến độ]\n')).toJson(),
      },
    );
    final seedCell1 = await _buildSignedMutation(
      authorId: 'owner',
      epochId: 1,
      type: CollabMutationType.tableCellDelta,
      payload: {
        'block_id': 'b_table',
        'row_id': 'r1',
        'col_id': 'c1',
        'base_version': 0,
        'delta': (Delta()..insert('Sync Engine MVP')).toJson(),
      },
    );
    final seedCell2 = await _buildSignedMutation(
      authorId: 'owner',
      epochId: 1,
      type: CollabMutationType.tableCellDelta,
      payload: {
        'block_id': 'b_table',
        'row_id': 'r1',
        'col_id': 'c2',
        'base_version': 0,
        'delta': (Delta()..insert('Hoàn thành')).toJson(),
      },
    );

    await engine.applyOrderedMutations([
      seed1,
      seed2,
      seedTable,
      seedCell1,
      seedCell2,
    ]);

    // Seed one sample pending proposal so Ghost Swap Preview is ready immediately
    final propSample = await _buildSignedMutation(
      authorId: 'userB',
      epochId: 1,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': 'b_intro',
        'base_version': 1,
        'delta': (Delta()
              ..retain(58)
              ..insert(' (Bình đề xuất bổ sung benchmark offline)'))
            .toJson(),
      },
    );
    await engine.applyOrderedMutations([propSample]);

    // Simulate HMAC presence slot for userA on b_intro
    final slot = CollabCrypto.computePresenceSlot(
      projectEpochKey: engine.currentEpoch.keyBytes,
      blockId: 'b_intro',
    );
    _presenceBySlot[slot] = _memberNames['userA']!;

    if (!mounted) return;
    setState(() {
      _initializing = false;
      _statusMessage = _api.isConfigured
          ? 'Sẵn sàng đồng bộ server-go'
          : 'Chế độ sandbox local (chưa cấu hình JWT/server)';
    });
  }

  Future<WireMutation> _buildSignedMutation({
    required String authorId,
    required int epochId,
    required CollabMutationType type,
    required Map<String, dynamic> payload,
    int? overrideSeq,
  }) async {
    final engine = _engine!;
    final epoch = engine.epochs[epochId]!;
    final ct = await CollabCrypto.encryptPayload(
      epochKeyBytes: epoch.keyBytes,
      payload: payload,
    );
    final signKey = _signingKeys[authorId]!;
    final pubB64 = await CollabCrypto.exportPublicKeyB64(signKey);
    final seq = overrideSeq ?? (++_localSeq);
    final unsigned = WireMutation(
      mutationId: _uuid.v4(),
      projectId: widget.projectId,
      serverSeq: seq,
      epochId: epochId,
      authorId: authorId,
      authorPublicKeyB64: pubB64,
      typeName: type.name,
      ciphertextB64: ct,
      signatureB64: '',
      createdAt: DateTime.now().toUtc(),
    );
    return CollabCrypto.signEnvelope(unsigned: unsigned, signingKeyPair: signKey);
  }

  Future<void> _syncWithServer() async {
    final engine = _engine;
    if (engine == null || _syncing) return;
    if (!_api.isConfigured) {
      setState(() {
        _statusMessage = 'Chưa cấu hình SYNC_WORKER_URL / APP_SIGNING_SECRET — đang chạy local.';
      });
      return;
    }

    setState(() => _syncing = true);
    try {
      final result = await _api.pullMutations(
        projectId: widget.projectId,
        afterSeq: engine.lastAppliedSeq,
      );
      await engine.applyOrderedMutations(result.mutations);
      final slots = await _api.listPresence(projectId: widget.projectId);
      final nextPresence = <String, String>{};
      for (final s in slots) {
        nextPresence[s.presenceSlot] =
            s.displayName.isNotEmpty ? s.displayName : s.userId;
      }
      if (!mounted) return;
      setState(() {
        _presenceBySlot
          ..clear()
          ..addAll(nextPresence);
        _statusMessage = 'Đã đồng bộ ${result.mutations.length} gói (Seq #${engine.lastAppliedSeq})';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Lỗi đồng bộ: $e');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _editBlockText(CollabBlock block) async {
    final currentText = _deltaPlainText(block.delta).replaceAll(RegExp(r'\n$'), '');
    final ctrl = TextEditingController(text: currentText);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sửa đoạn (${block.blockId})'),
        content: TextField(
          controller: ctrl,
          maxLines: 5,
          decoration: InputDecoration(
            hintText: 'Nhập nội dung...',
            helperText:
                'Đang thao tác: ${_memberNames[_activeUserId]} • Epoch ${_engine!.currentEpochId}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Gửi thay đổi'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated == null || updated == currentText) return;

    final engine = _engine!;
    final delta = Delta()
      ..delete(currentText.length)
      ..insert(updated);
    final m = await _buildSignedMutation(
      authorId: _activeUserId,
      epochId: engine.currentEpochId,
      type: CollabMutationType.blockDelta,
      payload: {
        'block_id': block.blockId,
        'base_version': block.version,
        'delta': delta.toJson(),
      },
    );
    await engine.applyOrderedMutations([m]);
    if (!mounted) return;
    setState(() {
      final isProposal = engine.proposals.containsKey(m.mutationId);
      _statusMessage = isProposal
          ? 'Đã gửi vào hàng chờ duyệt (không đủ quyền ghi trực tiếp).'
          : 'Đã ghi trực tiếp vào bản chính (Seq #${m.serverSeq}).';
    });
  }

  Future<void> _editTableCell(CollabBlock block, String rowId, String colId) async {
    final key = CollabBlock.cellKey(rowId, colId);
    final existing = block.tableCells[key];
    final currentText = existing == null ? '' : _deltaPlainText(existing);
    final baseVer = block.tableCellVersions[key] ?? 0;

    final ctrl = TextEditingController(text: currentText);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Sửa ô ($rowId, $colId) — TABLE_CELL_DELTA'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            hintText: 'Giá trị ô bảng...',
            helperText: 'Chỉ sửa riêng ô này, không đụng độ ô khác.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Lưu ô'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated == null || updated == currentText) return;

    final engine = _engine!;
    final delta = Delta();
    if (currentText.isNotEmpty) delta.delete(currentText.length);
    delta.insert(updated);

    final m = await _buildSignedMutation(
      authorId: _activeUserId,
      epochId: engine.currentEpochId,
      type: CollabMutationType.tableCellDelta,
      payload: {
        'block_id': block.blockId,
        'row_id': rowId,
        'col_id': colId,
        'base_version': baseVer,
        'delta': delta.toJson(),
      },
    );
    await engine.applyOrderedMutations([m]);
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Đã cập nhật ô $key (Seq #${m.serverSeq}).';
    });
  }

  Future<void> _rotateEpochAndRevokeUserB() async {
    final engine = _engine!;
    final nextEpochId = engine.currentEpochId + 1;
    final newKey = CollabCrypto.generateEpochKey();
    final wrappedForOwner = await CollabCrypto.wrapEpochKey(
      epochKeyBytes: newKey,
      recipientPublicKey: await _exchangeKeys['owner']!.extractPublicKey(),
    );
    final wrappedForA = await CollabCrypto.wrapEpochKey(
      epochKeyBytes: newKey,
      recipientPublicKey: await _exchangeKeys['userA']!.extractPublicKey(),
    );

    final m = await _buildSignedMutation(
      authorId: 'owner',
      epochId: engine.currentEpochId,
      type: CollabMutationType.epochRotate,
      payload: {
        'new_epoch_id': nextEpochId,
        'revoked_user_ids': ['userB'],
        'wrapped_keys': {
          'owner': wrappedForOwner,
          'userA': wrappedForA,
        },
        'member_roles': {
          'owner': 'owner',
          'userA': 'contributor',
          'userB': 'revoked',
        },
        'section_assignments': {
          'userA': ['sec_1'],
        },
      },
    );
    await engine.applyOrderedMutations([m]);
    if (!mounted) return;
    setState(() {
      _statusMessage =
          'Đã xoay sang Epoch $nextEpochId và thu hồi quyền của Bình.';
    });
  }

  Future<void> _simulatePoisonPill() async {
    final engine = _engine!;
    final bad = await _buildSignedMutation(
      authorId: 'userA',
      epochId: engine.currentEpochId,
      type: CollabMutationType.blockCreate,
      payload: {
        'block_id': 'b_bad',
        'section_id': 'sec_1',
        'order_key': 'z',
        'delta': 'BROKEN_NON_LIST_DELTA',
      },
    );
    await engine.applyOrderedMutations([bad]);
    if (!mounted) return;
    setState(() {
      _statusMessage =
          'Gói lỗi Seq #${bad.serverSeq} đã vào Quarantine, cursor vẫn tiến lên #${engine.lastAppliedSeq}.';
    });
  }

  String _randomDigits(int count) {
    final rng = Random.secure();
    return List.generate(count, (_) => rng.nextInt(10).toString()).join();
  }

  Future<CollabShareInvite> _createOrRotateShare() async {
    if (_api.isConfigured) {
      return _api.createShareInvite(
        projectId: widget.projectId,
        titleHint: 'Ghi chú cộng tác',
      );
    }
    _localShareNoteId ??= _randomDigits(9);
    final invite = CollabShareInvite(
      projectId: widget.projectId,
      shareNoteId: _localShareNoteId!,
      code: _randomDigits(8),
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 30)),
      titleHint: 'Ghi chú cộng tác (Sandbox)',
    );
    _localActiveInvite = invite;
    return invite;
  }

  Future<void> _openShareSheet() async {
    try {
      final invite = await _createOrRotateShare();
      if (!mounted) return;
      await ShareNoteSheet.show(
        context,
        titleHint: invite.titleHint,
        initialInvite: invite,
        onRotateCode: _createOrRotateShare,
        onRevoke: () async {
          if (_api.isConfigured) {
            await _api.revokeShareInvite(projectId: widget.projectId);
          } else {
            _localActiveInvite = null;
          }
          if (!mounted) return;
          setState(() {
            _statusMessage = 'Đã hủy mã chia sẻ (giữ nguyên ID 9 số vĩnh viễn).';
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Không thể tạo mã chia sẻ: $e');
    }
  }

  Future<void> _openJoinSheet() async {
    final joined = await JoinShareSheet.show(
      context,
      onJoin: (shareNoteId, code) async {
        if (_api.isConfigured) {
          return _api.joinShareInvite(shareNoteId: shareNoteId, code: code);
        }
        final active = _localActiveInvite;
        if (active == null ||
            active.shareNoteId != shareNoteId ||
            active.code != code ||
            active.expiresAt.isBefore(DateTime.now().toUtc())) {
          throw StateError('ID 9 số hoặc mã 8 số không đúng / đã hết hạn.');
        }
        return CollabJoinResult(
          projectId: active.projectId,
          shareNoteId: active.shareNoteId,
          ownerId: 'owner',
          titleHint: active.titleHint,
          snapshotPayload: '',
          wrappedKey: '',
        );
      },
    );
    if (joined != null && mounted) {
      setState(() {
        _statusMessage =
            'Đã tham gia ghi chú ID ${formatNineDigitId(joined.shareNoteId)}!';
      });
    }
  }

  void _showBlameSheet(String blockId) {
    final engine = _engine!;
    final events = engine.events
        .where((e) => e.blockId == blockId || e.blockId == '_project')
        .toList()
        .reversed
        .toList();

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text(
            'Lịch sử chỉnh sửa • $blockId',
            style: Theme.of(ctx).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          for (final ev in events)
            ListTile(
              dense: true,
              leading: CircleAvatar(
                radius: 14,
                child: Text('${ev.serverSeq}', style: const TextStyle(fontSize: 11)),
              ),
              title: Text('${ev.action}${ev.cellKey != null ? ' (${ev.cellKey})' : ''}'),
              subtitle: Text(
                'Tác giả: ${_memberNames[ev.authorId] ?? ev.authorId}'
                '${ev.reviewerId != null ? ' • Duyệt: ${_memberNames[ev.reviewerId] ?? ev.reviewerId}' : ''}'
                ' • Epoch ${ev.epochId}'
                '${ev.summary != null ? ' • ${ev.summary}' : ''}',
              ),
            ),
        ],
      ),
    );
  }

  void _showQuarantineSheet() {
    final engine = _engine!;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Quarantine / Gói bị bỏ qua (${engine.quarantine.length})',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _simulatePoisonPill();
                },
                icon: const Icon(Icons.bug_report_outlined, size: 18),
                label: const Text('Giả lập gói lỗi'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (engine.quarantine.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Chưa có gói lỗi hoặc chữ ký sai.'),
            )
          else
            for (final q in engine.quarantine.reversed)
              ListTile(
                dense: true,
                leading: const Icon(Icons.shield_outlined, color: Colors.orange),
                title: Text('Seq #${q.serverSeq} • ${q.reason}'),
                subtitle: Text('Từ: ${q.authorId}${q.errorDetail != null ? '\n${q.errorDetail}' : ''}'),
              ),
        ],
      ),
    );
  }

  String _deltaPlainText(Delta delta) {
    final buf = StringBuffer();
    for (final op in delta.toList()) {
      if (op.isInsert && op.data is String) {
        buf.write(op.data as String);
      }
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cộng tác nhóm'),
        actions: [
          IconButton(
            tooltip: 'Chia sẻ (ID 9 số + mã 8 số)',
            onPressed: engine == null ? null : _openShareSheet,
            icon: const Icon(Icons.share_outlined),
          ),
          IconButton(
            tooltip: 'Tham gia bằng mã',
            onPressed: engine == null ? null : _openJoinSheet,
            icon: const Icon(Icons.group_add_outlined),
          ),
          IconButton(
            tooltip: 'Quarantine / Gói lỗi',
            onPressed: engine == null ? null : _showQuarantineSheet,
            icon: Badge(
              isLabelVisible: engine != null && engine.quarantine.isNotEmpty,
              label: Text('${engine?.quarantine.length ?? 0}'),
              child: const Icon(Icons.shield_outlined),
            ),
          ),
          IconButton(
            tooltip: 'Xoay Epoch & thu hồi Bình',
            onPressed: (engine == null || _activeUserId != 'owner')
                ? null
                : _rotateEpochAndRevokeUserB,
            icon: const Icon(Icons.key_outlined),
          ),
          IconButton(
            tooltip: 'Đồng bộ server-go',
            onPressed: (engine == null || _syncing) ? null : _syncWithServer,
            icon: _syncing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
        ],
      ),
      body: _initializing || engine == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                // Top telemetry & active member bar
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(
                      avatar: const Icon(Icons.lock_outline, size: 16),
                      label: Text('Epoch ${engine.currentEpochId}'),
                    ),
                    Chip(
                      avatar: const Icon(Icons.linear_scale, size: 16),
                      label: Text('Seq #${engine.lastAppliedSeq}'),
                    ),
                    Chip(
                      avatar: const Icon(Icons.pending_actions_outlined, size: 16),
                      label: Text(
                        '${engine.proposals.values.where((p) => p.status == ProposalStatus.pending || p.status == ProposalStatus.quarantined).length} chờ duyệt',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<String>(
                    segments: _memberOrder
                        .map(
                          (id) => ButtonSegment<String>(
                            value: id,
                            label: Text(_memberNames[id]!),
                          ),
                        )
                        .toList(),
                    selected: {_activeUserId},
                    onSelectionChanged: (s) => setState(() => _activeUserId = s.first),
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _statusMessage!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 16),

                // Render sorted blocks
                for (final block in (engine.blocks.values.toList()
                  ..sort((a, b) => a.orderKey.compareTo(b.orderKey))))
                  _buildBlockCard(context, engine, block),
              ],
            ),
    );
  }

  Widget _buildBlockCard(
    BuildContext context,
    CollabSyncEngine engine,
    CollabBlock block,
  ) {
    final cs = Theme.of(context).colorScheme;
    final pendingProposals = engine.proposals.values
        .where((p) =>
            p.blockId == block.blockId &&
            (p.status == ProposalStatus.pending ||
                p.status == ProposalStatus.quarantined))
        .toList();

    final previewProposalId = _activePreviewByBlock[block.blockId];
    final previewProposal = previewProposalId != null
        ? engine.proposals[previewProposalId]
        : null;
    final displayedBlock = (previewProposal != null &&
            (previewProposal.status == ProposalStatus.pending ||
                previewProposal.status == ProposalStatus.quarantined))
        ? engine.previewProposal(previewProposal.proposalId)
        : block;

    final presenceSlot = CollabCrypto.computePresenceSlot(
      projectEpochKey: engine.currentEpoch.keyBytes,
      blockId: block.blockId,
    );
    final activeTyper = _presenceBySlot[presenceSlot];

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: previewProposal != null
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.45),
          width: previewProposal != null ? 1.8 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '${block.sectionId} • #${block.blockId} (v${block.version})',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                ),
                const Spacer(),
                if (activeTyper != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.tertiaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '$activeTyper đang sửa...',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: cs.onTertiaryContainer,
                          ),
                    ),
                  ),
              ],
            ),
            if (previewProposal != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Đang xem thử (Ghost Swap) đề xuất của '
                  '${_memberNames[previewProposal.authorId] ?? previewProposal.authorId} '
                  '• Chưa ghi đè bản chính',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (block.blockId == 'b_table')
              _buildTablePreview(context, displayedBlock)
            else
              Text(
                _deltaPlainText(displayedBlock.delta).trimRight(),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (block.blockId != 'b_table')
                  FilledButton.tonalIcon(
                    onPressed: () => _editBlockText(block),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Sửa đoạn'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => _showBlameSheet(block.blockId),
                  icon: const Icon(Icons.history, size: 16),
                  label: const Text('Lịch sử'),
                ),
                if (pendingProposals.isNotEmpty)
                  ActionChip(
                    avatar: const Icon(Icons.rate_review_outlined, size: 16),
                    label: Text('${pendingProposals.length} đề xuất chờ'),
                    onPressed: () {
                      final first = pendingProposals.first;
                      setState(() {
                        if (_activePreviewByBlock[block.blockId] ==
                            first.proposalId) {
                          _activePreviewByBlock.remove(block.blockId);
                        } else {
                          _activePreviewByBlock[block.blockId] = first.proposalId;
                        }
                      });
                    },
                  ),
              ],
            ),
            if (pendingProposals.isNotEmpty) ...[
              const Divider(height: 20),
              for (final p in pendingProposals)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_memberNames[p.authorId] ?? p.authorId} '
                          '(${p.status.name}${p.reason != null ? ': ${p.reason}' : ''})',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          if (_activePreviewByBlock[block.blockId] == p.proposalId) {
                            _activePreviewByBlock.remove(block.blockId);
                          } else {
                            _activePreviewByBlock[block.blockId] = p.proposalId;
                          }
                        }),
                        child: Text(
                          _activePreviewByBlock[block.blockId] == p.proposalId
                              ? 'Bản gốc'
                              : 'Xem thử',
                        ),
                      ),
                      if (engine.currentEpoch
                          .canReviewSection(_activeUserId, block.sectionId)) ...[
                        TextButton(
                          onPressed: () {
                            engine.acceptProposal(
                              p.proposalId,
                              reviewerId: _activeUserId,
                            );
                            setState(() {
                              _activePreviewByBlock.remove(block.blockId);
                              _statusMessage = 'Đã chấp thuận đề xuất của ${p.authorId}.';
                            });
                          },
                          child: const Text('Chấp thuận'),
                        ),
                        TextButton(
                          onPressed: () {
                            engine.rejectProposal(
                              p.proposalId,
                              reviewerId: _activeUserId,
                            );
                            setState(() {
                              _activePreviewByBlock.remove(block.blockId);
                              _statusMessage = 'Đã từ chối đề xuất của ${p.authorId}.';
                            });
                          },
                          child: const Text('Từ chối'),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTablePreview(BuildContext context, CollabBlock block) {
    final rows = ['r1', 'r2'];
    final cols = ['c1', 'c2'];
    return Table(
      border: TableBorder.all(
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
      children: [
        for (final r in rows)
          TableRow(
            children: [
              for (final c in cols)
                InkWell(
                  onTap: () => _editTableCell(block, r, c),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          block.tableCells[CollabBlock.cellKey(r, c)] != null
                              ? _deltaPlainText(
                                  block.tableCells[CollabBlock.cellKey(r, c)]!,
                                )
                              : '(trống)',
                        ),
                        if (block.tableCellAuthors[CollabBlock.cellKey(r, c)] !=
                            null)
                          Text(
                            block.tableCellAuthors[CollabBlock.cellKey(r, c)]!,
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
