import '../models/note.dart';
import 'ai_context_filter.dart';
import 'export_service.dart';

class DuplicateCandidate {
  final Note note;
  final double similarity;

  const DuplicateCandidate({required this.note, required this.similarity});
}

/// Detects potentially duplicate notes using token Jaccard similarity
/// while strictly excluding Vault, Locked, and Trashed notes.
class DuplicateDetector {
  static Set<String> _tokenize(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 2)
        .toSet();
  }

  static List<DuplicateCandidate> findSimilarNotes({
    required String draftTitle,
    required String draftContent,
    required List<Note> existingNotes,
    int? excludeNoteId,
    double threshold = 0.4,
  }) {
    final draftTokens = _tokenize('$draftTitle $draftContent');
    if (draftTokens.length < 3) return const [];

    final safeNotes = AiContextFilter.filterAllowedNotes(existingNotes);
    final results = <DuplicateCandidate>[];

    for (final note in safeNotes) {
      if (excludeNoteId != null && note.id == excludeNoteId) continue;
      final readable = ExportService.extractReadableContent(note.content);
      final noteTokens = _tokenize('${note.title} $readable');
      if (noteTokens.isEmpty) continue;

      final intersection = draftTokens.intersection(noteTokens).length;
      final union = draftTokens.union(noteTokens).length;
      if (union == 0) continue;

      final score = intersection / union;
      if (score >= threshold) {
        results.add(DuplicateCandidate(note: note, similarity: score));
      }
    }

    results.sort((a, b) => b.similarity.compareTo(a.similarity));
    return results.take(3).toList();
  }
}
