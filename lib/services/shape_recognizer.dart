import 'dart:math' as math;
import 'dart:ui';

enum RecognizedShapeType { freehand, line, circle, oval, rectangle, triangle }

class RecognizedShape {
  final RecognizedShapeType type;
  final List<Offset> snappedPoints;
  final Offset? center;
  final double? radius;
  final Rect? rect;

  const RecognizedShape({
    required this.type,
    this.snappedPoints = const [],
    this.center,
    this.radius,
    this.rect,
  });
}

/// Ultra-lightweight geometric shape recognizer inspired by Apple Notes "Draw & Hold".
/// Uses path-length ratios, normalized ellipse fitting, and Ramer-Douglas-Peucker (RDP).
class ShapeRecognizer {
  static RecognizedShape recognize(List<Offset> points) {
    if (points.length < 5) {
      return const RecognizedShape(type: RecognizedShapeType.freehand);
    }

    final totalLength = _pathLength(points);
    if (totalLength < 25) {
      return const RecognizedShape(type: RecognizedShapeType.freehand);
    }

    final start = points.first;
    final end = points.last;
    final chordLength = (end - start).distance;

    // 1. Straight Line check
    if (chordLength > 20 && (totalLength / chordLength) < 1.12) {
      return RecognizedShape(
        type: RecognizedShapeType.line,
        snappedPoints: [start, end],
      );
    }

    final bounds = _boundingBox(points);
    final boundsDiag = math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height);

    // 2. Closed loop check: gap must be small relative to BOTH bounding diagonal and path length
    // (rejects open sine-wave squiggles while allowing natural mouse-drawn circle/oval gaps)
    final gap = (end - start).distance;
    final isClosed = gap < math.max(40.0, totalLength * 0.25) &&
        (boundsDiag == 0 || gap < boundsDiag * 0.55);
    if (!isClosed) {
      return const RecognizedShape(type: RecognizedShapeType.freehand);
    }
    final minDim = math.min(bounds.width, bounds.height);
    final maxDim = math.max(bounds.width, bounds.height);
    if (minDim < 18) {
      return const RecognizedShape(type: RecognizedShapeType.freehand);
    }

    // 3. Circle / Oval check via normalized ellipse fit: ((x-cx)/rx)^2 + ((y-cy)/ry)^2 ≈ 1
    // Checked BEFORE rectangle because an oval/circle with a small gap can simplify to 4 RDP points.
    final cx = bounds.center.dx;
    final cy = bounds.center.dy;
    final rx = bounds.width / 2;
    final ry = bounds.height / 2;
    double? ellipseMeanErr;
    if (rx > 8 && ry > 8) {
      var errSum = 0.0;
      for (final p in points) {
        final nx = (p.dx - cx) / rx;
        final ny = (p.dy - cy) / ry;
        final d = math.sqrt(nx * nx + ny * ny);
        errSum += (d - 1.0).abs();
      }
      ellipseMeanErr = errSum / points.length;
    }

    if (ellipseMeanErr != null && ellipseMeanErr < 0.18 && !_hasSharpRectCorners(points, bounds)) {
      final aspect = maxDim / minDim;
      if (aspect < 1.25) {
        final r = (rx + ry) / 2;
        return RecognizedShape(
          type: RecognizedShapeType.circle,
          center: Offset(cx, cy),
          radius: r,
          rect: Rect.fromCircle(center: Offset(cx, cy), radius: r),
        );
      }
      return RecognizedShape(
        type: RecognizedShapeType.oval,
        center: Offset(cx, cy),
        rect: bounds,
      );
    }

    // 4. Polygon corner detection using Ramer-Douglas-Peucker
    final simplified = _rdpSimplify(points, math.max(8.0, totalLength * 0.055));
    final corners = List<Offset>.from(simplified);
    if (corners.length > 2 &&
        (corners.last - corners.first).distance < math.max(24.0, totalLength * 0.14)) {
      corners.removeLast();
    }

    if (corners.length == 3) {
      return RecognizedShape(
        type: RecognizedShapeType.triangle,
        snappedPoints: [...corners, corners.first],
      );
    }

