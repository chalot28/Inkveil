import 'package:flutter/material.dart';
import 'package:graphview/GraphView.dart';
import '../models/note.dart';
import '../services/knowledge_graph_builder.dart';
import '../theme/m3e_tokens.dart';
import 'quill_editor_screen.dart';

class KnowledgeGraphScreen extends StatefulWidget {
  final List<Note> notes;

  const KnowledgeGraphScreen({super.key, required this.notes});

  @override
  State<KnowledgeGraphScreen> createState() => _KnowledgeGraphScreenState();
}

class _KnowledgeGraphScreenState extends State<KnowledgeGraphScreen> {
  final Graph _graph = Graph()..isTree = false;
  late final FruchtermanReingoldConfiguration _config;
  late final KnowledgeGraphData _data;
  final Map<int, Note> _noteById = {};

  @override
  void initState() {
    super.initState();
    _config = FruchtermanReingoldConfiguration()..iterations = 600;
    _data = KnowledgeGraphBuilder.build(widget.notes);

    final nodeMap = <int, Node>{};
    for (final note in _data.nodes) {
      if (note.id == null) continue;
      _noteById[note.id!] = note;
      final node = Node.Id(note.id!);
      nodeMap[note.id!] = node;
      _graph.addNode(node);
    }

    for (final edge in _data.edges) {
      final from = nodeMap[edge.fromId];
      final to = nodeMap[edge.toId];
      if (from != null && to != null) {
        _graph.addEdge(
          from,
          to,
          paint: Paint()
            ..color = edge.kind == GraphEdgeKind.wikiLink
                ? M3ETokens.aiIndigo.withValues(alpha: 0.75)
                : Colors.grey.withValues(alpha: 0.4)
            ..strokeWidth = edge.kind == GraphEdgeKind.wikiLink ? 2.0 : 1.2,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Biểu đồ Tri thức'),
      ),
      body: _data.nodes.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Chưa có ghi chú nào để vẽ biểu đồ (các ghi chú Veil Keep/Khóa luôn được ẩn).',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            )
          : Column(
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Wrap(
                    spacing: 14,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _legendDot(M3ETokens.aiIndigo, 'Liên kết [[...]]'),
                      _legendDot(Colors.grey, 'Cùng #tag'),
                      Text(
                        '${_data.nodes.length} ghi chú • ${_data.edges.length} kết nối',
                        style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: _data.edges.isEmpty
                      ? _buildDisconnectedView(colorScheme)
                      : InteractiveViewer(
                          constrained: false,
                          boundaryMargin: const EdgeInsets.all(200),
                          minScale: 0.25,
                          maxScale: 2.5,
                          child: GraphView(
                            graph: _graph,
                            algorithm: FruchtermanReingoldAlgorithm(_config),
                            paint: Paint()
                              ..color = M3ETokens.aiIndigo.withValues(alpha: 0.5)
                              ..strokeWidth = 1.5
                              ..style = PaintingStyle.stroke,
                            builder: (Node node) {
                              final id = node.key?.value as int?;
                              final note = id != null ? _noteById[id] : null;
                              if (note == null) return const SizedBox.shrink();
                              return _buildNodeChip(note, colorScheme);
                            },
                          ),
                        ),
                ),
              ],
            ),
    );
  }

  /// Displays nodes cleanly when there are no edges yet (avoids FruchtermanReingold blank canvas).
  Widget _buildDisconnectedView(ColorScheme colorScheme) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              children: _data.nodes.map((n) => _buildNodeChip(n, colorScheme)).toList(),
            ),
            const SizedBox(height: 20),
            Text(
              'Chưa có kết nối nào giữa các ghi chú.\nHãy thêm [[Tên ghi chú]] hoặc gắn cùng #tag để tạo đường nối.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }

  Widget _buildNodeChip(Note note, ColorScheme colorScheme) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => QuillEditorScreen(note: note)),
        );
      },
      child: Container(
        constraints: const BoxConstraints(maxWidth: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: note.isPinned ? colorScheme.primary : M3ETokens.aiIndigo.withValues(alpha: 0.35),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          note.title.isEmpty ? 'Không tiêu đề' : note.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
