import 'package:diff_match_patch/diff_match_patch.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/note_revision.dart';
import '../services/export_service.dart';
import '../theme/collab_author_colors.dart';
import '../theme/m3e_tokens.dart';

/// Material 3 Expressive inline revision diff viewer rendered directly inside
/// the note editor area.
///
/// Architecture note:
/// Uses pure [TextSpan] inside a [SelectionArea] + [Column] of paragraph
/// blocks (NO [WidgetSpan]s or [GlobalKey]s inside `SelectableText.rich`) so
/// multi-line wrapping, text selection, and `Scrollable.ensureVisible` work
/// reliably without Flutter element-tree assertions.
class InlineRevisionDiffView extends StatefulWidget {
  final NoteRevision? revision;
  final List<NoteRevision> allRevisions;
  final String currentPlainText;
  final bool showAllAuthors;
  final bool canRestore;
  final VoidCallback? onRestore;
  final VoidCallback onClose;

  const InlineRevisionDiffView({
    super.key,
    required this.currentPlainText,
    required this.onClose,
    this.revision,
    this.allRevisions = const [],
    this.showAllAuthors = false,
    this.canRestore = false,
    this.onRestore,
  });

  @override
  State<InlineRevisionDiffView> createState() => _InlineRevisionDiffViewState();
}

class _AttributedSegment {
  final String text;
  final int op; // DIFF_EQUAL | DIFF_INSERT | DIFF_DELETE
  final String author; // empty for unchanged baseline text

  const _AttributedSegment({
    required this.text,
    required this.op,
    required this.author,
  });
}

class _DiffParagraph {
  final List<_AttributedSegment> segments;
  final List<String> authors; // distinct authors who touched this paragraph
  final bool hasChanges;
  final GlobalKey key;

  _DiffParagraph({
    required this.segments,
    required this.authors,
    required this.hasChanges,
  }) : key = GlobalKey();
}

class _InlineRevisionDiffViewState extends State<InlineRevisionDiffView> {
  final DiffMatchPatch _dmp = DiffMatchPatch();
  final ScrollController _scrollController = ScrollController();

  List<_DiffParagraph> _paragraphs = const [];
  List<int> _changedParagraphIndices = const [];
  Map<String, int> _authorWordCounts = const {};
  String? _selectedAuthorFilter;
  int _activePos = 0;
  int _addedWords = 0;
  int _removedWords = 0;

  @override
  void initState() {
    super.initState();
    _recompute();
  }

