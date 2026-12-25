import 'package:flutter/material.dart';

import '../models/live_index_models.dart';
import '../services/live_index_service.dart';
import '../theme/m3e_tokens.dart';
import 'm3e_loading_indicator.dart';

enum _IndexFilter { all, todos, outline, chapters }

/// Calm, Material 3 Expressive panel for Inkveil's hierarchical Live Index.
///
/// Focuses strictly on readable content—summary, action items, and clickable
/// outline sections—without noisy token counters or AI badge clutter.
class LiveIndexPanel extends StatefulWidget {
  final LiveIndexService service;
  final void Function(int startOffset, int endOffset) onJumpToOffset;
  final ValueChanged<String> onInsertTodo;

  const LiveIndexPanel({
    super.key,
    required this.service,
    required this.onJumpToOffset,
    required this.onInsertTodo,
  });

  @override
  State<LiveIndexPanel> createState() => _LiveIndexPanelState();
}

class _LiveIndexPanelState extends State<LiveIndexPanel> {
  final TextEditingController _queryController = TextEditingController();
  _IndexFilter _filter = _IndexFilter.all;
  bool _isQuerying = false;
  LazyBoxQueryResult? _lastQueryResult;
  String? _queryError;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _submitLazyQuery() async {
    final q = _queryController.text.trim();
    if (q.isEmpty || _isQuerying) return;

    setState(() {
      _isQuerying = true;
      _queryError = null;
    });

    try {
      final res = await widget.service.queryByLazyBoxes(q);
      if (!mounted) return;
      setState(() {
        _lastQueryResult = res;
        _queryController.clear();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _queryError = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _isQuerying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ValueListenableBuilder<LiveIndexSnapshot>(
      valueListenable: widget.service.snapshot,
      builder: (context, snap, _) {
        final effectiveFilter =
            (_filter == _IndexFilter.chapters && snap.superBoxes.isEmpty)
                ? _IndexFilter.all
                : _filter;

        return Column(
          children: [
            _buildTopBar(cs, snap),
            Expanded(
              child: snap.boxes.isEmpty
                  ? _buildEmptyState(cs)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                      children: [
                        if (snap.globalSummary.isNotEmpty)
                          _buildSummaryCard(cs, isDark, snap.globalSummary),
                        if (snap.errorMessage != null)
                          _buildQuietBanner(cs, snap.errorMessage!),
                        if (_lastQueryResult != null || _queryError != null)
                          _buildQueryResultCard(cs, isDark),
                        _buildFilterChips(cs, snap, effectiveFilter),
                        const SizedBox(height: 14),
                        if (effectiveFilter == _IndexFilter.chapters)
                          ...snap.superBoxes.map(
                            (s) => _buildChapterTile(cs, isDark, s),
                          )
                        else ...[
                          if (effectiveFilter == _IndexFilter.all ||
                              effectiveFilter == _IndexFilter.todos)
                            if (snap.todos.isNotEmpty) ...[
                              _buildSectionHeader(
                                cs,
                                'Cần làm',
                                badgeText: _todoCountLabel(snap.todos),
                              ),
                              const SizedBox(height: 8),
                              _buildTodoGroupCard(cs, isDark, snap.todos),
                              const SizedBox(height: 16),
                            ] else if (effectiveFilter == _IndexFilter.todos)
                              _buildInlineEmpty(cs, 'Chưa có việc cần làm.'),
                          if (effectiveFilter == _IndexFilter.all ||
                              effectiveFilter == _IndexFilter.outline) ...[
                            _buildSectionHeader(
                              cs,
                              'Các phần',
                              badgeText: '${snap.boxes.length}',
                            ),
                            const SizedBox(height: 8),
                            ...snap.boxes.map(
                              (box) => _buildOutlineTile(cs, isDark, box),
                            ),
                          ],
                        ],
                      ],
                    ),
            ),
            _buildQueryBar(cs, isDark, snap),
          ],
        );
      },
    );
  }

  Widget _buildTopBar(ColorScheme cs, LiveIndexSnapshot snap) {
    final hasPending = snap.boxes.any((b) => !b.isAiIndexed);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      child: Row(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
            onTap: () => widget.service.setAutoMode(!snap.autoMode),
            child: AnimatedContainer(
              duration: M3ETokens.springDuration,
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: snap.autoMode
                    ? cs.primaryContainer.withValues(alpha: 0.72)
                    : cs.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(
                  snap.autoMode
                      ? M3ETokens.chipSelectedRadius
                      : M3ETokens.chipPillRadius,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    snap.autoMode
                        ? Icons.sync_rounded
                        : Icons.pause_circle_outline_rounded,
                    size: 14,
                    color: snap.autoMode
                        ? cs.onPrimaryContainer
                        : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    snap.autoMode ? 'Tự động' : 'Thủ công',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: snap.autoMode
                          ? cs.onPrimaryContainer
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (hasPending && !snap.isIndexing) ...[
            const SizedBox(width: 8),
            Text(
              '${snap.aiIndexedCount}/${snap.boxes.length}',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurfaceVariant.withValues(alpha: 0.72),
              ),
            ),
          ],
          const Spacer(),
          Tooltip(
            message: hasPending
                ? 'Cập nhật các phần mới'
                : 'Phân tích lại toàn bộ ghi chú',
            child: FilledButton.tonalIcon(
              onPressed: snap.isIndexing || snap.boxes.isEmpty
                  ? null
                  : () => widget.service.flushNow(forceAll: !hasPending),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: const Size(0, 32),
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: snap.isIndexing
                  ? M3ELoadingIndicator(size: 13, color: cs.onSecondaryContainer)
                  : const Icon(Icons.refresh_rounded, size: 15),
              label: Text(snap.isIndexing ? 'Đang cập nhật' : 'Cập nhật'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(ColorScheme cs, bool isDark, String summary) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHigh
            : cs.primaryContainer.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Tóm tắt',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
              color: cs.onSurfaceVariant.withValues(alpha: 0.8),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            summary,
            style: TextStyle(
              fontSize: 13,
              height: 1.48,
              color: cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueryResultCard(ColorScheme cs, bool isDark) {
    if (_queryError != null) {
      return _buildQuietBanner(cs, _queryError!);
    }
    final res = _lastQueryResult!;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerHigh : cs.surface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Trả lời',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: cs.primary,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _lastQueryResult = null),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            res.answer,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.46,
              color: cs.onSurface,
            ),
          ),
          if (res.openedBoxes.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: res.openedBoxes.map((b) {
                return ActionChip(
                  label: Text(
                    b.label,
                    style: const TextStyle(fontSize: 11),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const StadiumBorder(),
                  side: BorderSide.none,
                  backgroundColor:
                      cs.surfaceContainerHighest.withValues(alpha: 0.65),
                  onPressed: () =>
                      widget.onJumpToOffset(b.startOffset, b.endOffset),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterChips(
    ColorScheme cs,
    LiveIndexSnapshot snap,
    _IndexFilter current,
  ) {
    Widget chip(_IndexFilter value, String label) {
      final selected = current == value;
      return GestureDetector(
        onTap: () => setState(() => _filter = value),
        child: AnimatedContainer(
          duration: M3ETokens.springDuration,
          curve: M3ETokens.springCurve,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? cs.primaryContainer
                : cs.surfaceContainerHighest.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(
              selected
                  ? M3ETokens.chipSelectedRadius
                  : M3ETokens.chipPillRadius,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? cs.onPrimaryContainer : cs.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip(_IndexFilter.all, 'Tất cả'),
          const SizedBox(width: 6),
          chip(_IndexFilter.todos, 'Cần làm'),
          const SizedBox(width: 6),
          chip(_IndexFilter.outline, 'Các phần'),
          if (snap.superBoxes.isNotEmpty) ...[
            const SizedBox(width: 6),
            chip(_IndexFilter.chapters, 'Chương'),
          ],
        ],
      ),
    );
  }

  String _todoCountLabel(List<IndexedTodoItem> todos) {
    final done = todos.where((t) => t.isCompleted).length;
    if (done == 0) return '${todos.length}';
    return '$done/${todos.length}';
  }

  Widget _buildSectionHeader(
    ColorScheme cs,
    String title, {
    String? badgeText,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: cs.onSurfaceVariant,
            ),
          ),
          if (badgeText != null && badgeText.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              badgeText,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: cs.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTodoGroupCard(
    ColorScheme cs,
    bool isDark,
    List<IndexedTodoItem> todos,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerHigh : cs.surface,
        borderRadius: BorderRadius.circular(18),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < todos.length; i++) ...[
            _buildTodoRow(cs, todos[i]),
            if (i < todos.length - 1)
              Divider(
                height: 1,
                indent: 40,
                endIndent: 14,
                color: cs.outlineVariant.withValues(alpha: 0.22),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildTodoRow(ColorScheme cs, IndexedTodoItem todo) {
    final done = todo.isCompleted;

    return InkWell(
      onTap: () => widget.onJumpToOffset(todo.startOffset, todo.endOffset),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 7, 6, 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Tooltip(
              message: done ? 'Đánh dấu chưa xong' : 'Đánh dấu đã xong',
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => widget.service.toggleTodoCompleted(todo.text),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    done
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded,
                    size: 18,
                    color: done
                        ? cs.primary.withValues(alpha: 0.72)
                        : (todo.fromAi ? cs.primary : cs.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 2),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 5, bottom: 3),
                child: Text(
                  todo.text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    decoration: done ? TextDecoration.lineThrough : null,
                    decorationColor: cs.onSurfaceVariant.withValues(alpha: 0.6),
                    color: done
                        ? cs.onSurfaceVariant.withValues(alpha: 0.65)
                        : cs.onSurface,
                  ),
                ),
              ),
            ),
            Tooltip(
              message: 'Thêm vào checklist ghi chú',
              child: IconButton(
                onPressed: () => widget.onInsertTodo(todo.text),
                icon: const Icon(Icons.add_rounded, size: 18),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOutlineTile(ColorScheme cs, bool isDark, IndexBox box) {
    final isBusy = box.state == IndexBoxState.indexing;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerHigh : cs.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => widget.onJumpToOffset(box.startOffset, box.endOffset),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: isBusy
                    ? M3ELoadingIndicator(size: 10, color: cs.primary)
                    : Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: box.isAiIndexed
                              ? cs.primary
                              : cs.outlineVariant.withValues(alpha: 0.7),
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      box.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (box.gist.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        box.gist,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.38,
                          color: cs.onSurfaceVariant,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChapterTile(
    ColorScheme cs,
    bool isDark,
    IndexSuperBox superBox,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerHigh : cs.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () =>
            widget.onJumpToOffset(superBox.startOffset, superBox.endOffset),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(
                Icons.folder_outlined,
                size: 18,
                color: cs.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      superBox.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (superBox.gist.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        superBox.gist,
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuietBanner(ColorScheme cs, String text) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.38,
          color: cs.onErrorContainer,
        ),
      ),
    );
  }

  Widget _buildInlineEmpty(ColorScheme cs, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: Text(
          text,
          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme cs) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.subject_rounded,
              size: 32,
              color: cs.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 10),
            Text(
              'Mục lục và việc cần làm sẽ tự hiện khi bạn viết.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueryBar(
    ColorScheme cs,
    bool isDark,
    LiveIndexSnapshot snap,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _queryController,
              enabled: !_isQuerying && snap.boxes.isNotEmpty,
              onSubmitted: (_) => _submitLazyQuery(),
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Hỏi về ghi chú…',
                hintStyle: TextStyle(
                  fontSize: 12.5,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.72),
                ),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                filled: true,
                fillColor: isDark
                    ? cs.surfaceContainerHigh
                    : cs.surfaceContainerHighest.withValues(alpha: 0.5),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 36,
            height: 36,
            child: IconButton.filled(
              onPressed: _isQuerying || snap.boxes.isEmpty
                  ? null
                  : _submitLazyQuery,
              padding: EdgeInsets.zero,
              icon: _isQuerying
                  ? M3ELoadingIndicator(size: 15, color: cs.onPrimary)
                  : const Icon(Icons.arrow_upward_rounded, size: 18),
            ),
          ),
        ],
      ),
    );
  }
}
