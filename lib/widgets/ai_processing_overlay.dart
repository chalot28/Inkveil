import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

/// Mode for [AiProcessingOverlay] so the ambient edge glow matches the workflow.
enum AiOverlayMode {
  /// Ambient listening border glow while dictating with the microphone.
  listening,

  /// Ambient processing border glow while AI or offline Whisper runs.
  processing,
}

/// Modern border-only ambient AI glow overlay inspired by contemporary
/// voice/AI interfaces.
///
/// Design goals:
/// - **Edge-only**: no center blur or dark wash, keeping the note crisp and readable.
/// - **Smooth motion**: dedicated entrance/exit controller so the glow blooms
///   in and dissolves out smoothly instead of snapping.
/// - **Minimal**: zero redundant badges or caption text over the editor.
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
    this.label = '',
    this.blockInteraction = true,
    this.onStop,
  });

  @override
  State<AiProcessingOverlay> createState() => _AiProcessingOverlayState();
}

class _AiProcessingOverlayState extends State<AiProcessingOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _flowController;
  late final AnimationController _enterController;
  late final Animation<double> _enterCurve;
  late final Animation<double> _pillSlideCurve;

  // Keep the last active mode/stop callback while fading out so exit is seamless.
  late AiOverlayMode _activeMode;
  VoidCallback? _activeOnStop;

  @override
  void initState() {
    super.initState();
    _activeMode = widget.mode;
    _activeOnStop = widget.onStop;

    _flowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4800),
    );

    _enterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
      reverseDuration: const Duration(milliseconds: 280),
      value: widget.visible ? 1.0 : 0.0,
    );

    _enterCurve = CurvedAnimation(
      parent: _enterController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    _pillSlideCurve = CurvedAnimation(
      parent: _enterController,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );

    _enterController.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && _flowController.isAnimating) {
        _flowController.stop();
      }
      if (mounted) setState(() {});
    });

    if (widget.visible) {
      _flowController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant AiProcessingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.visible) {
      _activeMode = widget.mode;
      _activeOnStop = widget.onStop;
      if (!_flowController.isAnimating) {
        _flowController.repeat();
      }
      if (_enterController.status != AnimationStatus.forward &&
          _enterController.status != AnimationStatus.completed) {
        _enterController.forward();
      }
    } else if (_enterController.status != AnimationStatus.reverse &&
        _enterController.status != AnimationStatus.dismissed) {
      _enterController.reverse();
    }
  }

  @override
  void dispose() {
    _flowController.dispose();
    _enterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isRendering = widget.visible || _enterController.value > 0.0;
    final shouldBlock = widget.visible && widget.blockInteraction;

    if (!isRendering) {
      return const SizedBox.shrink();
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isListening = _activeMode == AiOverlayMode.listening;

    // Refined luminous palettes aligned with M3 Expressive / modern AI aesthetics.
    final colors = isListening
        ? const [
            Color(0xFFFF5E7E), // Soft rose
            Color(0xFFA855F7), // Luminous violet
            Color(0xFF38BDF8), // Sky cyan
            Color(0xFFFF9F68), // Warm coral-amber
            Color(0xFFFF5E7E),
          ]
        : const [
            Color(0xFF6366F1), // M3E AI Indigo
            Color(0xFF8B5CF6), // M3E AI Violet
            Color(0xFF38BDF8), // Luminous sky
            Color(0xFFC084FC), // Soft orchid
            Color(0xFF6366F1),
          ];

    final coreAccent = isListening
        ? const Color(0xFFFF5E7E)
        : const Color(0xFF6366F1);

    return IgnorePointer(
      ignoring: !shouldBlock,
      child: RepaintBoundary(
        child: AbsorbPointer(
          absorbing: shouldBlock,
          child: Semantics(
            label: widget.label.isNotEmpty ? widget.label : null,
            liveRegion: widget.visible,
            child: ClipRect(
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  _flowController,
                  _enterController,
                ]),
                builder: (context, _) {
                  final enter = _enterCurve.value.clamp(0.0, 1.0);
                  final pillSlide = _pillSlideCurve.value;
                  final t = _flowController.value;

                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // 1. Border-only ambient luminous aura (center stays 100% crisp)
                      CustomPaint(
                        painter: _AmbientEdgeGlowPainter(
                          progress: t,
                          enter: enter,
                          colors: colors,
                          isDark: isDark,
                        ),
                      ),

                      // 2. Minimal, text-free floating stop control (only when stoppable)
                      if (_activeOnStop != null)
                        Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Opacity(
                              opacity: enter,
                              child: Transform.translate(
                                offset: Offset(0, -14 * (1.0 - pillSlide)),
                                child: Transform.scale(
                                  scale: 0.88 + 0.12 * pillSlide,
                                  child: _MinimalStopPill(
                                    progress: t,
                                    accent: coreAccent,
                                    secondary: colors[1],
                                    isDark: isDark,
                                    onStop: _activeOnStop!,
                                  ),
                                ),
                              ),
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
      ),
    );
  }
}

class _AmbientEdgeGlowPainter extends CustomPainter {
  final double progress;
  final double enter;
  final List<Color> colors;
  final bool isDark;

  const _AmbientEdgeGlowPainter({
    required this.progress,
    required this.enter,
    required this.colors,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (enter <= 0.001 || size.isEmpty) return;

    final rect = Offset.zero & size;
    final angle = progress * 2 * math.pi;
    final breathe = 0.90 + 0.10 * math.sin(angle * 2);
    final edgeAlphaScale = enter * (isDark ? 1.0 : 0.86);

    // Subtle rounded frame that settles smoothly inward on entrance.
    final settleInset = (1.0 - enter) * -6.0;
    final frameRect = rect.deflate(1.2 + settleInset);
    const frameRadius = Radius.circular(8);
    final outerRRect = RRect.fromRectAndRadius(frameRect, frameRadius);

    // Slightly soft-shifted inner sweep keeps colors flowing smoothly along all 4 sides.
    final sweepShader = SweepGradient(
      center: Alignment.center,
      colors: colors,
      transform: GradientRotation(angle),
    ).createShader(rect);

    // Layer 1: Wide, soft atmospheric edge bloom (feathers smoothly inward, center untouched).
    final outerBloom = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (28.0 * breathe) * (0.45 + 0.55 * enter)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 18.0 * enter)
      ..shader = sweepShader
      ..color = Colors.white.withValues(alpha: 0.24 * edgeAlphaScale);
    canvas.drawRRect(outerRRect, outerBloom);

    // Layer 2: Mid radiant glow giving luminous depth near the edge.
    final midGlow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (10.0 * breathe) * (0.5 + 0.5 * enter)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 7.0 * enter)
      ..shader = sweepShader
      ..color = Colors.white.withValues(alpha: 0.44 * edgeAlphaScale);
    canvas.drawRRect(outerRRect, midGlow);

    // Layer 3: Crisp iridescent hairline rim framing the editor cleanly.
    final crispRim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 + 0.4 * enter
      ..shader = sweepShader
      ..color = Colors.white.withValues(alpha: 0.90 * enter);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(1.1), frameRadius),
      crispRim,
    );
  }

  @override
  bool shouldRepaint(covariant _AmbientEdgeGlowPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.enter != enter ||
        oldDelegate.isDark != isDark ||
        oldDelegate.colors != colors;
  }
}

