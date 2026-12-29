import '../models/note.dart';
import 'wiki_link_parser.dart';

enum SmartFilterKind {
  all,
  pinned,
  favorites,
  hasLinks,
  sharedByMe,
  shared,
  vault,
  byTag,
}

class SmartFilter {
  final SmartFilterKind kind;
  final String? tag;

  const SmartFilter._(this.kind, {this.tag});

  static const SmartFilter all = SmartFilter._(SmartFilterKind.all);
  static const SmartFilter pinned = SmartFilter._(SmartFilterKind.pinned);
  static const SmartFilter favorites = SmartFilter._(SmartFilterKind.favorites);
  static const SmartFilter hasLinks = SmartFilter._(SmartFilterKind.hasLinks);
  static const SmartFilter sharedByMe = SmartFilter._(SmartFilterKind.sharedByMe);
  static const SmartFilter shared = SmartFilter._(SmartFilterKind.shared);
  static const SmartFilter vault = SmartFilter._(SmartFilterKind.vault);

  factory SmartFilter.byTag(String tag) =>
      SmartFilter._(SmartFilterKind.byTag, tag: tag.toLowerCase());

  @override
  bool operator ==(Object other) =>
      other is SmartFilter && other.kind == kind && other.tag == tag;

  @override
  int get hashCode => Object.hash(kind, tag);
}

class SmartFolderEngine {
  static List<Note> filter(List<Note> notes, SmartFilter filter) {
    final active = notes.where((n) => n.deletedAt == null);

    switch (filter.kind) {
      case SmartFilterKind.all:
        return active.where((n) => !n.isVault).toList();
      case SmartFilterKind.pinned:
        return active.where((n) => !n.isVault && n.isPinned).toList();
      case SmartFilterKind.favorites:
        return active.where((n) => !n.isVault && n.isFavorite).toList();
      case SmartFilterKind.hasLinks:
        return active
            .where((n) => !n.isVault && WikiLinkParser.extractLinks(n.content).isNotEmpty)
            .toList();
      case SmartFilterKind.sharedByMe:
        return active
            .where((n) =>
                !n.isVault &&
                n.isShared &&
                (n.myRole == null || n.myRole == 'owner'))
            .toList();
      case SmartFilterKind.shared:
        return active
            .where((n) =>
                !n.isVault &&
                n.isShared &&
                n.myRole != null &&
                n.myRole != 'owner')
            .toList();
      case SmartFilterKind.vault:
        return active.where((n) => n.isVault).toList();
      case SmartFilterKind.byTag:
        final target = filter.tag ?? '';
        return active
            .where((n) =>
                !n.isVault &&
                n.tags.any((t) => t.toLowerCase() == target))
            .toList();
    }
  }

  /// Extracts unique tags across all non-vault, active notes.
  static List<String> collectTags(List<Note> notes) {
    final counts = <String, int>{};
    for (final note in notes) {
      if (note.deletedAt != null || note.isVault) continue;
      for (final tag in note.tags) {
        final clean = tag.trim().toLowerCase();
        if (clean.isNotEmpty) {
          counts[clean] = (counts[clean] ?? 0) + 1;
        }
      }
    }
    final sorted = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return sorted;
  }
}