  @override
  void didUpdateWidget(covariant InlineRevisionDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showAllAuthors != widget.showAllAuthors ||
        oldWidget.revision?.content != widget.revision?.content ||
        oldWidget.revision?.savedAt != widget.revision?.savedAt ||
        oldWidget.allRevisions.length != widget.allRevisions.length ||
        oldWidget.currentPlainText != widget.currentPlainText) {
      _selectedAuthorFilter = null;
      _recompute();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  int _countWords(String s) {
    final t = s.trim();
    if (t.isEmpty) return 0;
    return t.split(RegExp(r'\s+')).length;
  }

  void _recompute() {
    final segments = widget.showAllAuthors
        ? _buildAllAuthorsSegments()
        : _buildSingleRevisionSegments();

    final paragraphs = _splitIntoParagraphs(segments);
    final changed = <int>[];
    for (var i = 0; i < paragraphs.length; i++) {
      if (paragraphs[i].hasChanges) changed.add(i);
    }

    _paragraphs = paragraphs;
    _changedParagraphIndices = changed;
    _activePos = 0;

    if (changed.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpTo(0, animate: false);
      });
    }
  }

  List<_AttributedSegment> _buildSingleRevisionSegments() {
    final rev = widget.revision;
    if (rev == null) {
      _authorWordCounts = const {};
      _addedWords = 0;
      _removedWords = 0;
      return const [];
    }

    final author = CollabAuthorColors.extractAuthorFromLabel(
      rev.label,
      fallback: 'Bạn',
    );
    final oldPlain = ExportService.extractReadableContent(rev.content);
    final diffs = _dmp.diff(oldPlain, widget.currentPlainText);
    _dmp.diffCleanupSemantic(diffs);

    final segments = <_AttributedSegment>[];
    int added = 0;
    int removed = 0;

    for (final d in diffs) {
      if (d.text.isEmpty) continue;
      final isChange = d.operation != DIFF_EQUAL && d.text.trim().isNotEmpty;
      if (d.operation == DIFF_INSERT) added += _countWords(d.text);
      if (d.operation == DIFF_DELETE) removed += _countWords(d.text);
      segments.add(_AttributedSegment(
        text: d.text,
        op: d.operation,
        author: isChange ? author : '',
      ));
    }

    _authorWordCounts = added > 0 ? {author: added} : const {};
    _addedWords = added;
    _removedWords = removed;
    return segments;
  }

  List<_AttributedSegment> _buildAllAuthorsSegments() {
    final ordered = List<NoteRevision>.from(widget.allRevisions)
      ..sort((a, b) => a.savedAt.compareTo(b.savedAt));

    if (ordered.isEmpty) {
      _authorWordCounts = const {};
      _addedWords = 0;
      _removedWords = 0;
      return const [];
    }

    String prevText = ExportService.extractReadableContent(ordered.first.content);
    List<String> owners = List<String>.filled(prevText.length, '', growable: true);

    void applyStep(String nextText, String stepAuthor) {
      final diffs = _dmp.diff(prevText, nextText);
      _dmp.diffCleanupSemantic(diffs);
      final nextOwners = <String>[];
      int cursor = 0;
      for (final d in diffs) {
        final len = d.text.length;
        if (d.operation == DIFF_EQUAL) {
          final end = (cursor + len).clamp(0, owners.length);
          nextOwners.addAll(owners.sublist(cursor, end));
          cursor = end;
        } else if (d.operation == DIFF_DELETE) {
          cursor = (cursor + len).clamp(0, owners.length);
        } else if (d.operation == DIFF_INSERT) {
          for (var k = 0; k < len; k++) {
            nextOwners.add(stepAuthor);
          }
        }
      }
      prevText = nextText;
      owners = nextOwners;
    }

    for (var i = 1; i < ordered.length; i++) {
      final rev = ordered[i];
      final stepAuthor = CollabAuthorColors.extractAuthorFromLabel(
        rev.label,
        fallback: 'Bạn',
      );
      applyStep(ExportService.extractReadableContent(rev.content), stepAuthor);
    }

    final latestAuthor = CollabAuthorColors.extractAuthorFromLabel(
      ordered.last.label,
      fallback: 'Bạn',
    );
    if (prevText != widget.currentPlainText) {
      applyStep(widget.currentPlainText, latestAuthor);
    }

    final segments = <_AttributedSegment>[];
    final authorWords = <String, int>{};
    int totalAdded = 0;

    if (prevText.isNotEmpty) {
      while (owners.length < prevText.length) {
        owners.add('');
      }
      int start = 0;
      while (start < prevText.length) {
        final curOwner = owners[start];
        int end = start + 1;
        while (end < prevText.length && owners[end] == curOwner) {
          end++;
        }
        final chunk = prevText.substring(start, end);
        final isEdited = curOwner.isNotEmpty && chunk.trim().isNotEmpty;
        segments.add(_AttributedSegment(
          text: chunk,
          op: isEdited ? DIFF_INSERT : DIFF_EQUAL,
          author: isEdited ? curOwner : '',
        ));
        if (isEdited) {
          final w = _countWords(chunk);
          authorWords[curOwner] = (authorWords[curOwner] ?? 0) + w;
          totalAdded += w;
        }
        start = end;
      }
    }

    _authorWordCounts = authorWords;
    _addedWords = totalAdded;
    _removedWords = 0;
    return segments;
  }

  /// Splits flat attributed segments on newline boundaries into clean paragraph
  /// blocks so each changed paragraph gets a real Widget key and left gutter bar.
  List<_DiffParagraph> _splitIntoParagraphs(List<_AttributedSegment> flat) {
    final result = <_DiffParagraph>[];
    var currentSegs = <_AttributedSegment>[];
    var currentAuthors = <String>{};
    var hasChanges = false;

    void flush() {
      if (currentSegs.isEmpty) {
        result.add(_DiffParagraph(
          segments: const [],
          authors: const [],
          hasChanges: false,
        ));
      } else {
        result.add(_DiffParagraph(
          segments: currentSegs,
          authors: currentAuthors.toList(growable: false),
          hasChanges: hasChanges,
        ));
      }
      currentSegs = <_AttributedSegment>[];
      currentAuthors = <String>{};
      hasChanges = false;
    }

    for (final seg in flat) {
      final parts = seg.text.split('\n');
      for (var i = 0; i < parts.length; i++) {
        final part = parts[i];
        if (part.isNotEmpty) {
          currentSegs.add(_AttributedSegment(
            text: part,
            op: seg.op,
            author: seg.author,
          ));
          if (seg.op != DIFF_EQUAL && part.trim().isNotEmpty) {
            hasChanges = true;
            if (seg.author.isNotEmpty) {
              currentAuthors.add(seg.author);
            }
          }
        }
        if (i < parts.length - 1) {
          flush();
        }
      }
    }
    if (currentSegs.isNotEmpty || result.isEmpty) {
      flush();
    }
    return result;
  }

  List<int> get _visibleChangedIndices {
    if (_selectedAuthorFilter == null) return _changedParagraphIndices;
    return _changedParagraphIndices
        .where((idx) => _paragraphs[idx].authors.contains(_selectedAuthorFilter))
        .toList(growable: false);
  }

  void _jumpTo(int pos, {bool animate = true}) {
    final visible = _visibleChangedIndices;
    if (visible.isEmpty) return;
    final wrapped = (pos + visible.length) % visible.length;
    setState(() => _activePos = wrapped);
    final pIdx = visible[wrapped];
    final ctx = _paragraphs[pIdx].key.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: animate ? const Duration(milliseconds: 280) : Duration.zero,
        curve: Curves.easeOutCubic,
        alignment: 0.22,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final visibleChanged = _visibleChangedIndices;
    final activeParagraphIdx = visibleChanged.isEmpty
        ? -1
        : visibleChanged[_activePos.clamp(0, visibleChanged.length - 1)];

    final singleAuthor = widget.revision == null
        ? 'Bạn'
        : CollabAuthorColors.extractAuthorFromLabel(
            widget.revision!.label,
            fallback: 'Bạn',
          );
    final singleTitle = widget.revision == null
        ? ''
        : CollabAuthorColors.stripAuthorFromLabel(widget.revision!.label);
    final accentColor = widget.showAllAuthors
        ? cs.primary
        : CollabAuthorColors.colorFor(singleAuthor);

    final cardSurface = cs.surfaceContainerHigh.withValues(
      alpha: isDark ? 0.65 : 0.72,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Clean M3 Expressive tonal header — no loud border, harmonizes with
        // the app's own ColorScheme while keeping author color strictly semantic.
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            color: cardSurface,
            borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: isDark ? 0.28 : 0.16),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: widget.showAllAuthors
                        ? Icon(
                            Icons.groups_rounded,
                            size: 17,
                            color: accentColor,
                          )
                        : Text(
                            singleAuthor.isNotEmpty
                                ? singleAuthor[0].toUpperCase()
                                : '?',
                            style: TextStyle(
                              color: accentColor,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.showAllAuthors
                              ? 'Lịch sử theo tác giả'
                              : '$singleAuthor · $singleTitle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          widget.showAllAuthors
                              ? '${_authorWordCounts.length} người · +$_addedWords từ thay đổi'
                              : '${widget.revision != null ? DateFormat('HH:mm dd/MM').format(widget.revision!.savedAt) : ''} · +$_addedWords/-$_removedWords từ',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (visibleChanged.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        color: cs.surface.withValues(alpha: isDark ? 0.5 : 0.7),
                        borderRadius: BorderRadius.circular(
                          M3ETokens.chipPillRadius,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Đoạn trước',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            onPressed: () => _jumpTo(_activePos - 1),
                            icon: const Icon(
                              Icons.keyboard_arrow_up_rounded,
                              size: 17,
                            ),
                          ),
                          Text(
                            '${_activePos.clamp(0, visibleChanged.length - 1) + 1}/${visibleChanged.length}',
                            style: M3ETokens.monoStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Đoạn tiếp theo',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            onPressed: () => _jumpTo(_activePos + 1),
                            icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 17,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (!widget.showAllAuthors &&
                      widget.canRestore &&
                      widget.onRestore != null) ...[
                    FilledButton.tonalIcon(
                      onPressed: widget.onRestore,
                      style: FilledButton.styleFrom(
                        backgroundColor: cs.primaryContainer,
                        foregroundColor: cs.onPrimaryContainer,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            M3ETokens.chipPillRadius,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 32),
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      icon: const Icon(Icons.restore_rounded, size: 15),
                      label: const Text('Khôi phục'),
                    ),
                    const SizedBox(width: 2),
                  ],
                  IconButton(
                    tooltip: 'Đóng xem lịch sử',
                    visualDensity: VisualDensity.compact,
                    color: cs.onSurfaceVariant,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Quiet legend dots (single mode) or M3E filter pills (all authors)
              if (widget.showAllAuthors)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _M3EFilterPill(
                      label: 'Tất cả',
                      color: cs.primary,
                      selected: _selectedAuthorFilter == null,
                      onTap: () => setState(() {
                        _selectedAuthorFilter = null;
                        _activePos = 0;
                      }),
                    ),
                    for (final entry in _authorWordCounts.entries)
                      _M3EFilterPill(
                        label: '${entry.key} (+${entry.value})',
                        color: CollabAuthorColors.colorFor(entry.key),
                        selected: _selectedAuthorFilter == entry.key,
                        onTap: () {
                          setState(() {
                            _selectedAuthorFilter =
                                _selectedAuthorFilter == entry.key
                                    ? null
                                    : entry.key;
                            _activePos = 0;
                          });
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _jumpTo(0);
                          });
                        },
                      ),
                  ],
                )
              else
                Row(
                  children: [
                    _QuietLegendItem(
                      color: Colors.red.withValues(alpha: isDark ? 0.5 : 0.4),
                      label: 'Đã xóa',
                      strikethrough: true,
                    ),
                    const SizedBox(width: 14),
                    _QuietLegendItem(
                      color: accentColor,
                      label: 'Đã thêm ($singleAuthor)',
                    ),
                  ],
                ),
            ],
          ),
        ),

        // Seamless document canvas (no box-in-a-box border) with clean
        // Google Docs-style inline text highlights.
        Expanded(
          child: _changedParagraphIndices.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          size: 36,
                          color: cs.primary.withValues(alpha: 0.7),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          widget.showAllAuthors
                              ? 'Chưa có đoạn nào khác biệt so với bản gốc đầu tiên.'
                              : 'Mốc này giống hệt nội dung hiện tại.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                )
              : SelectionArea(
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(4, 10, 4, 84),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < _paragraphs.length; i++)
                          _buildParagraphRow(
                            context,
                            paragraph: _paragraphs[i],
                            isActive: i == activeParagraphIdx,
                            isDark: isDark,
                            cs: cs,
                          ),
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildParagraphRow(
    BuildContext context, {
    required _DiffParagraph paragraph,
    required bool isActive,
    required bool isDark,
    required ColorScheme cs,
  }) {
    if (paragraph.segments.isEmpty) {
      return const SizedBox(height: 10);
    }

    return Padding(
      key: paragraph.key,
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: RichText(
        text: TextSpan(
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                height: 1.62,
                color: cs.onSurface,
              ),
          children: [
            for (final seg in paragraph.segments)
              _buildTextSpan(seg, isActive: isActive, isDark: isDark),
          ],
        ),
      ),
    );
  }

  TextSpan _buildTextSpan(
    _AttributedSegment seg, {
    required bool isActive,
    required bool isDark,
  }) {
    if (seg.op == DIFF_EQUAL || seg.author.isEmpty) {
      return TextSpan(text: seg.text);
    }
    if (widget.showAllAuthors &&
        _selectedAuthorFilter != null &&
        seg.author != _selectedAuthorFilter) {
      return TextSpan(text: seg.text);
    }

    final isDelete = seg.op == DIFF_DELETE;
    final authorColor = CollabAuthorColors.colorFor(seg.author);
    final bg = isDelete
        ? Colors.red.withValues(
            alpha: isActive ? (isDark ? 0.42 : 0.28) : (isDark ? 0.25 : 0.16),
          )
        : authorColor.withValues(
            alpha: isActive ? (isDark ? 0.44 : 0.30) : (isDark ? 0.26 : 0.18),
          );

    return TextSpan(
      text: seg.text,
      style: TextStyle(
        backgroundColor: bg,
        decoration: isDelete ? TextDecoration.lineThrough : null,
        decorationColor: isDelete
            ? (isDark ? Colors.red.shade300 : Colors.red.shade700)
            : null,
        color: isDelete
            ? (isDark ? Colors.red.shade200 : Colors.red.shade900)
            : null,
        fontWeight: isActive ? FontWeight.w600 : null,
      ),
    );
  }
}

class _M3EFilterPill extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _M3EFilterPill({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final radius = selected
        ? M3ETokens.chipSelectedRadius
        : M3ETokens.chipPillRadius;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        child: AnimatedContainer(
          duration: M3ETokens.springDuration,
          curve: M3ETokens.springCurve,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.22)
                : cs.surface.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: selected ? color : cs.outlineVariant.withValues(alpha: 0.5),
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: cs.onSurface,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuietLegendItem extends StatelessWidget {
  final Color color;
  final String label;
  final bool strikethrough;

  const _QuietLegendItem({
    required this.color,
    required this.label,
    this.strikethrough = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                decoration: strikethrough ? TextDecoration.lineThrough : null,
                fontWeight: FontWeight.w500,
              ),
        ),
      ],
    );
  }
}
