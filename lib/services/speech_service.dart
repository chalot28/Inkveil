import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:speech_to_text/speech_to_text.dart';
import 'vosk_ffi_bridge.dart';

/// Pure Speech-to-Text service (NO cloud LLM calls / NO Groq/Gemini tokens).
/// - Android / iOS / macOS / Windows / Web: uses native OS `speech_to_text`.
/// - Linux Desktop: streams 16kHz mono PCM directly from `arecord` into the
///   bundled `libvosk.so` via `dart:ffi` for 100% offline, zero-dependency,
///   real-time Vietnamese dictation (falls back to python3-vosk / whisper-cli).
class SpeechService {
  static const String defaultLocaleId = 'vi_VN';

  final SpeechToText _speech = SpeechToText();
  bool _initialized = false;

  // Linux local recording / streaming state
  final VoskFfiBridge _voskFfi = VoskFfiBridge();
  Process? _linuxRecordProc;
  StreamSubscription<List<int>>? _linuxPcmSub;
  String? _linuxTempWavPath;
  bool _isLinuxListening = false;
  bool _isLinuxFfiActive = false;
  final List<String> _ffiCommittedSegments = [];
  String _ffiLastPartial = '';
  void Function(String recognizedWords, bool isFinal)? _ffiOnResult;

  static bool get isLinuxDesktop => !kIsWeb && Platform.isLinux;

  static bool get isSupportedPlatform =>
      kIsWeb ||
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows ||
      Platform.isLinux;

  bool get isListening => isLinuxDesktop ? _isLinuxListening : _speech.isListening;

  Future<bool> initialize() async {
    if (isLinuxDesktop) return true;
    if (!isSupportedPlatform) return false;
    if (_initialized) return true;
    try {
      _initialized = await _speech.initialize();
      return _initialized;
    } catch (_) {
      return false;
    }
  }

  /// Checks whether a local offline STT backend is available on Linux.
  /// Prefers the bundled native `libvosk.so` (zero external dependencies).
  static Future<String?> detectLinuxBackend() async {
    if (!isLinuxDesktop) return null;
    if (VoskFfiBridge.isLibraryAvailable && findVoskModelDir() != null) {
      return 'ffi-vosk';
    }
    for (final bin in ['whisper-cli', 'whisper', 'vosk-transcriber']) {
      try {
        final res = await Process.run('which', [bin]);
        if (res.exitCode == 0 && res.stdout.toString().trim().isNotEmpty) {
          return bin;
        }
      } catch (_) {}
    }
    try {
      final pyRes = await Process.run('python3', ['-c', 'import vosk']);
      if (pyRes.exitCode == 0) return 'python3-vosk';
    } catch (_) {}
    return null;
  }

  /// Finds the bundled or locally installed Vietnamese Vosk model directory on Linux.
  static String? findVoskModelDir() {
    final execDir = p.dirname(Platform.resolvedExecutable);
    final cwd = Directory.current.path;
    final home = Platform.environment['HOME'] ?? '';
    final candidates = [
      // 1. Bundled inside built Linux Flutter bundle
      p.join(execDir, 'data', 'flutter_assets', 'assets', 'models', 'vosk-model-small-vn'),
      // 2. Bundled directly inside source tree (dev / flutter run)
      p.join(cwd, 'assets', 'models', 'vosk-model-small-vn'),
      p.join(cwd, 'note_app', 'assets', 'models', 'vosk-model-small-vn'),
      // 3. Fallback user data directories
      p.join(home, '.local', 'share', 'inkveil', 'vosk-model-small-vn'),
      p.join(home, '.local', 'share', 'vosk-model-small-vn'),
      p.join(home, 'vosk-model-small-vn'),
    ];
    for (final dir in candidates) {
      if (Directory(dir).existsSync()) return dir;
    }
    return null;
  }

