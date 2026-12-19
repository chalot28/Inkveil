import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart';

/// Platform-agnostic stroke point storing (x, y, timestampMs) for ML Kit Digital Ink.
class HandwritingPoint {
  final double x;
  final double y;
  final int t;

  const HandwritingPoint({required this.x, required this.y, required this.t});
}

class HandwritingRecognitionResult {
  final bool isSupported;
  final String text;
  final List<String> candidates;
  final String? error;

  const HandwritingRecognitionResult({
    this.isSupported = true,
    this.text = '',
    this.candidates = const [],
    this.error,
  });
}

/// Offline handwriting recognition service powered by Google ML Kit Digital Ink Recognition.
/// Works natively on Android and iOS (supports Vietnamese `vi` offline after one-time model download).
class HandwritingRecognitionService {
  static const String defaultLanguageCode = 'vi';

  final String languageCode;
  DigitalInkRecognizer? _recognizer;
  final DigitalInkRecognizerModelManager _modelManager;

  HandwritingRecognitionService({
    this.languageCode = defaultLanguageCode,
    DigitalInkRecognizerModelManager? modelManager,
  }) : _modelManager = modelManager ?? DigitalInkRecognizerModelManager();

  static bool get isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Builds an ML Kit [Ink] object from raw recorded stroke lists.
  static Ink buildInk(List<List<HandwritingPoint>> strokes) {
    final ink = Ink();
    for (final rawStroke in strokes) {
      if (rawStroke.isEmpty) continue;
      final stroke = Stroke();
      for (final p in rawStroke) {
        stroke.points.add(StrokePoint(x: p.x, y: p.y, t: p.t));
      }
      ink.strokes.add(stroke);
    }
    return ink;
  }

  /// Ensures the offline language model is downloaded locally before recognizing.
  Future<bool> ensureModelDownloaded() async {
    if (!isSupportedPlatform) return false;
    final downloaded = await _modelManager.isModelDownloaded(languageCode);
    if (downloaded) return true;
    return await _modelManager.downloadModel(languageCode);
  }

  /// Recognizes handwritten strokes offline on Android/iOS.
  Future<HandwritingRecognitionResult> recognizeStrokes(
    List<List<HandwritingPoint>> strokes,
  ) async {
    if (!isSupportedPlatform) {
      return const HandwritingRecognitionResult(
        isSupported: false,
        error: 'Nhận diện chữ viết tay ML Kit hiện chỉ hỗ trợ Android / iOS.',
      );
    }

    final ink = buildInk(strokes);
    if (ink.strokes.isEmpty) {
      return const HandwritingRecognitionResult(text: '');
    }

    try {
      final ready = await ensureModelDownloaded();
      if (!ready) {
        return HandwritingRecognitionResult(
          error: 'Không tải được gói nhận diện chữ viết tay ($languageCode). Vui lòng kiểm tra mạng lần đầu.',
        );
      }

      _recognizer ??= DigitalInkRecognizer(languageCode: languageCode);
      final rawCandidates = await _recognizer!.recognize(ink);
      final texts = rawCandidates
          .map((c) => c.text.trim())
          .where((t) => t.isNotEmpty)
          .toList();

      return HandwritingRecognitionResult(
        text: texts.isNotEmpty ? texts.first : '',
        candidates: texts.take(5).toList(),
      );
    } catch (e) {
      return HandwritingRecognitionResult(error: 'Lỗi nhận diện chữ viết tay: $e');
    }
  }

  Future<void> dispose() async {
    await _recognizer?.close();
    _recognizer = null;
  }
}
