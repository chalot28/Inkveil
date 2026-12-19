import '../models/note.dart';
import 'ai_context_filter.dart';
import 'wiki_link_parser.dart';

enum GraphEdgeKind { wikiLink, sharedTag }

class GraphEdgeData {
  final int fromId;
  final int toId;
  final GraphEdgeKind kind;

  const GraphEdgeData({
    required this.fromId,
    required this.toId,
    required this.kind,
  });
}

class KnowledgeGraphData {
  final List<Note> nodes;
  final List<GraphEdgeData> edges;

  const KnowledgeGraphData({required this.nodes, required this.edges});
}

/// Builds a strictly Zero-Knowledge-safe graph from non-vault, unlocked notes.
class KnowledgeGraphBuilder {
  static KnowledgeGraphData build(List<Note> allNotes) {
    final safeNodes = AiContextFilter.filterAllowedNotes(allNotes)
        .where((n) => n.id != null)
        .toList();

    final titleToId = <String, int>{};
    for (final n in safeNodes) {
      final key = n.title.trim().toLowerCase();
      if (key.isNotEmpty) {
        titleToId[key] = n.id!;
      }
    }

    final edges = <GraphEdgeData>[];
    final seenPairs = <String>{};

    // 1. Direct [[Wiki Links]]
    for (final source in safeNodes) {
      final links = WikiLinkParser.extractLinks(source.content);
      for (final linkTitle in links) {
        final targetId = titleToId[linkTitle.trim().toLowerCase()];
        if (targetId != null && targetId != source.id) {
          final key = 'w:${source.id}->$targetId';
          if (seenPairs.add(key)) {
            edges.add(GraphEdgeData(
              fromId: source.id!,
              toId: targetId,
              kind: GraphEdgeKind.wikiLink,
            ));
          }
        }
      }
    }

    // 2. Shared #tags
    for (var i = 0; i < safeNodes.length; i++) {
      final a = safeNodes[i];
      if (a.tags.isEmpty) continue;
      final aTags = a.tags.map((t) => t.toLowerCase()).toSet();

      for (var j = i + 1; j < safeNodes.length; j++) {
        final b = safeNodes[j];
        if (b.tags.isEmpty) continue;
        final sharesTag = b.tags.any((t) => aTags.contains(t.toLowerCase()));
        if (sharesTag) {
          final key = 't:${a.id}-${b.id}';
          if (seenPairs.add(key)) {
            edges.add(GraphEdgeData(
              fromId: a.id!,
              toId: b.id!,
              kind: GraphEdgeKind.sharedTag,
            ));
          }
        }
      }
    }

    return KnowledgeGraphData(nodes: safeNodes, edges: edges);
  }
}
