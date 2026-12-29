import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note_revision.dart';
import 'package:note/widgets/inline_revision_diff_view.dart';

void main() {
  testWidgets('InlineRevisionDiffView renders single milestone and jumps without assertions', (tester) async {
    final rev = NoteRevision(
      noteId: 1,
      title: 'Test',
      content: '[{"insert":"Dong mot\\nDong hai cu\\nDong ba\\n"}]',
      label: 'Tự động sao lưu · linh_collab',
      savedAt: DateTime(2026, 12, 29, 11, 0),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InlineRevisionDiffView(
            revision: rev,
            currentPlainText: 'Dong mot\nDong hai moi duoc sua\nDong ba\nDong bon them moi\n',
            canRestore: true,
            onRestore: () {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('linh_collab'), findsWidgets);
    expect(find.text('Khôi phục'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Step forward and backward through changed paragraphs
    await tester.tap(find.byTooltip('Đoạn tiếp theo'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Đoạn trước'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('InlineRevisionDiffView all-authors mode filters authors cleanly', (tester) async {
    final revs = [
      NoteRevision(
        noteId: 1,
        title: 'Test',
        content: '[{"insert":"Ban goc\\n"}]',
        label: 'Mốc sao lưu · admin',
        savedAt: DateTime(2026, 12, 29, 10, 0),
      ),
      NoteRevision(
        noteId: 1,
        title: 'Test',
        content: '[{"insert":"Ban goc\\nPhan cua linh\\n"}]',
        label: 'Tự động sao lưu · linh_collab',
        savedAt: DateTime(2026, 12, 29, 10, 10),
      ),
      NoteRevision(
        noteId: 1,
        title: 'Test',
        content: '[{"insert":"Ban goc\\nPhan cua linh\\nPhan cua minh\\n"}]',
        label: 'Tự động sao lưu · minh_collab',
        savedAt: DateTime(2026, 12, 29, 10, 20),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InlineRevisionDiffView(
            showAllAuthors: true,
            allRevisions: revs,
            currentPlainText: 'Ban goc\nPhan cua linh\nPhan cua minh\n',
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Lịch sử theo tác giả'), findsOneWidget);
    expect(find.textContaining('2 người'), findsOneWidget);
    expect(find.textContaining('linh_collab'), findsOneWidget);
    expect(find.textContaining('minh_collab'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Filter to minh_collab only
    await tester.tap(find.textContaining('minh_collab'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
