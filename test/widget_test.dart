import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';

void main() {
  test('Note model defaults and copyWith preserve v2 security fields', () {
    final now = DateTime(2026, 12, 17);
    final note = Note(
      title: 'Test',
      content: 'Content',
      createdAt: now,
      updatedAt: now,
      isPinned: true,
      isVault: false,
      tags: ['ai', 'flutter'],
    );

    expect(note.isPinned, isTrue);
    expect(note.isVault, isFalse);
    expect(note.tags, equals(['ai', 'flutter']));

    final updated = note.copyWith(isVault: true);
    expect(updated.isVault, isTrue);
    expect(updated.isPinned, isTrue);
  });
}
