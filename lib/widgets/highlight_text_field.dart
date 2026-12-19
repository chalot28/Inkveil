import 'package:flutter/material.dart';

class HighlightTextField extends StatefulWidget {
  final TextEditingController controller;
  final String? hintText;

  const HighlightTextField({
    super.key,
    required this.controller,
    this.hintText,
  });

  @override
  State<HighlightTextField> createState() => _HighlightTextFieldState();
}

class _HighlightTextFieldState extends State<HighlightTextField> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_rebuild);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_rebuild);
    _scrollController.dispose();
    super.dispose();
  }

  void _rebuild() {
    setState(() {});
  }

  List<TextSpan> _buildHighlightedSpans() {
    final text = widget.controller.text;
    final spans = <TextSpan>[];
    final regex = RegExp(r'<<([0-9a-fA-F]{6})\|(.*?)>>');
    int lastEnd = 0;

    for (final match in regex.allMatches(text)) {

      if (match.start > lastEnd) {
        spans.add(TextSpan(
          text: text.substring(lastEnd, match.start),
          style: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
        ));
      }


      final colorHex = match.group(1)!;
      final highlightText = match.group(2)!;
      final color = Color(int.parse('FF$colorHex', radix: 16));

      spans.add(TextSpan(
        text: highlightText,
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

    return spans;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Rich text overlay (hiển thị highlight)
        SingleChildScrollView(
          controller: _scrollController,
          padding: const EdgeInsets.all(12),
          child: IgnorePointer(
            child: RichText(
              text: TextSpan(
                children: _buildHighlightedSpans().isEmpty
                    ? [
                        TextSpan(
                          text: widget.controller.text.isEmpty
                              ? (widget.hintText ?? '')
                              : widget.controller.text,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.5,
                            color: widget.controller.text.isEmpty
                                ? Colors.grey.shade400
                                : Colors.black87,
                          ),
                        ),
                      ]
                    : _buildHighlightedSpans(),
              ),
            ),
          ),
        ),

        // TextField (transparent để nhập text)
        TextField(
          controller: widget.controller,
          scrollController: _scrollController,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(
            fontSize: 15,
            height: 1.5,
            color: Colors.transparent, // Text transparent
          ),
          cursorColor: Colors.blue, // Cursor vẫn hiện
          cursorWidth: 2,
          decoration: InputDecoration(
            hintText: widget.hintText,
            hintStyle: const TextStyle(color: Colors.transparent),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.all(12),
          ),
        ),
      ],
    );
  }
}
