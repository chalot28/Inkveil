import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/collab_models.dart';
import 'package:note/models/note_revision.dart';
import 'package:note/services/note_share_helper.dart';
import 'package:note/widgets/collab_admin_panel.dart';
import 'package:note/widgets/collab_milestone_rail.dart';

void main() {
  final store = LocalTestShareStore.instance;

  setUp(() {
    store.reset();
    NoteShareHelper.forceLocalTest = true;
  });

  tearDown(() {
    NoteShareHelper.forceLocalTest = null;
  });

  testWidgets('CollabAdminPanel shows live online count, contributions, role edit & remove', (tester) async {
    store.createOrRotate(
      projectId: 'note_panel_1',
      titleHint: 'Kế hoạch nhóm',
      snapshotPayload: '',
      defaultRole: 'contributor',
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 700,
            child: CollabAdminPanel(
              projectId: 'note_panel_1',
              isOwner: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Live stats: 2 online, 3 joined
    expect(find.text('Đang mở'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Đã tham gia'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    // 2. Exact members & exact words/chars contributed
    expect(find.text('Bạn (Chủ ghi chú)'), findsOneWidget);
    expect(find.text('An (Test)'), findsOneWidget);
    expect(find.text('Bình (Test)'), findsOneWidget);
    expect(find.text('31 từ • 142 ký tự'), findsOneWidget);
    expect(find.text('19 từ • 84 ký tự'), findsOneWidget);
    expect(find.text('7 từ • 32 ký tự'), findsOneWidget);

    // 3. Remove Bình (Test) -> joined count drops from 3 to 2
    final removeButtons = find.byTooltip('Xóa quyền');
    expect(removeButtons, findsNWidgets(2));
    await tester.ensureVisible(removeButtons.last);
    await tester.pumpAndSettle();
    await tester.tap(removeButtons.last);
    await tester.pumpAndSettle();

    expect(find.text('Bình (Test)'), findsNothing);
    expect(find.text('2'), findsNWidgets(2)); // 2 online AND 2 joined
  });

  test('LocalTestShareStore updateDefaultRole keeps code and ID intact', () {
    final inv = store.createOrRotate(
      projectId: 'note_keep_code',
      titleHint: 'Test giữ mã',
      snapshotPayload: '',
      defaultRole: 'contributor',
    );
    store.updateDefaultRole('note_keep_code', 'viewer');
    final joined = store.join(shareNoteId: inv.shareNoteId, code: inv.code);
    expect(joined.role, 'viewer');
    expect(joined.shareNoteId, inv.shareNoteId);
  });

  test('NoteShareHelper derives opaque HMAC presence slots and syncs idempotent mutations locally', () async {
    final slot = NoteShareHelper.computePresenceSlot(
      projectId: 'note_hmac_1',
      blockId: 'block_secret_42',
    );
    expect(slot.contains('block_secret_42'), isFalse);
    expect(base64Url.decode(slot).length, 32);

    final m = WireMutation(
      mutationId: 'mut_local_1',
      projectId: 'note_hmac_1',
      serverSeq: 0,
      epochId: 1,
      authorId: 'local_owner',
      authorPublicKeyB64: 'pub',
      typeName: CollabMutationType.blockDelta.name,
      ciphertextB64: 'ct',
      signatureB64: 'sig',
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final seq1 = await NoteShareHelper.pushEncryptedMutation(m);
    final seqDup = await NoteShareHelper.pushEncryptedMutation(m);
    expect(seq1, 1);
    expect(seqDup, 1);

    final pulled = await NoteShareHelper.pullEncryptedMutations(
      projectId: 'note_hmac_1',
      afterSeq: 0,
    );
    expect(pulled.nextSeq, 1);
    expect(pulled.mutations.single.mutationId, 'mut_local_1');
  });

  testWidgets('CollabMilestoneRail shows backup button, dots, count, and triggers callbacks', (tester) async {
    int backupClicks = 0;
    int? selectedIndex;
    final revisions = [
      NoteRevision(
        id: 2,
        noteId: 10,
        title: 'Bản 2',
        content: '[{"insert":"Mới\\n"}]',
        label: 'Mốc sao lưu',
        savedAt: DateTime.utc(2026, 12, 29, 10, 5),
      ),
      NoteRevision(
        id: 1,
        noteId: 10,
        title: 'Bản 1',
        content: '[{"insert":"Cũ\\n"}]',
        label: 'Đã lưu',
        savedAt: DateTime.utc(2026, 12, 29, 9, 40),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 400,
            child: CollabMilestoneRail(
              revisions: revisions,
              onCreateBackup: () => backupClicks++,
              onSelectRevision: (idx) => selectedIndex = idx,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2'), findsOneWidget);
    await tester.tap(find.byTooltip('Tạo mốc sao lưu'));
    expect(backupClicks, 1);

    await tester.tap(find.byType(InkWell).last);
    expect(selectedIndex, 1);

    // Collapse & expand toggle
    await tester.tap(find.byTooltip('Thu gọn mốc'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Tạo mốc sao lưu'), findsNothing);
    expect(find.byTooltip('Mở mốc sao lưu (2)'), findsOneWidget);

    await tester.tap(find.byTooltip('Mở mốc sao lưu (2)'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Tạo mốc sao lưu'), findsOneWidget);
  });
}
