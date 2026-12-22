import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../theme/m3e_tokens.dart';

/// Material 3 Expressive (M3E) morphing-shape loading indicator.
/// Smoothly rotates and morphs between organic rounded polygons (circle,
/// squircle, 4-leaf clover, and 6-scallop flower) like Google's M3E LoadingIndicator.
class M3ELoadingIndicator extends StatefulWidget {
  final double size;
  final Color? color;
  final bool contained;
  final String? label;

  const M3ELoadingIndicator({
    super.key,
    this.size = 44,
    this.color,
    this.contained = false,
    this.label,
  });

  @override
  State<M3ELoadingIndicator> createState() => _M3ELoadingIndicatorState();
}

class _M3ELoadingIndicatorState extends State<M3ELoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final activeColor = widget.color ?? colorScheme.primary;

    final shapeWidget = AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return CustomPaint(
          size: Size.square(widget.size),
          painter: _M3EShapePainter(
            progress: _controller.value,
            color: activeColor,
          ),
        );
      },
    );

    final indicator = widget.contained
        ? Container(
            padding: EdgeInsets.all(widget.size * 0.28),
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer.withValues(alpha: 0.75),
              shape: BoxShape.circle,
            ),
            child: shapeWidget,
          )
        : shapeWidget;

    if (widget.label == null) return indicator;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        indicator,
        const SizedBox(height: 14),
        Text(
          widget.label!,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _M3EShapePainter extends CustomPainter {
  final double progress;
  final Color color;

  _M3EShapePainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.width * 0.42;
    final rotation = progress * math.pi * 2;

    // Smoothly morph lobe count and amplitude across the cycle (7 -> 10 -> 7)
    final wave = math.sin(progress * math.pi * 2);
    final amplitude = 0.11 + 0.05 * wave.abs();
    final lobes = progress < 0.5 ? 7.0 : 10.0;
    final blend = (progress < 0.5 ? progress * 2 : (progress - 0.5) * 2);
    final smoothAmplitude = amplitude * math.sin(blend * math.pi).clamp(0.3, 1.0);

    final path = Path();
    const steps = 120;
    for (var i = 0; i <= steps; i++) {
      final theta = (i / steps) * math.pi * 2;
      final r = baseRadius * (1 + smoothAmplitude * math.cos(lobes * theta));
      final angle = theta + rotation;
      final x = center.dx + r * math.cos(angle);
      final y = center.dy + r * math.sin(angle);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_M3EShapePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

/// M3 Expressive tonal skeleton cards with shimmer for initial list loading.
class M3ENoteSkeletonList extends StatelessWidget {
  final int count;

  const M3ENoteSkeletonList({super.key, this.count = 4});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final barColor = colorScheme.surfaceContainerHigh;

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
      itemCount: count,
      itemBuilder: (context, index) {
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 18,
                  width: index.isEven ? 180 : 220,
                  decoration: BoxDecoration(
                    color: barColor,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  height: 13,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: barColor.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  height: 13,
                  width: 150,
                  decoration: BoxDecoration(
                    color: barColor.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      height: 20,
                      width: 56,
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: BorderRadius.circular(M3ETokens.chipSelectedRadius),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      height: 12,
                      width: 68,
                      decoration: BoxDecoration(
                        color: barColor.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        )
            .animate(onPlay: (c) => c.repeat())
            .shimmer(duration: 1200.ms, color: colorScheme.surface.withValues(alpha: 0.5));
      },
    );
  }
}
