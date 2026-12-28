import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/collab_api_client.dart';
import 'package:note/widgets/collab_share_sheets.dart';

void main() {
  testWidgets('ShareNoteSheet displays 9-digit ID, 8-digit code, rotates code, and keeps ID permanent', (tester) async {
    var codeCounter = 0;
    final initial = CollabShareInvite(
      projectId: 'p1',
      shareNoteId: '482910537',
      code: '12345678',
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 30)),
      titleHint: 'Kế hoạch Q3',
    );
    var revoked = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShareNoteSheet(
            titleHint: 'Kế hoạch Q3',
            initialInvite: initial,
            onRotateCode: () async {
              codeCounter++;
              return CollabShareInvite(
                projectId: 'p1',
                shareNoteId: '482910537',
                code: '8765432$codeCounter',
                expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 30)),
                titleHint: 'Kế hoạch Q3',
              );
            },
            onRevoke: () async {
              revoked = true;
            },
          ),
        ),
      ),
    );

    expect(find.text('482 910 537'), findsOneWidget);
    expect(find.text('1234 5678'), findsOneWidget);

    await tester.tap(find.text('Tạo mã mới'));
    await tester.pumpAndSettle();

    expect(find.text('482 910 537'), findsOneWidget);
    expect(find.text('8765 4321'), findsOneWidget);

    await tester.tap(find.text('Hủy chia sẻ'));
    await tester.pumpAndSettle();
    expect(revoked, isTrue);
  });

  testWidgets('JoinShareSheet validates 9-digit ID and 8-digit code and submits immediately', (tester) async {
    String? gotId;
    String? gotCode;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: JoinShareSheet(
            onJoin: (id, code) async {
              gotId = id;
              gotCode = code;
              return const CollabJoinResult(
                projectId: 'p1',
                shareNoteId: '482910537',
                ownerId: 'owner1',
                titleHint: 'Kế hoạch Q3',
                snapshotPayload: '',
                wrappedKey: '',
              );
            },
          ),
        ),
      ),
    );

    // Invalid length shows inline error
    await tester.tap(find.text('Tham gia ngay'));
    await tester.pumpAndSettle();
    expect(find.textContaining('9 chữ số'), findsOneWidget);

    // Valid input submits immediately
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '482910537');
    await tester.enterText(fields.at(1), '87654321');
    await tester.tap(find.text('Tham gia ngay'));
    await tester.pumpAndSettle();

    expect(gotId, '482910537');
    expect(gotCode, '87654321');
  });
}
