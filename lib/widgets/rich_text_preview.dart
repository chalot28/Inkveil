import 'dart:convert';
import 'package:flutter/material.dart';

class RichTextPreview extends StatelessWidget {
  final String content;
  final int maxLines;

  const RichTextPreview({
    super.key,
    required this.content,
    this.maxLines = 2,
  });

  Color? _parseHexColor(dynamic raw) {
    if (raw is! String || raw.isEmpty) return null;
    final clean = raw.replaceFirst('#', '').trim();
    if (clean.length == 6) {
      final val = int.tryParse('FF$clean', radix: 16);
      return val != null ? Color(val) : null;
    }
    if (clean.length == 8) {
      final val = int.tryParse(clean, radix: 16);
      return val != null ? Color(val) : null;
    }
    return null;
  }

  List<InlineSpan> _buildQuillSpans(BuildContext context, TextStyle baseStyle) {
    final trimmed = content.trimLeft();
    if (!trimmed.startsWith('[')) return const [];

    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! List) return const [];

      final spans = <InlineSpan>[];
      for (final op in decoded) {
        if (op is! Map) continue;
        final insert = op['insert'];
        if (insert is! String) continue;

        final attrs = op['attributes'] is Map ? op['attributes'] as Map : const {};
        final textColor = _parseHexColor(attrs['color']);
        final bgColor = _parseHexColor(attrs['background']);
        final isBold = attrs['bold'] == true;
        final isItalic = attrs['italic'] == true;
        final isUnderline = attrs['underline'] == true;

        final cleanText = insert.replaceAll(RegExp(r'\n+'), ' ');
        if (cleanText.isEmpty) continue;

        spans.add(
          TextSpan(
            text: cleanText,
            style: baseStyle.copyWith(
              color: textColor ?? baseStyle.color,
              backgroundColor: bgColor?.withValues(alpha: 0.45),
              fontWeight: isBold ? FontWeight.w600 : baseStyle.fontWeight,
              fontStyle: isItalic ? FontStyle.italic : baseStyle.fontStyle,
              decoration: isUnderline ? TextDecoration.underline : TextDecoration.none,
            ),
          ),
        );
      }
      return spans;
    } catch (_) {
      return const [];
    }
  }

  List<InlineSpan> _buildLegacySpans(TextStyle baseStyle) {
    final spans = <InlineSpan>[];
    final regex = RegExp(r'<<([0-9a-fA-F]{6})\|(.*?)>>');
    int lastEnd = 0;

    for (final match in regex.allMatches(content)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: content.substring(lastEnd, match.start),
          style: baseStyle,
        ));
      }
      final colorHex = match.group(1)!;
      final highlightedText = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));
      spans.add(TextSpan(
        text: highlightedText,
        style: baseStyle.copyWith(
          backgroundColor: color.withValues(alpha: 0.45),
        ),
      ));
      lastEnd = match.end;
    }

    if (lastEnd < content.length) {
      spans.add(TextSpan(
        text: content.substring(lastEnd),
        style: baseStyle,
      ));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = Theme.of(context).textTheme.bodyMedium ??
        TextStyle(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72),
          fontSize: 13.5,
        );

    if (content.trim().isEmpty) {
      return Text(
        'Không có nội dung',
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: baseStyle.copyWith(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
        ),
      );
    }

    final quillSpans = _buildQuillSpans(context, baseStyle);
    final spans = quillSpans.isNotEmpty ? quillSpans : _buildLegacySpans(baseStyle);

    if (spans.isEmpty) {
      return Text(
        content.replaceAll(RegExp(r'\n+'), ' ').trim(),
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    return RichText(
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(children: spans),
    );
  }
}
