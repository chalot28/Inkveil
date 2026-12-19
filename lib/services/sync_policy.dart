import '../models/note.dart';

/// Strict cloud sync policy enforcing local-only residency for Vault data.
class SyncPolicy {
  /// Returns true ONLY if the note is permitted to leave the device for cloud sync.
  static bool isNoteAllowedForCloudSync(Note note) {
    if (note.isVault) return false;
    return true;
  }
}
