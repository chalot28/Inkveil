import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/screens/collab_workspace_screen.dart';

void main() {
  testWidgets('CollabWorkspaceScreen renders blocks, Ghost Swap preview, and blame sheet', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: CollabWorkspaceScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cộng tác nhóm'), findsOneWidget);
    expect(find.text('Epoch 1'), findsOneWidget);
    expect(find.textContaining('Mục tiêu quý 3'), findsOneWidget);
    expect(find.text('1 đề xuất chờ'), findsOneWidget);

    // Toggle Ghost Swap Preview
    await tester.tap(find.text('Xem thử'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ghost Swap'), findsOneWidget);
    expect(find.textContaining('Bình đề xuất bổ sung benchmark offline'), findsOneWidget);

    // Accept the proposal into `main`
    await tester.tap(find.text('Chấp thuận'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ghost Swap'), findsNothing);
    expect(find.textContaining('Bình đề xuất bổ sung benchmark offline'), findsOneWidget);
  });
}
