import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/note_share_helper.dart';

void main() {
  final store = LocalTestShareStore.instance;

  setUp(() {
    store.reset();
    NoteShareHelper.forceLocalTest = true;
  });

  tearDown(() {
    NoteShareHelper.forceLocalTest = null;
  });

  test('local share store creates permanent ID, rotates code, enforces role & revoke', () {
    // 1. Create share with default role `proposer`
    final inv1 = store.createOrRotate(
      projectId: 'note_test_1',
      titleHint: 'Ghi chú test',
      snapshotPayload: '[{"insert":"Xin chao\\n"}]',
      defaultRole: 'proposer',
    );
    expect(inv1.shareNoteId.length, 9);
    expect(inv1.code.length, 8);
    expect(inv1.defaultRole, 'proposer');

    // 2. Rotate keeps the permanent 9-digit ID and updates role
    final inv2 = store.createOrRotate(
      projectId: 'note_test_1',
      titleHint: 'Ghi chú test',
      snapshotPayload: '[{"insert":"Xin chao\\n"}]',
      defaultRole: 'viewer',
    );
    expect(inv2.shareNoteId, inv1.shareNoteId);
    expect(inv2.defaultRole, 'viewer');

    // 3. Wrong code fails
    expect(
      () => store.join(shareNoteId: inv2.shareNoteId, code: inv2.code == '00000000' ? '11111111' : '00000000'),
      throwsA(isA<StateError>()),
    );

    // 4. Correct code joins with assigned role `viewer`
    final joined = store.join(shareNoteId: inv2.shareNoteId, code: inv2.code);
    expect(joined.projectId, 'note_test_1');
    expect(joined.role, 'viewer');

    // 5. Member list supports role change and removal (owner protected)
    final initialMembers = store.listMembers('note_test_1');
    expect(initialMembers.length, 3);
    store.updateMemberRole(projectId: 'note_test_1', userId: 'local_an', role: 'contributor');
    expect(
      store.listMembers('note_test_1').firstWhere((m) => m.userId == 'local_an').role,
      'contributor',
    );
    store.removeMember(projectId: 'note_test_1', userId: 'local_binh');
    expect(store.listMembers('note_test_1').length, 2);
    store.removeMember(projectId: 'note_test_1', userId: 'local_owner');
    expect(store.listMembers('note_test_1').any((m) => m.userId == 'local_owner'), isTrue);

    // 6. Revoke invalidates active code
    store.revoke('note_test_1');
    expect(
      () => store.join(shareNoteId: inv2.shareNoteId, code: inv2.code),
      throwsA(isA<StateError>()),
    );
  });
}