  /// Starts listening / recording.
  /// Returns a user-facing error message if unavailable, or null when started cleanly.
  Future<String?> startListening({
    String localeId = defaultLocaleId,
    required void Function(String recognizedWords, bool isFinal) onResult,
  }) async {
    if (isLinuxDesktop) {
      return _startLinuxRecording(onResult: onResult);
    }

    if (!isSupportedPlatform) {
      return 'Thiết bị chưa hỗ trợ nhận diện giọng nói.';
    }

    final ok = await initialize();
    if (!ok) {
      return 'Không thể truy cập micro hoặc dịch vụ giọng nói trên thiết bị.';
    }

    await _speech.listen(
      listenOptions: SpeechListenOptions(
        localeId: localeId,
        listenMode: ListenMode.dictation,
      ),
      onResult: (result) {
        onResult(result.recognizedWords, result.finalResult);
      },
    );
    return null;
  }

  Future<String?> _startLinuxRecording({
    required void Function(String recognizedWords, bool isFinal) onResult,
  }) async {
    final backend = await detectLinuxBackend();
    if (backend == null) {
      return 'Không tìm thấy engine STT offline (libvosk.so hoặc model tiếng Việt).';
    }

    // 1. Primary path: 100% bundled native libvosk.so + live PCM streaming
    if (backend == 'ffi-vosk') {
      final modelDir = findVoskModelDir();
      if (modelDir == null || !_voskFfi.startSession(modelDir: modelDir)) {
        return 'Không khởi tạo được model giọng nói tiếng Việt.';
      }
      try {
        _ffiCommittedSegments.clear();
        _ffiLastPartial = '';
        _ffiOnResult = onResult;
        _isLinuxFfiActive = true;
        _isLinuxListening = true;

        _linuxRecordProc = await Process.start('arecord', [
          '-q',
          '--buffer-time=100000',
          '--period-time=25000',
          '-t',
          'raw',
          '-f',
          'S16_LE',
          '-r',
          '16000',
          '-c',
          '1',
          '-',
        ]);

        _linuxPcmSub = _linuxRecordProc!.stdout.listen(
          (chunk) {
            if (!_isLinuxFfiActive || chunk.isEmpty) return;
            final res = _voskFfi.acceptPcmChunk(chunk);
            if (res.committed.isNotEmpty) {
              _ffiCommittedSegments.add(res.committed);
              _ffiLastPartial = '';
              final full = _ffiCommittedSegments.join(' ').trim();
              _ffiOnResult?.call(full, false);
            } else if (res.partial.isNotEmpty && res.partial != _ffiLastPartial) {
              _ffiLastPartial = res.partial;
              final combined = [..._ffiCommittedSegments, res.partial]
                  .where((s) => s.isNotEmpty)
                  .join(' ')
                  .trim();
              _ffiOnResult?.call(combined, false);
            }
          },
          onError: (_) {},
        );
        return null;
      } catch (e) {
        _voskFfi.cancelSession();
        _isLinuxFfiActive = false;
        _isLinuxListening = false;
        _ffiOnResult = null;
        return 'Không khởi động được micro (arecord): $e';
      }
    }

    // 2. Fallback path: external CLI / Python Vosk
    try {
      final wavPath = p.join(
        Directory.systemTemp.path,
        'inkveil_stt_${DateTime.now().millisecondsSinceEpoch}.wav',
      );
      _linuxTempWavPath = wavPath;
      _linuxRecordProc = await Process.start('arecord', [
        '-q',
        '-f',
        'S16_LE',
        '-r',
        '16000',
        '-c',
        '1',
        wavPath,
      ]);
      _isLinuxListening = true;
      return null;
    } catch (e) {
      _isLinuxListening = false;
      return 'Không khởi động được micro (arecord): $e';
    }
  }

  /// Stops recording. On Linux, runs the local offline STT engine and returns the transcript
  /// (and always deletes the temporary WAV file).
  Future<String?> stopListening() async {
    if (isLinuxDesktop) {
      return _stopAndTranscribeLinux();
    }
    if (!isSupportedPlatform) return null;
    if (_speech.isListening) {
      await _speech.stop();
    }
    return null;
  }

