import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/collab_models.dart';
import '../models/note_revision.dart';
import '../theme/collab_author_colors.dart';

/// Collapsible slim vertical milestone rail docked flush on the far right edge.
///
/// - Expanded (`width: 44`): collapse toggle, manual backup button, vertical
///   timeline of checkpoint dots (backups, saves, and optional `BlockEvent`s),
///   and a compact count badge.
/// - Collapsed (`width: 20`): thin edge handle to expand back with one tap.
class CollabMilestoneRail extends StatefulWidget {
  final List<NoteRevision> revisions;
  final List<BlockEvent> collabEvents;
  final bool busy;
  final bool initiallyExpanded;
  final int? selectedIndex;
  final bool showingAllAuthors;
  final VoidCallback onCreateBackup;
  final VoidCallback? onShowAllAuthors;
  final ValueChanged<int> onSelectRevision;

  const CollabMilestoneRail({
    super.key,
    required this.revisions,
    required this.onCreateBackup,
    required this.onSelectRevision,
    this.collabEvents = const [],
    this.busy = false,
    this.initiallyExpanded = true,
    this.selectedIndex,
    this.showingAllAuthors = false,
    this.onShowAllAuthors,
  });

  @override
  State<CollabMilestoneRail> createState() => _CollabMilestoneRailState();
}

