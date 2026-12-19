import '../models/note.dart';

/// Enforces strict Zero-Knowledge isolation between Vault/Locked notes and AI.
class AiContextFilter {
  /// Returns true ONLY if the note is safe to be read by AI services.
  static bool isNoteAllowedForAi(Note note) {
    if (note.isVault) return false;
    if (note.isLocked) return false;
    if (note.deletedAt != null) return false;
    return true;
  }

  /// Filters out any vault, password-locked, or trashed notes.
  static List<Note> filterAllowedNotes(List<Note> notes) {
    return notes.where(isNoteAllowedForAi).toList();
  }
}
