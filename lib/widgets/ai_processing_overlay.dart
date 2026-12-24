import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

/// Mode for [AiProcessingOverlay] so the veil matches the active workflow.
enum AiOverlayMode {
  /// Active neural-listening veil while dictating with the microphone.
  listening,

  /// High-intensity processing veil while AI or offline Whisper runs.
  processing,
}

/// Futuristic translucent AI veil overlaid on the note editor page.
///
/// Features:
/// - Subtle frosted glass shield that visibly locks the underlying note
/// - Drifting ambient plasma glow orbs
/// - Rotating chromatic neon aura border with blurred bloom
/// - Sweeping horizontal neural scanline beam
/// - Compact dark-glass HUD pill with animated waveform/core and optional Stop action
class AiProcessingOverlay extends StatefulWidget {
  final bool visible;
  final AiOverlayMode mode;
  final String label;
  final bool blockInteraction;
  final VoidCallback? onStop;

  const AiProcessingOverlay({
    super.key,
    required this.visible,
    this.mode = AiOverlayMode.processing,
    this.label = 'AI đang xử lý...',
    this.blockInteraction = true,
    this.onStop,
  });

  @override
  State<AiProcessingOverlay> createState() => _AiProcessingOverlayState();
}

class _AiProcessingOverlayState extends State<AiProcessingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
    if (widget.visible) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant AiProcessingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.visible && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isListening = widget.mode == AiOverlayMode.listening;
    final shouldBlock = widget.visible && widget.blockInteraction;

    // Palette tuned for a dramatic, high-tech AI look on both light & dark themes.
    final colors = isListening
        ? const [
            Color(0xFFFF2A5F), // Neon crimson
            Color(0xFF9333EA), // Electric violet
            Color(0xFF00E5FF), // Cyber cyan
            Color(0xFFFF6B35), // Hot coral
            Color(0xFFFF2A5F),
          ]
        : const [
            Color(0xFF00E5FF), // Cyber cyan
            Color(0xFF6366F1), // Deep indigo
            Color(0xFFA855F7), // Neon violet
            Color(0xFFEC4899), // Magenta pulse
            Color(0xFF00E5FF),
          ];

    final coreAccent = isListening
        ? const Color(0xFFFF2A5F)
        : const Color(0xFF00E5FF);

    return IgnorePointer(
      ignoring: !shouldBlock,
      child: AnimatedOpacity(
        opacity: widget.visible ? 1.0 : 0.0,
        duration: widget.visible
            ? const Duration(milliseconds: 180)
            : const Duration(milliseconds: 90),
        curve: Curves.easeOutCubic,
        child: widget.visible
            ? RepaintBoundary(
                child: AbsorbPointer(
                  absorbing: shouldBlock,
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 1.6, sigmaY: 1.6),
                      child: AnimatedBuilder(
                        animation: _controller,
                        builder: (context, _) {
                          final t = _controller.value;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              // 1. Custom painted glass tint, drifting plasma orbs,
                              //    neural scan beam, and rotating neon aura border.
                              CustomPaint(
                                painter: _AiVeilPainter(
                                  progress: t,
                                  colors: colors,
                                  isListening: isListening,
                                ),
                              ),

                              // 2. Dark-glass floating HUD pill (interactive Stop button)
                              Align(
                                alignment: Alignment.topCenter,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 14),
                                  child: _HudPill(
                                    label: widget.label,
                                    accent: coreAccent,
                                    secondary: colors[1],
                                    progress: t,
                                    isListening: isListening,
                                    onStop: widget.onStop,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );
  }
}

class _AiVeilPainter extends CustomPainter {
  final double progress;
  final List<Color> colors;
  final bool isListening;

  const _AiVeilPainter({
    required this.progress,
    required this.colors,
    required this.isListening,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final angle = progress * 2 * math.pi;
    final pulse = 0.5 + 0.5 * math.sin(angle * 2);

    // 1. Deep translucent obsidian vignette (clearly feels "AI shield engaged")
    final vignette = RadialGradient(
      center: Alignment.center,
      radius: 0.92,
      colors: [
        const Color(0xFF060712).withValues(alpha: 0.14),
        const Color(0xFF090818).withValues(alpha: 0.34 + 0.06 * pulse),
      ],
    );
    canvas.drawRect(rect, Paint()..shader = vignette.createShader(rect));

    // 2. Drifting plasma orbs near edges/corners
    final orb1 = Offset(
      size.width * (0.20 + 0.16 * math.cos(angle)),
      size.height * (0.22 + 0.14 * math.sin(angle)),
    );
    final orb2 = Offset(
      size.width * (0.80 + 0.14 * math.sin(angle)),
      size.height * (0.76 + 0.15 * math.cos(angle)),
    );
    final orb3 = Offset(
      size.width * (0.52 + 0.22 * math.cos(angle + 2.1)),
      size.height * (0.12 + 0.08 * math.sin(angle * 2)),
    );

    _drawOrb(canvas, orb1, size.shortestSide * 0.42, colors[0], 0.20);
    _drawOrb(canvas, orb2, size.shortestSide * 0.46, colors[1], 0.18);
    _drawOrb(canvas, orb3, size.shortestSide * 0.30, colors[2], 0.16);

    // 3. Sweeping horizontal neural scanline beam
    final scanY = (progress * 1.25 - 0.125) * size.height;
    final beamHeight = size.height * 0.18;
    final beamRect = Rect.fromLTWH(0, scanY - beamHeight, size.width, beamHeight);
    final beamGrad = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Colors.transparent,
        colors[2].withValues(alpha: 0.10),
        colors[0].withValues(alpha: 0.24),
      ],
    );
    canvas.drawRect(beamRect, Paint()..shader = beamGrad.createShader(beamRect));

    // Crisp leading laser edge
    final linePaint = Paint()
      ..strokeWidth = 1.6
      ..shader = LinearGradient(
        colors: [
          Colors.transparent,
          colors[2].withValues(alpha: 0.75),
          Colors.white.withValues(alpha: 0.90),
          colors[0].withValues(alpha: 0.75),
          Colors.transparent,
        ],
      ).createShader(Rect.fromLTWH(0, scanY, size.width, 2));
    canvas.drawLine(Offset(0, scanY), Offset(size.width, scanY), linePaint);

    // 4. Rotating chromatic aura border (outer glow + crisp inner edge)
    final sweepShader = SweepGradient(
      center: Alignment.center,
      colors: colors,
      transform: GradientRotation(angle),
    ).createShader(rect);

    final glowBorder = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10.0 + 4.0 * pulse
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10)
      ..shader = sweepShader;
    canvas.drawRect(rect.deflate(3), glowBorder);

    final sharpBorder = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isListening ? 2.4 : 2.6
      ..shader = sweepShader;
    canvas.drawRect(rect.deflate(1.2), sharpBorder);

    // 5. Subtle corner tech brackets for extra "system active" sharpness
    _drawCornerBrackets(canvas, size, colors[0].withValues(alpha: 0.85));
  }

  void _drawOrb(
    Canvas canvas,
    Offset center,
    double radius,
    Color color,
    double alpha,
  ) {
    final r = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: alpha),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(r);
    canvas.drawCircle(center, radius, paint);
  }

  void _drawCornerBrackets(Canvas canvas, Size size, Color color) {
    const len = 18.0;
    const inset = 10.0;
    final p = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(inset, inset + len)
        ..lineTo(inset, inset)
        ..lineTo(inset + len, inset),
      p,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - inset - len, inset)
        ..lineTo(size.width - inset, inset)
        ..lineTo(size.width - inset, inset + len),
      p,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(inset, size.height - inset - len)
        ..lineTo(inset, size.height - inset)
        ..lineTo(inset + len, size.height - inset),
      p,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - inset - len, size.height - inset)
        ..lineTo(size.width - inset, size.height - inset)
        ..lineTo(size.width - inset, size.height - inset - len),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant _AiVeilPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.isListening != isListening ||
        oldDelegate.colors != colors;
  }
}

