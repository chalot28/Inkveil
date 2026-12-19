import '../models/note.dart';

/// Parses Notion-style `[[Note Title]]` bi-directional links and computes backlinks.
class WikiLinkParser {
  static final RegExp _linkRegex = RegExp(r'\[\[([^\[\]]+)\]\]');

  /// Extracts unique non-empty linked note titles in order of appearance.
  static List<String> extractLinks(String content) {
    final seen = <String>{};
    final result = <String>[];
    for (final match in _linkRegex.allMatches(content)) {
      final title = match.group(1)?.trim() ?? '';
      if (title.isNotEmpty && seen.add(title)) {
        result.add(title);
      }
    }
    return result;
  }

  /// Finds all notes that reference [targetNote.title] via `[[...]]`.
  static List<Note> findBacklinks({
    required Note targetNote,
    required List<Note> allNotes,
  }) {
    final targetTitle = targetNote.title.trim().toLowerCase();
    if (targetTitle.isEmpty) return const [];

    return allNotes.where((note) {
      if (note.id != null && note.id == targetNote.id) return false;
      if (note.deletedAt != null) return false;
      final links = extractLinks(note.content);
      return links.any((l) => l.trim().toLowerCase() == targetTitle);
    }).toList();
  }
}
