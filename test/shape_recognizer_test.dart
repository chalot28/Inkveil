import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/shape_recognizer.dart';

void main() {
  group('ShapeRecognizer (Lightweight Apple Notes style) Tests', () {
    test('Recognizes slightly jittery straight line', () {
      final pts = <Offset>[];
      for (var i = 0; i <= 20; i++) {
        final t = i / 20.0;
        final jitter = (i % 2 == 0 ? 1.5 : -1.5);
        pts.add(Offset(20 + t * 200, 100 + jitter));
      }
      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.line));
      expect(res.snappedPoints.length, equals(2));
    });

    test('Recognizes rough hand-drawn circle', () {
      final pts = <Offset>[];
      const cx = 150.0, cy = 150.0, r = 60.0;
      for (var i = 0; i <= 40; i++) {
        final a = (i / 40.0) * math.pi * 2;
        final wobble = (i % 3 == 0 ? 2.5 : -2.0);
        pts.add(Offset(cx + (r + wobble) * math.cos(a), cy + (r + wobble) * math.sin(a)));
      }
      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.circle));
      expect(res.center, isNotNull);
      expect(res.radius, isNotNull);
      expect(res.radius!, closeTo(60, 8));
    });

    test('Recognizes hand-drawn rectangle', () {
      final pts = <Offset>[];
      void addEdge(Offset a, Offset b, int steps) {
        for (var i = 0; i < steps; i++) {
          final t = i / steps;
          pts.add(Offset.lerp(a, b, t)!);
        }
      }
      addEdge(const Offset(50, 50), const Offset(250, 52), 10);
      addEdge(const Offset(250, 52), const Offset(248, 170), 10);
      addEdge(const Offset(248, 170), const Offset(52, 168), 10);
      addEdge(const Offset(52, 168), const Offset(50, 50), 10);
      pts.add(const Offset(50, 50));

      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.rectangle));
      expect(res.rect, isNotNull);
    });

    test('Recognizes hand-drawn triangle', () {
      final pts = <Offset>[];
      void addEdge(Offset a, Offset b, int steps) {
        for (var i = 0; i < steps; i++) {
          pts.add(Offset.lerp(a, b, i / steps)!);
        }
      }
      addEdge(const Offset(100, 40), const Offset(200, 200), 12);
      addEdge(const Offset(200, 200), const Offset(20, 200), 12);
      addEdge(const Offset(20, 200), const Offset(100, 40), 12);
      pts.add(const Offset(100, 40));

      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.triangle));
    });

    test('Recognizes hand-drawn oval (ellipse) even with slight gap', () {
      final pts = <Offset>[];
      const cx = 160.0, cy = 140.0, rx = 95.0, ry = 50.0;
      for (var i = 0; i <= 34; i++) {
        final a = (i / 40.0) * math.pi * 2;
        final wobble = (i % 3 == 0 ? 3.5 : -2.5);
        pts.add(Offset(cx + (rx + wobble) * math.cos(a), cy + (ry + wobble) * math.sin(a)));
      }
      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.oval));
      expect(res.rect, isNotNull);
    });

    test('Preserves open squiggle/handwriting as freehand', () {
      final pts = <Offset>[];
      for (var i = 0; i <= 40; i++) {
        final x = 10.0 + i * 6;
        final y = 100.0 + 40 * math.sin(i * 0.6);
        pts.add(Offset(x, y));
      }
      final res = ShapeRecognizer.recognize(pts);
      expect(res.type, equals(RecognizedShapeType.freehand));
    });
  });
}
