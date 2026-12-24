import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/sherpa_ffi_bridge.dart';
import 'package:note/services/speech_service.dart';

void main() {
  test('SherpaFfiBridge loads bundled Zipformer-vi-30M-int8 model offline', () {
    expect(SherpaFfiBridge.isReady, isTrue);
    final bridge = SherpaFfiBridge();
    expect(bridge.ensureLoaded(numThreads: 2), isTrue);

    // 0.5s of silent 16kHz mono S16_LE PCM
    final silence = Uint8List(16000);
    final text = bridge.decodeS16Pcm(silence, sampleRate: 16000);
    expect(text, isA<String>());
    bridge.dispose();
  });

  test('SpeechService detects ffi-sherpa as primary Linux backend', () async {
    final backend = await SpeechService.detectLinuxBackend();
    expect(backend, 'ffi-sherpa');
  });
}
