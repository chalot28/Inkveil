import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// Loaded prompt entry from `assets/prompts/live_index_prompts.json`.
class PromptConfig {
  final String system;
  final double temperature;
  final int maxTokens;

  const PromptConfig({
    required this.system,
    required this.temperature,
    required this.maxTokens,
  });

  factory PromptConfig.fromJson(Map<String, dynamic> json) {
    return PromptConfig(
      system: json['system']?.toString() ?? '',
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.1,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 1024,
    );
  }
}

/// Centralized loader for externalized English JSON prompts used by
/// [LiveIndexService]. No prompt strings live inside Dart logic.
class LiveIndexPromptLoader {
  static const String assetPath = 'assets/prompts/live_index_prompts.json';

  static Map<String, PromptConfig>? _cache;

  static Future<PromptConfig> load(String key) async {
    if (_cache == null) {
      final raw = await rootBundle.loadString(assetPath);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final map = <String, PromptConfig>{};
      decoded.forEach((k, value) {
        if (value is Map<String, dynamic> && value.containsKey('system')) {
          map[k] = PromptConfig.fromJson(value);
        }
      });
      _cache = map;
    }

    final entry = _cache![key];
    if (entry == null) {
      throw StateError('Prompt key "$key" not found in $assetPath');
    }
    return entry;
  }

  /// Clears cached prompts (useful during hot-reload or tests).
  static void clearCache() => _cache = null;
}