  Future<String?> _stopAndTranscribeLinux() async {
    if (_isLinuxFfiActive) {
      _isLinuxFfiActive = false;
      _isLinuxListening = false;
      final proc = _linuxRecordProc;
      final sub = _linuxPcmSub;
      _linuxRecordProc = null;
      _linuxPcmSub = null;

      await sub?.cancel();
      if (proc != null) {
        proc.kill(ProcessSignal.sigterm);
        await proc.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        );
      }

      final tail = _voskFfi.finishSession();
      if (tail.isNotEmpty) {
        _ffiCommittedSegments.add(tail);
      }
      final finalText = _ffiCommittedSegments.join(' ').trim();
      final cb = _ffiOnResult;
      _ffiOnResult = null;
      _ffiCommittedSegments.clear();
      _ffiLastPartial = '';
      // Notify live listener so UI finalizes the exact cursor range cleanly
      if (cb != null && finalText.isNotEmpty) {
        cb(finalText, true);
      }
      return finalText.isNotEmpty ? finalText : null;
    }

    final proc = _linuxRecordProc;
    final wavPath = _linuxTempWavPath;
    _linuxRecordProc = null;
    _linuxTempWavPath = null;
    _isLinuxListening = false;

    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
      await proc.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
    }

    if (wavPath == null || !File(wavPath).existsSync()) return null;

    try {
      final backend = await detectLinuxBackend();
      if (backend == 'python3-vosk') {
        final modelDir = findVoskModelDir();
        if (modelDir == null) return null;
        final script = '''
import json, sys, wave
from vosk import Model, KaldiRecognizer
wf = wave.open(sys.argv[1], "rb")
model = Model(sys.argv[2])
rec = KaldiRecognizer(model, wf.getframerate())
while True:
    data = wf.readframes(4000)
    if len(data) == 0:
        break
    rec.AcceptWaveform(data)
print(json.loads(rec.FinalResult()).get("text", "").strip())
''';
        final res = await Process.run('python3', ['-c', script, wavPath, modelDir]);
        if (res.exitCode == 0) {
          return res.stdout.toString().trim();
        }
      } else if (backend == 'whisper') {
        final res = await Process.run('whisper', [
          wavPath,
          '--language',
          'Vietnamese',
          '--model',
          'tiny',
          '--output_format',
          'txt',
          '--output_dir',
          Directory.systemTemp.path,
        ]);
        if (res.exitCode == 0) {
          final txtPath = '${wavPath.substring(0, wavPath.length - 4)}.txt';
          final txtFile = File(txtPath);
          if (txtFile.existsSync()) {
            final text = (await txtFile.readAsString()).trim();
            try {
              await txtFile.delete();
            } catch (_) {}
            return text;
          }
        }
      } else if (backend == 'vosk-transcriber') {
        final modelDir = findVoskModelDir();
        final args = modelDir != null ? ['-m', modelDir, '-i', wavPath] : ['-i', wavPath];
        final res = await Process.run('vosk-transcriber', args);
        if (res.exitCode == 0) return res.stdout.toString().trim();
      }
      return null;
    } finally {
      try {
        await File(wavPath).delete();
      } catch (_) {}
    }
  }

  Future<void> cancel() async {
    if (isLinuxDesktop) {
      if (_isLinuxFfiActive) {
        _isLinuxFfiActive = false;
        _voskFfi.cancelSession();
        await _linuxPcmSub?.cancel();
        _linuxPcmSub = null;
        _ffiOnResult = null;
        _ffiCommittedSegments.clear();
        _ffiLastPartial = '';
      }
      final proc = _linuxRecordProc;
      final wavPath = _linuxTempWavPath;
      _linuxRecordProc = null;
      _linuxTempWavPath = null;
      _isLinuxListening = false;
      proc?.kill(ProcessSignal.sigterm);
      if (wavPath != null) {
        try {
          await File(wavPath).delete();
        } catch (_) {}
      }
      return;
    }
    if (!isSupportedPlatform) return;
    if (_speech.isListening) {
      await _speech.cancel();
    }
  }
}
