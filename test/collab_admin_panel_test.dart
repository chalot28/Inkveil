import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/note_share_helper.dart';
import 'package:note/widgets/collab_admin_panel.dart';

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
}
