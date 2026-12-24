import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/speech_service.dart';

void main() {
  group('SpeechService Tests', () {
    test('Locates bundled vosk-model-small-vn directory inside source tree', () {
      final modelDir = SpeechService.findVoskModelDir();
      expect(modelDir, isNotNull);
      expect(modelDir, contains('vosk-model-small-vn'));
    });

    test(
      'Supports Linux desktop locally and reports clear setup error when engine is missing',
      () async {
        expect(SpeechService.isLinuxDesktop, isTrue);
        expect(SpeechService.isSupportedPlatform, isTrue);

        final service = SpeechService();
        final err = await service.startListening(onResult: (_, _) {});
        // On CI/dev machine without vosk/whisper installed, returns helpful install message without crashing
        if (err != null) {
          expect(err, anyOf(contains('STT offline'), contains('arecord')));
          expect(service.isListening, isFalse);
        } else {
          await service.cancel();
        }
      },
      skip: !Platform.isLinux ? 'Linux-only desktop speech backend check' : false,
    );
  });
}