class _CollabMilestoneRailState extends State<CollabMilestoneRail> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  static const int _maxVisibleDots = 8;

  bool _isBackupMilestone(NoteRevision rev) {
    final lower = rev.label.toLowerCase();
    return lower.contains('sao lưu') ||
        lower.contains('backup') ||
        lower.contains('cộng tác') ||
        lower.contains('collab');
  }

  Color _dotColor(ColorScheme cs, NoteRevision rev) {
    final author = CollabAuthorColors.extractAuthorFromLabel(
      rev.label,
      fallback: '',
    );
    // Keep the current user's own milestones harmonized with the app's primary
    // color instead of picking an unrelated bright color from the palette.
    if (author.isEmpty ||
        author.toLowerCase() == 'bạn' ||
        author.toLowerCase() == 'admin') {
      return _isBackupMilestone(rev)
          ? cs.primary
          : cs.primary.withValues(alpha: 0.65);
    }
    return CollabAuthorColors.colorFor(author);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = Color.alphaBlend(
      cs.primary.withValues(alpha: 0.03),
      cs.surfaceContainerLow,
    );
    final totalCount = widget.revisions.length + widget.collabEvents.length;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: _expanded ? 44 : 20,
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          left: BorderSide(color: cs.primary.withValues(alpha: 0.12)),
        ),
      ),
      child: _expanded
          ? _buildExpanded(context, cs, totalCount)
          : _buildCollapsed(context, cs, totalCount),
    );
  }

  Widget _buildCollapsed(
    BuildContext context,
    ColorScheme cs,
    int totalCount,
  ) {
    return Tooltip(
      message: 'Mở mốc sao lưu ($totalCount)',
      child: InkWell(
        onTap: () => setState(() => _expanded = true),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chevron_left_rounded,
                size: 16,
                color: cs.onSurfaceVariant,
              ),
              if (totalCount > 0) ...[
                const SizedBox(height: 6),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: cs.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExpanded(
    BuildContext context,
    ColorScheme cs,
    int totalCount,
  ) {
    return Column(
      children: [
        const SizedBox(height: 6),
        IconButton(
          tooltip: 'Thu gọn mốc',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          style: IconButton.styleFrom(
            foregroundColor: cs.onSurfaceVariant,
          ),
          onPressed: () => setState(() => _expanded = false),
          icon: const Icon(Icons.chevron_right_rounded, size: 17),
        ),
        const SizedBox(height: 4),
        IconButton(
          tooltip: 'Tạo mốc sao lưu',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          style: IconButton.styleFrom(
            foregroundColor: cs.primary,
            backgroundColor: cs.primaryContainer.withValues(alpha: 0.55),
          ),
          onPressed: widget.busy ? null : widget.onCreateBackup,
          icon: widget.busy
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                )
              : const Icon(Icons.bookmark_add_outlined, size: 17),
        ),
        if (widget.onShowAllAuthors != null) ...[
          const SizedBox(height: 6),
          IconButton(
            tooltip: 'Hiện tất cả chỉnh sửa (theo màu tác giả)',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            style: IconButton.styleFrom(
              foregroundColor:
                  widget.showingAllAuthors ? cs.onPrimary : cs.onSurfaceVariant,
              backgroundColor: widget.showingAllAuthors
                  ? cs.primary
                  : cs.surfaceContainerHighest.withValues(alpha: 0.55),
            ),
            onPressed: widget.onShowAllAuthors,
            icon: const Icon(Icons.difference_outlined, size: 16),
          ),
        ],
        const SizedBox(height: 10),
        Expanded(
          child: widget.revisions.isEmpty && widget.collabEvents.isEmpty
              ? Center(
                  child: Tooltip(
                    message: 'Chưa có mốc sao lưu',
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.25),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                )
              : Stack(
                  alignment: Alignment.topCenter,
                  children: [
                    Positioned(
                      top: 8,
                      bottom: 8,
                      child: Container(
                        width: 1.5,
                        color: cs.primary.withValues(alpha: 0.18),
                      ),
                    ),
                    ListView(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      children: [
                        for (var i = 0;
                            i <
                                (widget.revisions.length > _maxVisibleDots
                                    ? _maxVisibleDots
                                    : widget.revisions.length);
                            i++)
                          _MilestoneDot(
                            tooltip: () {
                              final rev = widget.revisions[i];
                              final author = CollabAuthorColors.extractAuthorFromLabel(
                                rev.label,
                                fallback: '',
                              );
                              final action = CollabAuthorColors.stripAuthorFromLabel(rev.label);
                              final time = DateFormat('HH:mm dd/MM').format(rev.savedAt);
                              return author.isNotEmpty
                                  ? '$author • $action • $time'
                                  : '$action • $time';
                            }(),
                            color: _dotColor(cs, widget.revisions[i]),
                            size: _isBackupMilestone(widget.revisions[i]) ? 10 : 8,
                            outlined: false,
                            selected: widget.selectedIndex == i,
                            onTap: () => widget.onSelectRevision(i),
                          ),
                        if (widget.revisions.length > _maxVisibleDots)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Tooltip(
                              message:
                                  'Còn ${widget.revisions.length - _maxVisibleDots} mốc cũ hơn (bấm để xem tất cả)',
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: widget.onShowAllAuthors ??
                                    () => widget.onSelectRevision(0),
                                child: Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '+${widget.revisions.length - _maxVisibleDots}',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w700,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        for (final ev in widget.collabEvents.reversed.take(4))
                          _MilestoneDot(
                            tooltip:
                                'Seq #${ev.serverSeq} • ${ev.action} (${ev.authorId})',
                            color: CollabAuthorColors.colorFor(ev.authorId),
                            size: 8.5,
                            outlined: true,
                            selected: false,
                            onTap: widget.revisions.isEmpty
                                ? null
                                : () => widget.onSelectRevision(0),
                          ),
                      ],
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 6),
        Tooltip(
          message: '$totalCount mốc',
          child: Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: cs.secondaryContainer.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '$totalCount',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: cs.onSecondaryContainer,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MilestoneDot extends StatelessWidget {
  final String tooltip;
  final Color color;
  final double size;
  final bool outlined;
  final bool selected;
  final VoidCallback? onTap;

  const _MilestoneDot({
    required this.tooltip,
    required this.color,
    required this.size,
    required this.outlined,
    this.selected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 220),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          height: 26,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: selected ? size + 8 : size + 2,
              height: selected ? size + 8 : size + 2,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: selected
                    ? Border.all(color: color.withValues(alpha: 0.55), width: 2)
                    : null,
              ),
              child: Center(
                child: Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    color: outlined
                        ? Theme.of(context).colorScheme.surfaceContainerLow
                        : color,
                    border: outlined ? Border.all(color: color, width: 1.8) : null,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
