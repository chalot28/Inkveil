import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Material 3 Expressive (M3E) Semantic Design Tokens for Safe Note AI v2.0.
class M3ETokens {
  // === Semantic Surface Tokens ===
  static const Color surfaceDarkOled = Color(0xFF0D0F14);
  static const Color surfaceCardDark = Color(0xFF161A23);
  static const Color surfaceCardElevatedDark = Color(0xFF1E2430);

  static const Color surfaceLight = Color(0xFFF7F8FC);
  static const Color surfaceCardLight = Color(0xFFFFFFFF);
  static const Color surfaceCardElevatedLight = Color(0xFFEEF1F8);

  // === Locked Semantic Accent Tokens ===
  // AI Assistant Accent (Indigo -> Violet)
  static const Color aiIndigo = Color(0xFF6366F1);
  static const Color aiViolet = Color(0xFF8B5CF6);
  static const LinearGradient aiGradient = LinearGradient(
    colors: [aiIndigo, aiViolet],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  // Vault XChaCha20 Accent (Emerald = Locked/Safe, Amber = Unlocked)
  static const Color vaultSafeEmerald = Color(0xFF10B981);
  static const Color vaultOpenAmber = Color(0xFFF59E0B);

  // === Shape & Motion Constants ===
  static const double cardRadius = 20.0;
  static const double bottomSheetRadius = 28.0;
  static const double chipPillRadius = 999.0;
  static const double chipSelectedRadius = 12.0;

  static const Duration springDuration = Duration(milliseconds: 340);
  static const Curve springCurve = Curves.easeOutBack;

  /// Builds M3 Expressive TextTheme using Plus Jakarta Sans.
  static TextTheme buildTextTheme(TextTheme base, Brightness brightness) {
    final jakarta = GoogleFonts.plusJakartaSansTextTheme(base);
    final onSurface = brightness == Brightness.dark
        ? const Color(0xFFF1F5F9)
        : const Color(0xFF0F172A);

    return jakarta.copyWith(
      displaySmall: jakarta.displaySmall?.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        color: onSurface,
      ),
      headlineSmall: jakarta.headlineSmall?.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: onSurface,
      ),
      titleMedium: jakarta.titleMedium?.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: onSurface,
      ),
      bodyMedium: jakarta.bodyMedium?.copyWith(
        fontSize: 13.5,
        fontWeight: FontWeight.w400,
        color: onSurface.withValues(alpha: 0.72),
        height: 1.45,
      ),
    );
  }

  /// Monospace font for code blocks, raw markdown, passwords, and math results.
  static TextStyle monoStyle({
    double fontSize = 13,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
  }) {
    return GoogleFonts.jetBrainsMono(
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
    );
  }
}
