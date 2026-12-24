import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/speech_service.dart';
import 'package:note/services/vosk_ffi_bridge.dart';

void main() {
  test(
    'VoskFfiBridge loads bundled libvosk.so and Vietnamese model offline',
    () {
      expect(VoskFfiBridge.isLibraryAvailable, isTrue);
      final modelDir = SpeechService.findVoskModelDir();
      expect(modelDir, isNotNull);

      final bridge = VoskFfiBridge();
      final started = bridge.startSession(modelDir: modelDir!, sampleRate: 16000);
      expect(started, isTrue);

      // Feed 0.25s of silent 16kHz mono S16_LE PCM
      final silence = List<int>.filled(8000, 0);
      final chunkRes = bridge.acceptPcmChunk(silence);
      expect(chunkRes.committed, isA<String>());
      expect(chunkRes.partial, isA<String>());

      final finalText = bridge.finishSession();
      expect(finalText, isA<String>());
      bridge.disposeModel();
    },
    skip: !Platform.isLinux ? 'Linux-only bundled libvosk.so' : false,
  );

  test(
    'SpeechService detects bundled offline Linux backend',
    () async {
      final backend = await SpeechService.detectLinuxBackend();
      expect(backend, anyOf('ffi-sherpa', 'ffi-vosk'));
    },
    skip: !Platform.isLinux ? 'Linux-only backend detection' : false,
  );
}
