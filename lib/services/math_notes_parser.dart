class MathEvalResult {
  final double value;
  final String formatted;

  const MathEvalResult({required this.value, required this.formatted});
}

/// Evaluates Apple Notes-style inline math expressions ending with `=`.
/// Supports Vietnamese shorthand units (`k` = 1,000, `tr`/`m` = 1,000,000)
/// and ignores descriptive text labels (e.g. "5600G 2.2tr + RAM 800k =").
class MathNotesParser {
  static final RegExp _tokenRegex = RegExp(
    r'(\d+(?:[.,]\d+)?\s*(?:tr|k|m)?|[+\-*/()])',
    caseSensitive: false,
  );

  static MathEvalResult? evaluateLine(String line) {
    final trimmed = line.trim();
    if (!trimmed.endsWith('=')) return null;

    final exprPart = trimmed.substring(0, trimmed.length - 1).trim();
    if (exprPart.isEmpty) return null;

    final tokens = _tokenize(exprPart);
    if (tokens.isEmpty) return null;

    // Require at least one operator or unit so plain text like "Hello =" doesn't trigger
    final hasOperator = tokens.any((t) => t == '+' || t == '-' || t == '*' || t == '/');
    if (!hasOperator && tokens.length < 2) return null;

    try {
      final parser = _ExprParser(tokens);
      final result = parser.parseExpression();
      if (!parser.isAtEnd || result.isNaN || result.isInfinite) {
        return null;
      }
      return MathEvalResult(
        value: result,
        formatted: formatValue(result),
      );
    } catch (_) {
      return null;
    }
  }

  static List<String> _tokenize(String input) {
    // Strip alphanumeric words that aren't numbers+units (e.g. "5600G", "RAM", "Main")
    final cleaned = input.replaceAll(RegExp(r'\b[a-zA-ZÀ-ỹ_]+\b'), ' ');
    // Also strip tokens like 5600G (digits immediately followed by non-unit letters)
    final cleaned2 = cleaned.replaceAll(RegExp(r'\b\d+[a-zA-Z]+\b(?<!k|tr|m)', caseSensitive: false), ' ');

    final matches = _tokenRegex.allMatches(cleaned2);
    return matches.map((m) => m.group(0)!.replaceAll(' ', '')).toList();
  }

  static String formatValue(double value) {
    if (value.abs() >= 1000000) {
      final tr = value / 1000000;
      return '${_trimTrailingZeros(tr)}tr';
    }
    if (value.abs() >= 1000 && value % 100 == 0) {
      final k = value / 1000;
      return '${_trimTrailingZeros(k)}k';
    }
    return _trimTrailingZeros(value);
  }

  static String _trimTrailingZeros(double v) {
    if (v == v.roundToDouble()) {
      return v.toInt().toString();
    }
    return v.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
}

class _ExprParser {
  final List<String> tokens;
  int _pos = 0;

  _ExprParser(this.tokens);

  bool get isAtEnd => _pos >= tokens.length;

  double parseExpression() {
    var left = parseTerm();
    while (!isAtEnd && (tokens[_pos] == '+' || tokens[_pos] == '-')) {
      final op = tokens[_pos++];
      final right = parseTerm();
      left = op == '+' ? left + right : left - right;
    }
    return left;
  }

  double parseTerm() {
    var left = parseFactor();
    while (!isAtEnd && (tokens[_pos] == '*' || tokens[_pos] == '/')) {
      final op = tokens[_pos++];
      final right = parseFactor();
      if (op == '/') {
        if (right == 0) throw StateError('Division by zero');
        left = left / right;
      } else {
        left = left * right;
      }
    }
    return left;
  }

  double parseFactor() {
    if (isAtEnd) throw StateError('Unexpected end of expression');
    final token = tokens[_pos];
    if (token == '(') {
      _pos++;
      final val = parseExpression();
      if (isAtEnd || tokens[_pos] != ')') {
        throw StateError('Missing closing parenthesis');
      }
      _pos++;
      return val;
    }
    if (token == '-') {
      _pos++;
      return -parseFactor();
    }
    _pos++;
    return _parseNumberWithUnit(token);
  }

  double _parseNumberWithUnit(String token) {
    final lower = token.toLowerCase().replaceAll(',', '.');
    if (lower.endsWith('tr')) {
      return double.parse(lower.substring(0, lower.length - 2)) * 1000000;
    }
    if (lower.endsWith('m')) {
      return double.parse(lower.substring(0, lower.length - 1)) * 1000000;
    }
    if (lower.endsWith('k')) {
      return double.parse(lower.substring(0, lower.length - 1)) * 1000;
    }
    return double.parse(lower);
  }
}