class _HudPill extends StatelessWidget {
  final String label;
  final Color accent;
  final Color secondary;
  final double progress;
  final bool isListening;
  final VoidCallback? onStop;

  const _HudPill({
    required this.label,
    required this.accent,
    required this.secondary,
    required this.progress,
    required this.isListening,
    this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final pulse = 0.5 + 0.5 * math.sin(progress * 4 * math.pi);

    return Container(
      padding: EdgeInsets.fromLTRB(14, 7, onStop != null ? 8 : 14, 7),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0B14).withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          width: 1.2,
          color: Color.lerp(accent, secondary, pulse)!.withValues(alpha: 0.78),
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.35),
            blurRadius: 18,
            spreadRadius: -1,
          ),
          BoxShadow(
            color: secondary.withValues(alpha: 0.25),
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isListening)
            _WaveformBars(progress: progress, color: accent)
          else
            Transform.rotate(
              angle: progress * 2 * math.pi,
              child: Icon(
                Icons.auto_awesome,
                size: 15,
                color: Color.lerp(accent, secondary, pulse),
              ),
            ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: accent.withValues(alpha: 0.50), width: 0.7),
            ),
            child: Text(
              isListening ? 'LIVE' : 'AI',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.1,
                color: accent,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFFF8FAFC),
              letterSpacing: 0.2,
            ),
          ),
          if (onStop != null) ...[
            const SizedBox(width: 10),
            Material(
              color: accent.withValues(alpha: 0.22),
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onStop,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.stop_rounded, size: 13, color: accent),
                      const SizedBox(width: 3),
                      const Text(
                        'Dừng',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFF8FAFC),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WaveformBars extends StatelessWidget {
  final double progress;
  final Color color;

  const _WaveformBars({required this.progress, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 16,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(5, (i) {
          final wave = 0.35 +
              0.65 *
                  (0.5 + 0.5 * math.sin(progress * 6 * math.pi + i * 1.15));
          return Container(
            width: 2.6,
            height: 14 * wave,
            margin: const EdgeInsets.symmetric(horizontal: 1.2),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.65),
                  blurRadius: 4,
                ),
              ],
            ),
          );
        }),
      ),
    );
  }
}
