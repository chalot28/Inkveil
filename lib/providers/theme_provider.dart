import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/m3e_tokens.dart';

/// Color scheme type variations inspired by Google Pixel
enum ColorSchemeType {
  content,   // Base color
  vibrant,   // Saturated, bold
  muted,     // Desaturated, subtle
  pastel,    // Light, soft
}

/// Color family with variations
class ColorFamily {
  final String name;
  final Color content;
  final Color vibrant;
  final Color muted;
  final Color pastel;

  const ColorFamily({
    required this.name,
    required this.content,
    required this.vibrant,
    required this.muted,
    required this.pastel,
  });

  Color getVariation(ColorSchemeType type) {
    switch (type) {
      case ColorSchemeType.content:
        return content;
      case ColorSchemeType.vibrant:
        return vibrant;
      case ColorSchemeType.muted:
        return muted;
      case ColorSchemeType.pastel:
        return pastel;
    }
  }

  String getVariationName(ColorSchemeType type) {
    switch (type) {
      case ColorSchemeType.content:
        return '$name - Cơ bản';
      case ColorSchemeType.vibrant:
        return '$name - Rực rỡ';
      case ColorSchemeType.muted:
        return '$name - Nhẹ nhàng';
      case ColorSchemeType.pastel:
        return '$name - Pastel';
    }
  }
}

/// Provider class for managing app-wide theme settings
class ThemeProvider extends ChangeNotifier {
  static const String _themeModeKey = 'theme_mode';
  static const String _seedColorKey = 'seed_color';
  static const String _schemeTypeKey = 'scheme_type';
  
  ThemeMode _themeMode = ThemeMode.system;
  Color _seedColor = const Color(0xFF6750A4); // Deep Purple content
  ColorSchemeType _schemeType = ColorSchemeType.content;

  ThemeMode get themeMode => _themeMode;
  Color get seedColor => _seedColor;
  ColorSchemeType get schemeType => _schemeType;

  // Color families inspired by Google Pixel Material You
  static const List<ColorFamily> colorFamilies = [
    ColorFamily(
      name: 'Đỏ',
      content: Color(0xFFB3261E),
      vibrant: Color(0xFFE53935),
      muted: Color(0xFF8D6E63),
      pastel: Color(0xFFEF9A9A),
    ),
    ColorFamily(
      name: 'Hồng',
      content: Color(0xFFC2185B),
      vibrant: Color(0xFFEC407A),
      muted: Color(0xFFAD1457),
      pastel: Color(0xFFF48FB1),
    ),
    ColorFamily(
      name: 'Tím',
      content: Color(0xFF6750A4),
      vibrant: Color(0xFF9C27B0),
      muted: Color(0xFF7B1FA2),
      pastel: Color(0xFFCE93D8),
    ),
    ColorFamily(
      name: 'Xanh đậm',
      content: Color(0xFF3700B3),
      vibrant: Color(0xFF6200EA),
      muted: Color(0xFF4A148C),
      pastel: Color(0xFFB39DDB),
    ),
    ColorFamily(
      name: 'Xanh dương',
      content: Color(0xFF1976D2),
      vibrant: Color(0xFF2196F3),
      muted: Color(0xFF1565C0),
      pastel: Color(0xFF90CAF9),
    ),
    ColorFamily(
      name: 'Xanh lơ',
      content: Color(0xFF0097A7),
      vibrant: Color(0xFF00BCD4),
      muted: Color(0xFF00838F),
      pastel: Color(0xFF80DEEA),
    ),
    ColorFamily(
      name: 'Xanh lá',
      content: Color(0xFF388E3C),
      vibrant: Color(0xFF4CAF50),
      muted: Color(0xFF2E7D32),
      pastel: Color(0xFFA5D6A7),
    ),
    ColorFamily(
      name: 'Cam',
      content: Color(0xFFF57C00),
      vibrant: Color(0xFFFF9800),
      muted: Color(0xFFE65100),
      pastel: Color(0xFFFFCC80),
    ),
  ];

  ThemeProvider() {
    _loadTheme();
  }

  /// Load saved theme preference, seed color, and scheme type from SharedPreferences
  Future<void> _loadTheme() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      
      // Load theme mode
      final savedTheme = prefs.getString(_themeModeKey);
      if (savedTheme != null) {
        _themeMode = ThemeMode.values.firstWhere(
          (mode) => mode.toString() == savedTheme,
          orElse: () => ThemeMode.system,
        );
      }
      
      // Load seed color
      final savedColorValue = prefs.getInt(_seedColorKey);
      if (savedColorValue != null) {
        _seedColor = Color(savedColorValue);
      }
      
      // Load scheme type
      final savedSchemeType = prefs.getInt(_schemeTypeKey);
      if (savedSchemeType != null && savedSchemeType < ColorSchemeType.values.length) {
        _schemeType = ColorSchemeType.values[savedSchemeType];
      }
      
      notifyListeners();
    } catch (e) {
      print('❌ Error loading theme: $e');
    }
  }

  /// Set theme mode and persist to SharedPreferences
  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;

    _themeMode = mode;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_themeModeKey, mode.toString());
      print('✅ Theme saved: $mode');
    } catch (e) {
      print('❌ Error saving theme: $e');
    }
  }

  /// Set seed color and scheme type, then persist
  Future<void> setColorScheme(Color color, ColorSchemeType type) async {
    if (_seedColor == color && _schemeType == type) return;

    _seedColor = color;
    _schemeType = type;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_seedColorKey, color.value);
      await prefs.setInt(_schemeTypeKey, type.index);
      print('✅ Color scheme saved: ${color.value}, ${type.name}');
    } catch (e) {
      print('❌ Error saving color scheme: $e');
    }
  }

  /// Get user-friendly theme name
  String getThemeName() {
    switch (_themeMode) {
      case ThemeMode.light:
        return 'Sáng';
      case ThemeMode.dark:
        return 'Tối';
      case ThemeMode.system:
        return 'Theo hệ thống';
    }
  }

  /// Get current color scheme name
  String getCurrentColorName() {
    // Find matching color family
    for (final family in colorFamilies) {
      if (family.content == _seedColor ||
          family.vibrant == _seedColor ||
          family.muted == _seedColor ||
          family.pastel == _seedColor) {
        return family.getVariationName(_schemeType);
      }
    }
    return 'Màu tùy chỉnh';
  }

  /// Builds a Material 3 Expressive ThemeData with Semantic Surface & Typography tokens.
  ThemeData buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    );

    final colorScheme = baseScheme.copyWith(
      surface: isDark ? M3ETokens.surfaceDarkOled : M3ETokens.surfaceLight,
      surfaceContainerLow: isDark ? M3ETokens.surfaceCardDark : M3ETokens.surfaceCardLight,
      surfaceContainer: isDark ? M3ETokens.surfaceCardDark : M3ETokens.surfaceCardLight,
      surfaceContainerHigh:
          isDark ? M3ETokens.surfaceCardElevatedDark : M3ETokens.surfaceCardElevatedLight,
    );

    final baseTheme = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: colorScheme.surface,
    );

    return baseTheme.copyWith(
      textTheme: M3ETokens.buildTextTheme(baseTheme.textTheme, brightness),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(M3ETokens.bottomSheetRadius),
          ),
        ),
      ),
    );
  }
}
