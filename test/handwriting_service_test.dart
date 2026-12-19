import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/handwriting_recognition_service.dart';

void main() {
  group('HandwritingRecognitionService Tests', () {
    test('buildInk accurately maps HandwritingPoint lists into ML Kit Ink strokes', () {
      final strokes = [
        [
          const HandwritingPoint(x: 10, y: 20, t: 1000),
          const HandwritingPoint(x: 15, y: 25, t: 1016),
        ],
        <HandwritingPoint>[], // Empty stroke must be skipped
        [
          const HandwritingPoint(x: 40, y: 50, t: 1200),
        ],
      ];

      final ink = HandwritingRecognitionService.buildInk(strokes);
      expect(ink.strokes.length, equals(2));
      expect(ink.strokes[0].points.length, equals(2));
      expect(ink.strokes[0].points[0].x, equals(10));
      expect(ink.strokes[0].points[0].t, equals(1000));
      expect(ink.strokes[1].points.length, equals(1));
    });

    test('Reports unsupported platform gracefully on desktop VM instead of crashing', () async {
      final service = HandwritingRecognitionService();
      final res = await service.recognizeStrokes([
        [const HandwritingPoint(x: 1, y: 2, t: 3)],
      ]);
      expect(res.isSupported, isFalse);
      expect(res.error, isNotNull);
    });
  });
}