    if (corners.length == 4 && _looksLikeAxisAlignedRect(points, bounds)) {
      return RecognizedShape(
        type: RecognizedShapeType.rectangle,
        rect: bounds,
        snappedPoints: [
          bounds.topLeft,
          bounds.topRight,
          bounds.bottomRight,
          bounds.bottomLeft,
          bounds.topLeft,
        ],
      );
    }

    // 5. Fallback loose circle/oval check for rougher mouse-drawn loops
    if (ellipseMeanErr != null && ellipseMeanErr < 0.25) {
      final aspect = maxDim / minDim;
      if (aspect < 1.25) {
        final r = (rx + ry) / 2;
        return RecognizedShape(
          type: RecognizedShapeType.circle,
          center: Offset(cx, cy),
          radius: r,
          rect: Rect.fromCircle(center: Offset(cx, cy), radius: r),
        );
      }
      return RecognizedShape(
        type: RecognizedShapeType.oval,
        center: Offset(cx, cy),
        rect: bounds,
      );
    }

    return const RecognizedShape(type: RecognizedShapeType.freehand);
  }

  /// Returns true if points visit near the actual corners of [bounds] (rectangles do, ovals don't).
  static bool _hasSharpRectCorners(List<Offset> pts, Rect bounds) {
    final tolX = math.max(14.0, bounds.width * 0.18);
    final tolY = math.max(14.0, bounds.height * 0.18);
    final corners = [bounds.topLeft, bounds.topRight, bounds.bottomRight, bounds.bottomLeft];
    var hitCorners = 0;
    for (final c in corners) {
      if (pts.any((p) => (p.dx - c.dx).abs() < tolX && (p.dy - c.dy).abs() < tolY)) {
        hitCorners++;
      }
    }
    return hitCorners >= 3;
  }

  /// Checks whether points generally hug the edges of [bounds] (true for hand-drawn rectangles).
  static bool _looksLikeAxisAlignedRect(List<Offset> pts, Rect bounds) {
    final tolX = math.max(12.0, bounds.width * 0.18);
    final tolY = math.max(12.0, bounds.height * 0.18);
    var onEdge = 0;
    for (final p in pts) {
      final nearVertical = (p.dx - bounds.left).abs() < tolX || (p.dx - bounds.right).abs() < tolX;
      final nearHorizontal = (p.dy - bounds.top).abs() < tolY || (p.dy - bounds.bottom).abs() < tolY;
      if (nearVertical || nearHorizontal) onEdge++;
    }
    return (onEdge / pts.length) > 0.72;
  }

  static double _pathLength(List<Offset> pts) {
    var len = 0.0;
    for (var i = 1; i < pts.length; i++) {
      len += (pts[i] - pts[i - 1]).distance;
    }
    return len;
  }

  static Rect _boundingBox(List<Offset> pts) {
    var minX = pts.first.dx, maxX = pts.first.dx;
    var minY = pts.first.dy, maxY = pts.first.dy;
    for (final p in pts) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Ramer-Douglas-Peucker polyline simplification.
  static List<Offset> _rdpSimplify(List<Offset> pts, double epsilon) {
    if (pts.length < 3) return pts;

    var maxDist = 0.0;
    var index = 0;
    final start = pts.first;
    final end = pts.last;

    for (var i = 1; i < pts.length - 1; i++) {
      final d = _perpendicularDistance(pts[i], start, end);
      if (d > maxDist) {
        index = i;
        maxDist = d;
      }
    }

    if (maxDist > epsilon) {
      final left = _rdpSimplify(pts.sublist(0, index + 1), epsilon);
      final right = _rdpSimplify(pts.sublist(index), epsilon);
      return [...left.sublist(0, left.length - 1), ...right];
    }
    return [start, end];
  }

  static double _perpendicularDistance(Offset p, Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final magSq = dx * dx + dy * dy;
    if (magSq == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / magSq).clamp(0.0, 1.0);
    final proj = Offset(a.dx + t * dx, a.dy + t * dy);
    return (p - proj).distance;
  }
}
