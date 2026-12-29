import 'package:diff_match_patch/diff_match_patch.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/note_revision.dart';
import '../services/export_service.dart';
import '../theme/m3e_tokens.dart';

/// Bottom sheet displaying Time Machine revision history with diff_match_patch highlights.
class TimeMachineSheet extends StatefulWidget {
  final List<NoteRevision> revisions;
  final String currentPlainText;
  final void Function(NoteRevision selected) onRestore;
  final int initialIndex;
  final bool canRestore;

  const TimeMachineSheet({
    super.key,
    required this.revisions,
    required this.currentPlainText,
    required this.onRestore,
    this.initialIndex = 0,
    this.canRestore = true,
  });

  @override
  State<TimeMachineSheet> createState() => _TimeMachineSheetState();
}

class _TimeMachineSheetState extends State<TimeMachineSheet> {
  late int _selectedIndex;
  final DiffMatchPatch _dmp = DiffMatchPatch();

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.revisions.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.revisions.length - 1);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (widget.revisions.isEmpty) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Time Machine', style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              const Text('Chưa có lịch sử phiên bản nào cho ghi chú này. Các mốc sẽ tự động lưu mỗi lần bạn lưu hoặc dùng AI.'),
            ],
          ),
        ),
      );
    }

    final selected = widget.revisions[_selectedIndex];
    final oldPlain = ExportService.extractReadableContent(selected.content);
    final diffs = _dmp.diff(oldPlain, widget.currentPlainText);
    _dmp.diffCleanupSemantic(diffs);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.history, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Time Machine (${widget.revisions.length} mốc)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.canRestore)
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onRestore(selected);
                    },
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('Khôi phục'),
                  )
                else
                  Tooltip(
                    message: 'Chỉ chủ ghi chú mới khôi phục',
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: colorScheme.secondaryContainer.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                      ),
                      child: Text(
                        'Chỉ xem',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSecondaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (widget.revisions.length > 1)
              Slider(
                min: 0,
                max: (widget.revisions.length - 1).toDouble(),
                divisions: widget.revisions.length - 1,
                value: _selectedIndex.toDouble(),
                onChanged: (v) => setState(() => _selectedIndex = v.round()),
              ),
            Text(
              '${selected.label} • ${DateFormat('dd/MM/yyyy HH:mm').format(selected.savedAt)}',
              style: M3ETokens.monoStyle(fontSize: 12, color: colorScheme.primary),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: RichText(
                    text: TextSpan(
                      style: Theme.of(context).textTheme.bodyMedium,
                      children: diffs.map((d) {
                        if (d.operation == DIFF_DELETE) {
                          return TextSpan(
                            text: d.text,
                            style: TextStyle(
                              backgroundColor: Colors.red.withValues(alpha: 0.2),
                              decoration: TextDecoration.lineThrough,
                            ),
                          );
                        }
                        if (d.operation == DIFF_INSERT) {
                          return TextSpan(
                            text: d.text,
                            style: TextStyle(
                              backgroundColor: M3ETokens.vaultSafeEmerald.withValues(alpha: 0.22),
                            ),
                          );
                        }
                        return TextSpan(text: d.text);
                      }).toList(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