class _MinimalStopPill extends StatelessWidget {
  final double progress;
  final Color accent;
  final Color secondary;
  final bool isDark;
  final VoidCallback onStop;

  const _MinimalStopPill({
    required this.progress,
    required this.accent,
    required this.secondary,
    required this.isDark,
    required this.onStop,
  });

  @override
  Widget build(BuildContext context) {
    final pulse = 0.5 + 0.5 * math.sin(progress * 4 * math.pi);
    final surface = isDark
        ? const Color(0xFF14161F).withValues(alpha: 0.72)
        : Colors.white.withValues(alpha: 0.78);
    final borderColor =
        Color.lerp(accent, secondary, pulse)!.withValues(alpha: isDark ? 0.50 : 0.42);

    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 5, 5, 5),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: borderColor, width: 1.0),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: isDark ? 0.24 : 0.16),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.08),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _WaveformBars(progress: progress, accent: accent, secondary: secondary),
              const SizedBox(width: 8),
              Material(
                color: accent.withValues(alpha: isDark ? 0.22 : 0.14),
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onStop,
                  child: SizedBox(
                    width: 26,
                    height: 26,
                    child: Icon(
                      Icons.stop_rounded,
                      size: 16,
                      color: accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WaveformBars extends StatelessWidget {
  final double progress;
  final Color accent;
  final Color secondary;

  const _WaveformBars({
    required this.progress,
    required this.accent,
    required this.secondary,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 16,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(4, (i) {
          final phase = progress * 6 * math.pi + i * 1.1;
          final wave = 0.30 + 0.70 * (0.5 + 0.5 * math.sin(phase));
          final color = Color.lerp(accent, secondary, i / 3)!;
          return Container(
            width: 2.8,
            height: 14 * wave,
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(999),
            ),
          );
        }),
      ),
    );
  }
}
