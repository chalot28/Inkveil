import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../models/note.dart';
import 'ai_context_filter.dart';

/// Exports unlocked, non-vault notes to standard Markdown (.md) files inside a .zip archive.
/// Ensures No Vendor Lock-in (compatible with Obsidian / VS Code).
class ExportService {
  /// Extracts plain text / Markdown from either Quill Delta JSON or raw text.
  static String extractReadableContent(String rawContent) {
    if (rawContent.trim().isEmpty) return '';
    try {
      final decoded = jsonDecode(rawContent);
      if (decoded is List) {
        final buffer = StringBuffer();
        for (final op in decoded) {
          if (op is Map && op['insert'] is String) {
            buffer.write(op['insert']);
          }
        }
        return buffer.toString().trimRight();
      }
    } catch (_) {}
    return rawContent;
  }

  /// Builds a .zip archive bytes containing .md files with YAML frontmatter.
  /// Strictly excludes vault, locked, and trashed notes.
  static Uint8List buildMarkdownZip(List<Note> notes) {
    final safeNotes = AiContextFilter.filterAllowedNotes(notes);
    final archive = Archive();
    final usedNames = <String, int>{};

    for (final note in safeNotes) {
      final baseName = _sanitizeFileName(note.title.isEmpty ? 'Untitled' : note.title);
      final count = (usedNames[baseName] ?? 0) + 1;
      usedNames[baseName] = count;
      final fileName = count == 1 ? '$baseName.md' : '${baseName}_$count.md';

      final frontmatter = StringBuffer()
        ..writeln('---')
        ..writeln('title: "${note.title.replaceAll('"', '\\"')}"')
        ..writeln('tags: [${note.tags.join(', ')}]')
        ..writeln('pinned: ${note.isPinned}')
        ..writeln('favorite: ${note.isFavorite}')
        ..writeln('created_at: ${note.createdAt.toIso8601String()}')
        ..writeln('updated_at: ${note.updatedAt.toIso8601String()}')
        ..writeln('---')
        ..writeln()
        ..writeln(extractReadableContent(note.content));

      final bytes = utf8.encode(frontmatter.toString());
      archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
    }

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  static String _sanitizeFileName(String input) {
    final cleaned = input
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    return cleaned.isEmpty ? 'Note' : cleaned;
  }
}
