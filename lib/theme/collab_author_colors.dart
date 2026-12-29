import 'package:flutter/material.dart';

/// Deterministic per-author highlight palette modeled after Google Docs
/// version history / suggesting mode so each collaborator gets a consistent,
/// distinguishable color across milestone dots, avatars, and inline diffs.
class CollabAuthorColors {
  static const List<Color> palette = [
    Color(0xFF3B82F6), // Blue
    Color(0xFF10B981), // Emerald
    Color(0xFFF59E0B), // Amber
    Color(0xFF8B5CF6), // Violet
    Color(0xFF0D9488), // Teal
    Color(0xFFEC4899), // Rose
    Color(0xFF6366F1), // Indigo
    Color(0xFF059669), // Jade
  ];

  /// Returns a stable color for [authorKey] (userId or username).
  static Color colorFor(String authorKey) {
    final normalized = authorKey.trim().toLowerCase();
    if (normalized.isEmpty) return palette.first;
    var hash = 0;
    for (final unit in normalized.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return palette[hash % palette.length];
  }

  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  /// Formats an author identifier cleanly for UI display, hiding raw UUIDs.
  static String formatAuthorName(String raw, {String fallback = 'Bạn'}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return fallback;
    if (_uuidRegex.hasMatch(trimmed)) return fallback;
    return trimmed;
  }

  /// Extracts a human-friendly author name from a revision label such as
  /// `"Tự động sao lưu · linh_collab"`. Returns [fallback] if absent or UUID.
  static String extractAuthorFromLabel(
    String label, {
    String fallback = 'Bạn',
  }) {
    final parts = label.split('·');
    if (parts.length >= 2) {
      final candidate = parts.last.trim();
      if (candidate.isNotEmpty) {
        return formatAuthorName(candidate, fallback: fallback);
      }
    }
    return fallback;
  }

  /// Extracts the clean action title without the trailing author tag.
  static String stripAuthorFromLabel(String label) {
    final idx = label.indexOf('·');
    if (idx == -1) return label.trim();
    return label.substring(0, idx).trim();
  }
}
