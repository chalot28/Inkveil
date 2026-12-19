import 'package:flutter_test/flutter_test.dart';
import 'package:note/models/note.dart';
import 'package:note/services/math_notes_parser.dart';
import 'package:note/services/wiki_link_parser.dart';
import 'package:note/services/smart_folder_engine.dart';
import 'package:note/models/note_template.dart';

void main() {
  group('MathNotesParser (Apple Notes style) Tests', () {
    test('Evaluates Vietnamese currency units (tr, k) and mixed text labels', () {
      final res1 = MathNotesParser.evaluateLine('5600G 2.2tr + RAM 800k + Main 1.5tr =');
      expect(res1, isNotNull);
      expect(res1!.value, closeTo(4500000, 0.01));
      expect(res1.formatted, equals('4.5tr'));

      final res2 = MathNotesParser.evaluateLine('Cà phê 35k + Bánh 25k =');
      expect(res2, isNotNull);
      expect(res2!.value, closeTo(60000, 0.01));
      expect(res2.formatted, equals('60k'));
    });

    test('Evaluates standard arithmetic with operator precedence and parentheses', () {
      final res1 = MathNotesParser.evaluateLine('120 * 3 + 40 =');
      expect(res1?.value, closeTo(400, 0.001));
      expect(res1?.formatted, equals('400'));

      final res2 = MathNotesParser.evaluateLine('(500k + 250k) * 2 =');
      expect(res2?.value, closeTo(1500000, 0.01));
      expect(res2?.formatted, equals('1.5tr'));
    });

    test('Safely returns null on non-math lines or division by zero', () {
      expect(MathNotesParser.evaluateLine('Hello world ='), isNull);
      expect(MathNotesParser.evaluateLine('100 + 200'), isNull); // missing '='
      expect(MathNotesParser.evaluateLine('10 / 0 ='), isNull);
      expect(MathNotesParser.evaluateLine('='), isNull);
    });
  });

  group('WikiLinkParser (Notion Bi-directional Links) Tests', () {
    test('Extracts unique [[Note Title]] links and computes backlinks', () {
      final now = DateTime(2026, 12, 17);
      final n1 = Note(
        id: 1,
        title: 'Báo cáo dự án',
        content: 'Xem cấu hình tại [[Build PC]] và [[Kịch bản]] và [[Build PC]] và [[]].',
        createdAt: now,
        updatedAt: now,
      );
      final n2 = Note(
        id: 2,
        title: 'Build PC',
        content: 'Ryzen 5 5600G',
        createdAt: now,
        updatedAt: now,
      );

      final links = WikiLinkParser.extractLinks(n1.content);
      expect(links, equals(['Build PC', 'Kịch bản']));

      final backlinksForBuildPc = WikiLinkParser.findBacklinks(targetNote: n2, allNotes: [n1, n2]);
      expect(backlinksForBuildPc.length, equals(1));
      expect(backlinksForBuildPc.first.id, equals(1));
    });
  });

  group('SmartFolderEngine Tests', () {
    test('Filters notes by pinned, tags, vault, and has_links', () {
      final now = DateTime(2026, 12, 17);
      final notes = [
        Note(id: 1, title: 'A', content: 'See [[B]]', tags: ['pc'], isPinned: true, createdAt: now, updatedAt: now),
        Note(id: 2, title: 'B', content: 'Plain', tags: ['work'], isPinned: false, createdAt: now, updatedAt: now),
        Note(id: 3, title: 'C', content: 'Secret', tags: ['pc'], isVault: true, createdAt: now, updatedAt: now),
      ];

      expect(SmartFolderEngine.filter(notes, SmartFilter.all).length, equals(2)); // excludes vault from main feed
      expect(SmartFolderEngine.filter(notes, SmartFilter.pinned).map((e) => e.id), equals([1]));
      expect(SmartFolderEngine.filter(notes, SmartFilter.byTag('pc')).map((e) => e.id), equals([1]));
      expect(SmartFolderEngine.filter(notes, SmartFilter.vault).map((e) => e.id), equals([3]));
      expect(SmartFolderEngine.filter(notes, SmartFilter.hasLinks).map((e) => e.id), equals([1]));
    });
  });

  group('NoteTemplate Tests', () {
    test('Built-in templates provide non-empty title, tags, and content', () {
      expect(NoteTemplate.presets.length, greaterThanOrEqualTo(4));
      for (final t in NoteTemplate.presets) {
        expect(t.name, isNotEmpty);
        expect(t.defaultTitle, isNotEmpty);
        expect(t.content, isNotEmpty);
        expect(t.tags, isNotEmpty);
      }
    });
  });
}
