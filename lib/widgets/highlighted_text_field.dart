import 'package:flutter/material.dart';

class HighlightedTextField extends StatefulWidget {
  final TextEditingController controller;
  final String? labelText;
  final String? hintText;
  final FormFieldValidator<String>? validator;
  final bool expands;
  final int? maxLines;

  const HighlightedTextField({
    super.key,
    required this.controller,
    this.labelText,
    this.hintText,
    this.validator,
    this.expands = false,
    this.maxLines,
  });

  @override
  State<HighlightedTextField> createState() => _HighlightedTextFieldState();
}

class _HighlightedTextFieldState extends State<HighlightedTextField> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    setState(() {});
  }

  TextSpan _buildTextSpan(String text) {
    final spans = <InlineSpan>[];
    final highlightRegex = RegExp(r'\[\[#([0-9a-fA-F]{6}):(.*?)\]\]');
    int lastEnd = 0;

    for (final match in highlightRegex.allMatches(text)) {

      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: text.substring(lastEnd, match.start),
          style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
        ));
      }


      final colorHex = match.group(1)!;
      final highlightedText = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));

      spans.add(TextSpan(
        text: highlightedText,
        style: TextStyle(
          fontSize: 15,
          height: 1.5,
          color: Colors.black87,
          backgroundColor: color.withOpacity(0.6),
        ),
      ));

      lastEnd = match.end;
    }


    if (lastEnd < text.length) {
      spans.add(TextSpan(
        text: text.substring(lastEnd),
        style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
      ));
    }

    return TextSpan(children: spans);
  }

  @override
  Widget build(BuildContext context) {
    return FormField<String>(
      validator: widget.validator,
      builder: (formFieldState) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: formFieldState.hasError ? Colors.red : Colors.grey.shade400,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.labelText != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 12, top: 8),
                      child: Text(
                        widget.labelText!,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey[700],
                        ),
                      ),
                    ),
                  Expanded(
                    child: TextField(
                      controller: widget.controller,
                      decoration: InputDecoration(
                        hintText: widget.hintText,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.all(12),
                        hintStyle: TextStyle(color: Colors.grey[400]),
                      ),
                      maxLines: widget.maxLines,
                      expands: widget.expands,
                      textAlignVertical: TextAlignVertical.top,
                      style: const TextStyle(fontSize: 15, height: 1.5),
                      buildCounter: (context, {required currentLength, required isFocused, maxLength}) => null,
                    ),
                  ),
                ],
              ),
            ),
            if (formFieldState.hasError)
              Padding(
                padding: const EdgeInsets.only(left: 12, top: 4),
                child: Text(
                  formFieldState.errorText!,
                  style: const TextStyle(color: Colors.red, fontSize: 12),
                ),
              ),
          ],
        );
      },
    );
  }
}


class HighlightingTextEditingController extends TextEditingController {
  HighlightingTextEditingController({String? text}) : super(text: text);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final spans = <InlineSpan>[];
    final text = this.text;
    final highlightRegex = RegExp(r'\[\[#([0-9a-fA-F]{6}):(.*?)\]\]');
    int lastEnd = 0;

    for (final match in highlightRegex.allMatches(text)) {
      // Text before highlight
      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: text.substring(lastEnd, match.start),
          style: style,
        ));
      }

      // Highlighted text
      final colorHex = match.group(1)!;
      final highlightedText = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));

      spans.add(TextSpan(
        text: highlightedText,
        style: style?.copyWith(
          backgroundColor: color.withOpacity(0.6),
        ),
      ));

      lastEnd = match.end;
    }

    // Remaining text
    if (lastEnd < text.length) {
      spans.add(TextSpan(
        text: text.substring(lastEnd),
        style: style,
      ));
    }

    return TextSpan(
      children: spans,
      style: style,
    );
  }
}
