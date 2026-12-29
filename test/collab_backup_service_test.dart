import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note_revision.dart';
import 'package:note/services/collab_backup_service.dart';
import 'package:note/services/collab_crypto.dart';
import 'package:note/widgets/time_machine_sheet.dart';

void main() {
  test('Git-style delta backup encodes small patches, rebuilds accurately & enforces owner-only restore', () async {
    final epochKey = CollabCrypto.generateEpochKey();
    final longBase = List.generate(40, (i) => 'Dòng nội dung số $i của ghi chú nhóm.').join('\n');
    final edited1 = '$longBase\nUser A bổ sung dòng mới.';
    final edited2 = edited1.replaceFirst('số 5', 'số 5 (User B sửa)');

    // 1. Keyframe
    final kf = await CollabBackupService.encodeCommit(
      epochKeyBytes: epochKey,
      previousText: '',
      currentText: longBase,
      forceKeyframe: true,
    );
    expect(kf, isNotNull);
    expect(kf!.kind, 'keyframe');

    // 2. Delta 1 (much smaller than keyframe!)
    final d1 = await CollabBackupService.encodeCommit(
      epochKeyBytes: epochKey,
      previousText: longBase,
      currentText: edited1,
      forceKeyframe: false,
    );
    expect(d1, isNotNull);
    expect(d1!.kind, 'delta');
    expect(d1.byteSize, lessThan(kf.byteSize));

    // 3. Delta 2
    final d2 = await CollabBackupService.encodeCommit(
      epochKeyBytes: epochKey,
      previousText: edited1,
      currentText: edited2,
      forceKeyframe: false,
    );
    expect(d2, isNotNull);

    final now = DateTime.utc(2026, 12, 29, 10, 30);
    final commits = [
      CollabBackupCommit(
        commitId: 'c1',
        projectId: 'p1',
        serverSeq: 1,
        parentSeq: 0,
        baseSeq: 1,
        kind: kf.kind,
        authorId: 'owner',
        authorName: 'admin',
        epochId: 1,
        ciphertextB64: kf.ciphertextB64,
        byteSize: kf.byteSize,
        summaryStats: kf.summaryStats,
        startedAt: now,
        committedAt: now,
      ),
      CollabBackupCommit(
        commitId: 'c2',
        projectId: 'p1',
        serverSeq: 2,
        parentSeq: 1,
        baseSeq: 1,
        kind: d1.kind,
        authorId: 'user_a',
        authorName: 'An',
        epochId: 1,
        ciphertextB64: d1.ciphertextB64,
        byteSize: d1.byteSize,
        summaryStats: d1.summaryStats,
        startedAt: now,
        committedAt: now,
      ),
      CollabBackupCommit(
        commitId: 'c3',
        projectId: 'p1',
        serverSeq: 3,
        parentSeq: 2,
        baseSeq: 1,
        kind: d2!.kind,
        authorId: 'user_b',
        authorName: 'Bình',
        epochId: 1,
        ciphertextB64: d2.ciphertextB64,
        byteSize: d2.byteSize,
        summaryStats: d2.summaryStats,
        startedAt: now,
        committedAt: now,
      ),
    ];

    final at1 = await CollabBackupService.rebuildAtSeq(
      commits: commits,
      targetSeq: 1,
      epochKeys: {1: epochKey},
    );
    final at2 = await CollabBackupService.rebuildAtSeq(
      commits: commits,
      targetSeq: 2,
      epochKeys: {1: epochKey},
    );
    final at3 = await CollabBackupService.rebuildAtSeq(
      commits: commits,
      targetSeq: 3,
      epochKeys: {1: epochKey},
    );
    expect(at1, longBase);
    expect(at2, edited1);
    expect(at3, edited2);

    // Owner-only restore RBAC check
    expect(CollabBackupService.canRestore('owner'), isTrue);
    expect(CollabBackupService.canRestore(null), isTrue);
    expect(CollabBackupService.canRestore('contributor'), isFalse);
    expect(CollabBackupService.canRestore('proposer'), isFalse);
    expect(CollabBackupService.canRestore('viewer'), isFalse);
  });

  test('Idle debounce groups rapid keystrokes into a single commit', () async {
    final service = CollabBackupService(idleDelay: const Duration(milliseconds: 50));
    addTearDown(service.dispose);

    final committed = <String>[];
    Future<void> onCommit(String base, String next, bool kf, DateTime s, DateTime e) async {
      committed.add('$base->$next:$kf');
    }

    service.recordEdit(previousBaseline: 'Xin', currentText: 'Xin c', onCommit: onCommit);
    service.recordEdit(previousBaseline: 'Xin c', currentText: 'Xin chào', onCommit: onCommit);
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(committed, ['Xin->Xin chào:true']);
  });

  testWidgets('TimeMachineSheet hides restore button for non-owners', (tester) async {
    final revs = [
      NoteRevision(
        id: 1,
        noteId: 10,
        title: 'Test',
        content: '[{"insert":"Bản cũ\\n"}]',
        label: 'Mốc sao lưu',
        savedAt: DateTime.utc(2026, 12, 29, 10, 30),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimeMachineSheet(
            revisions: revs,
            currentPlainText: 'Bản mới\n',
            canRestore: false,
            onRestore: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Khôi phục'), findsNothing);
    expect(find.text('Chỉ xem'), findsOneWidget);
    expect(find.byTooltip('Chỉ chủ ghi chú mới khôi phục'), findsOneWidget);
  });
}
