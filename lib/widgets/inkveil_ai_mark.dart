import 'package:flutter/material.dart';

/// Monochrome theme-tinted Inkveil logo mark.
///
/// Renders the transparent cutout silhouette (`assets/icon/inkveil_mark.png`)
/// tinted directly with the active Material 3 `colorScheme.primary` (no dark
/// backdrop box, no bouncing animation).
class InkveilAiMark extends StatelessWidget {
  final double size;
  final Color? color;

  const InkveilAiMark({
    super.key,
    this.size = 64,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.primary;
    return ColorFiltered(
      colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
      child: Image.asset(
        'assets/icon/inkveil_mark.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
      ),
    );
  }
}
