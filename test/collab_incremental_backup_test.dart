import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/note_share_helper.dart';

void main() {
  setUp(() {
    NoteShareHelper.forceLocalTest = true;
    LocalTestShareStore.instance.reset();
    NoteShareHelper.clearBackupCache();
  });

  tearDown(() {
    NoteShareHelper.forceLocalTest = null;
    NoteShareHelper.clearBackupCache();
  });

  test('fetchDecodedBackupRevisions syncs incrementally via after_seq and caches hits', () async {
    const projectId = 'proj_inc_test';
    const noteId = 42;

    // 1. Push initial keyframe (seq=1)
    final p1 = await NoteShareHelper.pushBackupCommit(
      projectId: projectId,
      previousText: '',
      currentText: 'Ban goc ban dau',
      forceKeyframe: true,
    );
    expect(p1, isNotNull);
    expect(p1!.serverSeq, 1);

    // First fetch pulls seq=1
    final f1 = await NoteShareHelper.fetchDecodedBackupRevisions(
      noteId: noteId,
      projectId: projectId,
    );
    expect(f1.nextSeq, 1);
    expect(f1.revisions.length, 1);
    expect(f1.revisions.first.content, 'Ban goc ban dau');

    // 2. Second fetch with NO new commits returns cached revisions cleanly
    final f2 = await NoteShareHelper.fetchDecodedBackupRevisions(
      noteId: noteId,
      projectId: projectId,
    );
    expect(f2.nextSeq, 1);
    expect(f2.revisions.length, 1);
    expect(f2.revisions.first.content, 'Ban goc ban dau');

    // 3. Push delta commit (seq=2)
    final p2 = await NoteShareHelper.pushBackupCommit(
      projectId: projectId,
      previousText: 'Ban goc ban dau',
      currentText: 'Ban goc ban dau + chinh sua moi',
      forceKeyframe: false,
      parentSeq: p1.serverSeq,
      baseSeq: p1.serverSeq,
    );
    expect(p2, isNotNull);
    expect(p2!.serverSeq, 2);

    // Third fetch asks with after_seq=1, decodes only seq=2, keeps seq=1 cached
    final f3 = await NoteShareHelper.fetchDecodedBackupRevisions(
      noteId: noteId,
      projectId: projectId,
    );
    expect(f3.nextSeq, 2);
    expect(f3.revisions.length, 2);
    expect(
      f3.revisions.map((r) => r.content).toSet(),
      {'Ban goc ban dau', 'Ban goc ban dau + chinh sua moi'},
    );
  });
}
