import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/ai_context_filter.dart';
import 'package:note/services/clipboard_guard.dart';
import 'package:note/services/export_service.dart';
import 'package:note/services/encryption_service.dart';

void main() {
  group('Zero-Leakage AI Isolation Tests', () {
    final now = DateTime(2026, 12, 17, 19, 0);

    final normalNote = Note(
      id: 1,
      title: 'Cấu hình PC',
      content: 'CPU Ryzen 5 5600G, RAM 16GB',
      tags: ['pc', 'phần-cứng'],
      isPinned: true,
      isVault: false,
      createdAt: now,
      updatedAt: now,
    );

    final vaultFlaggedNote = Note(
      id: 2,
      title: 'Ví Crypto Seed Phrase',
      content: 'alpha bravo charlie delta Ryzen 5600G', // contains search keyword!
      tags: ['secret'],
      isVault: true,
      createdAt: now,
      updatedAt: now,
    );

    final passwordHashLockedNote = Note(
      id: 3,
      title: 'Tài khoản ngân hàng',
      content: 'PIN: 999999 PC bank',
      passwordHash: PasswordHasher.hashPassword('1234'),
      isVault: false,
      createdAt: now,
      updatedAt: now,
    );

    final legacyPasswordLockedNote = Note(
      id: 4,
      title: 'Ghi chú khóa cũ',
      content: 'Bí mật cũ PC',
      password: 'old-password',
      isVault: false,
      createdAt: now,
      updatedAt: now,
    );

    final trashedNote = Note(
      id: 5,
      title: 'Note đã xóa',
      content: 'PC cũ đã xóa',
      deletedAt: now,
      createdAt: now,
      updatedAt: now,
    );

    test('AI filter MUST exclude all vault, password-locked, and trashed notes', () {
      final all = [
        normalNote,
        vaultFlaggedNote,
        passwordHashLockedNote,
        legacyPasswordLockedNote,
        trashedNote,
      ];

      final allowed = AiContextFilter.filterAllowedNotes(all);
      expect(allowed.length, equals(1));
      expect(allowed.first.id, equals(1));
      expect(AiContextFilter.isNoteAllowedForAi(vaultFlaggedNote), isFalse);
      expect(AiContextFilter.isNoteAllowedForAi(passwordHashLockedNote), isFalse);
      expect(AiContextFilter.isNoteAllowedForAi(legacyPasswordLockedNote), isFalse);
      expect(AiContextFilter.isNoteAllowedForAi(trashedNote), isFalse);
      expect(AiContextFilter.isNoteAllowedForAi(normalNote), isTrue);
    });
  });

  group('ClipboardGuard 30s Auto-Clear Tests', () {
    test('Clears sensitive clipboard content after timeout and cancels previous timer', () async {
      String clipboardValue = '';
      var clearCount = 0;

      final guard = ClipboardGuard(
        clearDelay: const Duration(milliseconds: 50),
        writeClipboard: (text) async => clipboardValue = text,
        clearClipboard: () async {
          clipboardValue = '';
          clearCount++;
        },
      );

      await guard.copySensitive('secret-1');
      expect(clipboardValue, equals('secret-1'));

      // Copy another secret before first timer fires
      await Future.delayed(const Duration(milliseconds: 25));
      await guard.copySensitive('secret-2');
      expect(clipboardValue, equals('secret-2'));

      // At 60ms from start, first timer would have fired if not cancelled
      await Future.delayed(const Duration(milliseconds: 35));
      expect(clipboardValue, equals('secret-2'));
      expect(clearCount, equals(0));

      // Wait for second timer to fire
      await Future.delayed(const Duration(milliseconds: 40));
      expect(clipboardValue, equals(''));
      expect(clearCount, equals(1));

      guard.dispose();
    });
  });

  group('No-Vendor-Lock-in Markdown ZIP Export Tests', () {
    test('Exports non-vault, unlocked notes to valid .zip of .md files with frontmatter and excludes locked notes', () {
      final now = DateTime(2026, 12, 17, 19, 0);
      final notes = [
        Note(
          id: 1,
          title: 'Build PC 2026',
          content: '[{"insert":"CPU Ryzen 5 5600G\\n"}]',
          tags: ['pc', 'hardware'],
          isPinned: true,
          createdAt: now,
          updatedAt: now,
        ),
        Note(
          id: 2,
          title: 'Secret Vault Note',
          content: 'Top secret seed phrase',
          isVault: true,
          createdAt: now,
          updatedAt: now,
        ),
        Note(
          id: 3,
          title: 'Locked Note',
          content: 'Top secret PIN',
          passwordHash: 'pbkdf2\$100000\$abc\$def',
          createdAt: now,
          updatedAt: now,
        ),
      ];

      final zipBytes = ExportService.buildMarkdownZip(notes);
      final archive = ZipDecoder().decodeBytes(zipBytes);

      expect(archive.files.length, equals(1));
      final file = archive.files.first;
      expect(file.name, endsWith('.md'));
      expect(file.name, contains('Build_PC_2026'));

      final mdContent = utf8.decode(file.content as List<int>);
      expect(mdContent, contains('title: "Build PC 2026"'));
      expect(mdContent, contains('tags: [pc, hardware]'));
      expect(mdContent, contains('pinned: true'));
      expect(mdContent, contains('CPU Ryzen 5 5600G'));
      expect(mdContent, isNot(contains('Top secret')));
    });
  });
}
