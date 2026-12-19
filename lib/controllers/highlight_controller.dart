import 'package:flutter/material.dart';


class HighlightTextController extends TextEditingController {
  HighlightTextController({String? text}) : super(text: text);


  static final RegExp _highlightRegex = RegExp(r'\[#([0-9a-fA-F]{6}):(.*?)\]');

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final spans = <InlineSpan>[];
    final currentText = text;
    int lastMatchEnd = 0;

    for (final match in _highlightRegex.allMatches(currentText)) {
      // Add plain text before the match
      if (match.start > lastMatchEnd) {
        spans.add(TextSpan(
          text: currentText.substring(lastMatchEnd, match.start),
          style: style,
        ));
      }

      final colorHex = match.group(1)!;
      final content = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));

      // Add highlighted text
      spans.add(TextSpan(
        text: content,
        style: style?.copyWith(
          backgroundColor: color.withOpacity(0.5),
        ),
      ));

      lastMatchEnd = match.end;
    }

    // Add remaining plain text
    if (lastMatchEnd < currentText.length) {
      spans.add(TextSpan(
        text: currentText.substring(lastMatchEnd),
        style: style,
      ));
    }

    return TextSpan(
      children: spans,
      style: style,
    );
  }


  void highlightSelection(Color color) {
    // If no selection, do nothing or show message (handled by UI)
    if (selection.isCollapsed) return;

    final colorHex = color.value.toRadixString(16).substring(2).toUpperCase();
    final selectedText = text.substring(selection.start, selection.end);
    


    final newContent = '[#$colorHex:$selectedText]';
    
    final newText = text.replaceRange(selection.start, selection.end, newContent);
    final newSelectionEnd = selection.start + newContent.length;

    value = value.copyWith(
      text: newText,
      selection: TextSelection.collapsed(offset: newSelectionEnd),
      composing: TextRange.empty,
    );
  }
}
