import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:speech_to_text/speech_to_text.dart';
import 'sherpa_ffi_bridge.dart';
import 'vosk_ffi_bridge.dart';

/// Top-level entrypoint for the background sherpa-onnx Zipformer isolate.
/// Decodes full utterance PCM buffers (~29x faster than real-time on CPU)
/// completely off the Flutter UI thread.
void _sherpaWorkerIsolate(SendPort mainSendPort) {
  final workerPort = ReceivePort();
  mainSendPort.send(workerPort.sendPort);

  final bridge = SherpaFfiBridge();
  bool loaded = false;

  workerPort.listen((message) {
    if (message is! Map) return;
    final cmd = message['cmd'];
    if (cmd == 'load') {
      final modelDir = message['modelDir'] as String;
      loaded = bridge.ensureLoaded(modelDir: modelDir, numThreads: 2);
      mainSendPort.send({'type': 'loaded', 'ok': loaded});
    } else if (cmd == 'decode' && loaded) {
      final id = message['id'] as int;
      final bytes = message['bytes'] as Uint8List;
      final isFinal = message['isFinal'] == true;
      final text = bridge.decodeS16Pcm(bytes, sampleRate: 16000);
      mainSendPort.send({
        'type': 'decoded',
        'id': id,
        'text': text,
        'isFinal': isFinal,
      });
    } else if (cmd == 'dispose') {
      bridge.dispose();
      workerPort.close();
    }
  });
}

/// Top-level entrypoint for the background Vosk decoding isolate.
/// Keeps Kaldi acoustic decoding completely off the Flutter UI thread.
void _voskWorkerIsolate(SendPort mainSendPort) {
  final workerPort = ReceivePort();
  mainSendPort.send(workerPort.sendPort);

  final bridge = VoskFfiBridge();
  bool started = false;

  workerPort.listen((message) {
    if (message is Map) {
      final cmd = message['cmd'];
      if (cmd == 'start') {
        final modelDir = message['modelDir'] as String;
        final sampleRate = (message['sampleRate'] as num?)?.toDouble() ?? 16000.0;
        started = bridge.startSession(modelDir: modelDir, sampleRate: sampleRate);
        mainSendPort.send({'type': 'started', 'ok': started});
      } else if (cmd == 'chunk' && started) {
        final bytes = message['bytes'] as Uint8List;
        final res = bridge.acceptPcmChunk(bytes);
        if (res.hasUpdate) {
          mainSendPort.send({
            'type': 'result',
            'committed': res.committed,
            'partial': res.partial,
          });
        }
      } else if (cmd == 'finish') {
        final tail = started ? bridge.finishSession() : '';
        started = false;
        mainSendPort.send({'type': 'finished', 'tail': tail});
      } else if (cmd == 'cancel') {
        if (started) {
          bridge.cancelSession();
          started = false;
        }
        mainSendPort.send({'type': 'cancelled'});
      } else if (cmd == 'dispose') {
        bridge.disposeModel();
        workerPort.close();
      }
    }
  });
}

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
  Process? _linuxRecordProc;
  StreamSubscription<List<int>>? _linuxPcmSub;
  StreamSubscription<List<int>>? _linuxStderrSub;
  String? _linuxTempWavPath;
  bool _isLinuxListening = false;
  bool _isLinuxFfiActive = false;
  final List<String> _ffiCommittedSegments = [];
  String _ffiLastPartial = '';
  int? _pendingOddByte;
  void Function(String recognizedWords, bool isFinal)? _ffiOnResult;

  // Dedicated background isolate for sherpa-onnx Zipformer decoding
  Isolate? _sherpaIsolate;
  SendPort? _sherpaSendPort;
  Completer<bool>? _sherpaLoadCompleter;
  final Map<int, Completer<String>> _sherpaDecodeCompleters = {};
  int _sherpaNextId = 1;
  bool _isLinuxSherpaActive = false;
  final BytesBuilder _sherpaBuffer = BytesBuilder(copy: false);
  Timer? _sherpaPreviewTimer;
  bool _sherpaPreviewBusy = false;
  int _sherpaSilentMs = 0;
  bool _sherpaHasSpeech = false;

  static double _computeRmsS16(List<int> bytes) {
    final samples = bytes.length >> 1;
    if (samples <= 0) return 0.0;
    var sumSq = 0.0;
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      var s = bytes[i] | (bytes[i + 1] << 8);
      if (s >= 0x8000) s -= 0x10000;
      sumSq += s * s;
    }
    return sumSq / samples;
  }

  Future<bool> _ensureSherpaIsolate(String modelDir) async {
    if (_sherpaIsolate == null || _sherpaSendPort == null) {
      final recvPort = ReceivePort();
      final ready = Completer<SendPort>();
      recvPort.listen((msg) {
        if (msg is SendPort) {
          if (!ready.isCompleted) ready.complete(msg);
          return;
        }
        if (msg is! Map) return;
        final type = msg['type'];
        if (type == 'loaded') {
          if (_sherpaLoadCompleter != null &&
              !_sherpaLoadCompleter!.isCompleted) {
            _sherpaLoadCompleter!.complete(msg['ok'] == true);
          }
        } else if (type == 'decoded') {
          final id = msg['id'] as int?;
          final text = (msg['text'] as String?) ?? '';
          if (id != null) {
            final c = _sherpaDecodeCompleters.remove(id);
            if (c != null && !c.isCompleted) c.complete(text);
          }
        }
      });
      try {
        _sherpaIsolate = await Isolate.spawn(
          _sherpaWorkerIsolate,
          recvPort.sendPort,
          debugName: 'inkveil-sherpa-worker',
        );
        _sherpaSendPort = await ready.future.timeout(
          const Duration(seconds: 5),
        );
      } catch (_) {
        recvPort.close();
        _sherpaIsolate?.kill(priority: Isolate.immediate);
        _sherpaIsolate = null;
        _sherpaSendPort = null;
        return false;
      }
    }

    _sherpaLoadCompleter = Completer<bool>();
    _sherpaSendPort!.send({'cmd': 'load', 'modelDir': modelDir});
    final ok = await _sherpaLoadCompleter!.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => false,
    );
    _sherpaLoadCompleter = null;
    return ok;
  }

  Future<String> _sherpaDecode(Uint8List bytes, {bool isFinal = false}) {
    if (_sherpaSendPort == null || bytes.length < 3200) {
      return Future.value('');
    }
    final id = _sherpaNextId++;
    final c = Completer<String>();
    _sherpaDecodeCompleters[id] = c;
    _sherpaSendPort!.send({
      'cmd': 'decode',
      'id': id,
      'bytes': bytes,
      'isFinal': isFinal,
    });
    return c.future.timeout(const Duration(seconds: 8), onTimeout: () {
      _sherpaDecodeCompleters.remove(id);
      return '';
    });
  }

  // Dedicated background isolate for non-blocking Vosk decoding
  Isolate? _voskIsolate;
  SendPort? _voskSendPort;
  Completer<bool>? _voskStartCompleter;
  Completer<String>? _voskFinishCompleter;

  Future<bool> _ensureVoskIsolate() async {
    if (_voskIsolate != null && _voskSendPort != null) return true;
    final recvPort = ReceivePort();
    final readyCompleter = Completer<SendPort>();

    recvPort.listen((msg) {
      if (msg is SendPort) {
        if (!readyCompleter.isCompleted) readyCompleter.complete(msg);
        return;
      }
      if (msg is! Map) return;
      final type = msg['type'];
      if (type == 'started') {
        if (_voskStartCompleter != null && !_voskStartCompleter!.isCompleted) {
          _voskStartCompleter!.complete(msg['ok'] == true);
        }
      } else if (type == 'result' && _isLinuxFfiActive) {
        final committed = (msg['committed'] as String?) ?? '';
        final partial = (msg['partial'] as String?) ?? '';
        if (committed.isNotEmpty) {
          _ffiCommittedSegments.add(committed);
          _ffiLastPartial = '';
          final full = _ffiCommittedSegments.join(' ').trim();
          _ffiOnResult?.call(full, false);
        } else if (partial.isNotEmpty && partial != _ffiLastPartial) {
          _ffiLastPartial = partial;
          final combined = [..._ffiCommittedSegments, partial]
              .where((s) => s.isNotEmpty)
              .join(' ')
              .trim();
          _ffiOnResult?.call(combined, false);
        }
      } else if (type == 'finished') {
        if (_voskFinishCompleter != null && !_voskFinishCompleter!.isCompleted) {
          _voskFinishCompleter!.complete((msg['tail'] as String?) ?? '');
        }
      }
    });

    try {
      _voskIsolate = await Isolate.spawn(
        _voskWorkerIsolate,
        recvPort.sendPort,
        debugName: 'inkveil-vosk-worker',
      );
      _voskSendPort = await readyCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      return true;
    } catch (_) {
      recvPort.close();
      _voskIsolate?.kill(priority: Isolate.immediate);
      _voskIsolate = null;
      _voskSendPort = null;
      return false;
    }
  }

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
  /// Prefers bundled `sherpa-onnx` Zipformer-vi-30M-int8, then bundled Vosk.
  static Future<String?> detectLinuxBackend() async {
    if (!isLinuxDesktop) return null;
    if (SherpaFfiBridge.isReady) {
      return 'ffi-sherpa';
    }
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

    // 0. Primary path: bundled sherpa-onnx Zipformer-vi-30M-int8 (2026) in background Isolate
    if (backend == 'ffi-sherpa') {
      final modelDir = SherpaFfiBridge.findModelDir();
      if (modelDir == null || !await _ensureSherpaIsolate(modelDir)) {
        return 'Không khởi tạo được model giọng nói tiếng Việt (Zipformer).';
      }
      try {
        _ffiCommittedSegments.clear();
        _ffiLastPartial = '';
        _pendingOddByte = null;
        _sherpaBuffer.clear();
        _sherpaSilentMs = 0;
        _sherpaHasSpeech = false;
        _sherpaPreviewBusy = false;
        _ffiOnResult = onResult;
        _isLinuxSherpaActive = true;
        _isLinuxListening = true;

        _linuxRecordProc = await Process.start('arecord', [
          '-q',
          '--buffer-time=200000',
          '--period-time=100000',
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
        _linuxStderrSub =
            _linuxRecordProc!.stderr.listen((_) {}, onError: (_) {});

        // Energy threshold (~120 RMS on 16-bit PCM) works cleanly even at low mic gain.
        const speechMeanSqThreshold = 120.0 * 120.0;

        _linuxPcmSub = _linuxRecordProc!.stdout.listen(
          (chunk) {
            if (!_isLinuxSherpaActive || chunk.isEmpty) return;
            final totalLen = chunk.length + (_pendingOddByte != null ? 1 : 0);
            final alignedLen = totalLen & ~1;
            if (alignedLen <= 0) {
              _pendingOddByte = chunk.first;
              return;
            }
            final bytes = Uint8List(alignedLen);
            var dst = 0;
            if (_pendingOddByte != null) {
              bytes[dst++] = _pendingOddByte!;
              _pendingOddByte = null;
            }
            final copyLen = alignedLen - dst;
            bytes.setRange(dst, alignedLen, chunk, 0);
            if (copyLen < chunk.length) {
              _pendingOddByte = chunk[copyLen];
            }

            final meanSq = _computeRmsS16(bytes);
            final chunkMs = (bytes.length / 32.0).round(); // 16kHz * 2 bytes = 32 B/ms
            if (meanSq >= speechMeanSqThreshold) {
              _sherpaHasSpeech = true;
              _sherpaSilentMs = 0;
            } else if (_sherpaHasSpeech) {
              _sherpaSilentMs += chunkMs;
            }

            if (_sherpaHasSpeech) {
              _sherpaBuffer.add(bytes);
            }
          },
          onError: (_) {},
        );

        _sherpaPreviewTimer?.cancel();
        _sherpaPreviewTimer =
            Timer.periodic(const Duration(milliseconds: 550), (_) async {
          if (!_isLinuxSherpaActive || _sherpaPreviewBusy || !_sherpaHasSpeech) {
            return;
          }
          // Minimum ~0.4s of speech before decoding a preview
          if (_sherpaBuffer.length < 12800) return;

          _sherpaPreviewBusy = true;
          try {
            // Commit utterance after ~700ms pause OR cap segment at ~10s to keep latency tiny
            final shouldCommit =
                _sherpaSilentMs >= 700 || _sherpaBuffer.length >= 320000;
            if (shouldCommit) {
              final utt = _sherpaBuffer.takeBytes();
              _sherpaHasSpeech = false;
              _sherpaSilentMs = 0;
              final text = await _sherpaDecode(utt, isFinal: true);
              if (!_isLinuxSherpaActive) return;
              if (text.isNotEmpty) {
                _ffiCommittedSegments.add(text);
                _ffiLastPartial = '';
                _ffiOnResult?.call(_ffiCommittedSegments.join(' ').trim(), false);
              }
            } else {
              final snapshot = Uint8List.fromList(_sherpaBuffer.toBytes());
              final partial = await _sherpaDecode(snapshot);
              if (!_isLinuxSherpaActive) return;
              if (partial.isNotEmpty && partial != _ffiLastPartial) {
                _ffiLastPartial = partial;
                final combined = [..._ffiCommittedSegments, partial]
                    .where((s) => s.isNotEmpty)
                    .join(' ')
                    .trim();
                _ffiOnResult?.call(combined, false);
              }
            }
          } finally {
            _sherpaPreviewBusy = false;
          }
        });
        return null;
      } catch (e) {
        _isLinuxSherpaActive = false;
        _isLinuxListening = false;
        _sherpaPreviewTimer?.cancel();
        _sherpaPreviewTimer = null;
        _sherpaBuffer.clear();
        _pendingOddByte = null;
        _ffiOnResult = null;
        return 'Không khởi động được micro (arecord): $e';
      }
    }

    // 1. Primary path: 100% bundled native libvosk.so in a background Isolate
    if (backend == 'ffi-vosk') {
      final modelDir = findVoskModelDir();
      if (modelDir == null || !await _ensureVoskIsolate()) {
        return 'Không khởi tạo được model giọng nói tiếng Việt.';
      }
      _voskStartCompleter = Completer<bool>();
      _voskSendPort!.send({
        'cmd': 'start',
        'modelDir': modelDir,
        'sampleRate': 16000.0,
      });
      final started = await _voskStartCompleter!.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => false,
      );
      _voskStartCompleter = null;
      if (!started) {
        return 'Không khởi tạo được model giọng nói tiếng Việt.';
      }

      try {
        _ffiCommittedSegments.clear();
        _ffiLastPartial = '';
        _pendingOddByte = null;
        _ffiOnResult = onResult;
        _isLinuxFfiActive = true;
        _isLinuxListening = true;

        _linuxRecordProc = await Process.start('arecord', [
          '-q',
          '--buffer-time=200000',
          '--period-time=100000',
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

        // Drain stderr so ALSA/PipeWire warnings never fill the pipe buffer.
        _linuxStderrSub = _linuxRecordProc!.stderr.listen((_) {}, onError: (_) {});

        _linuxPcmSub = _linuxRecordProc!.stdout.listen(
          (chunk) {
            if (!_isLinuxFfiActive || chunk.isEmpty || _voskSendPort == null) {
              return;
            }
            // Keep S16_LE (2-byte sample) alignment across arbitrary pipe reads.
            final totalLen = chunk.length + (_pendingOddByte != null ? 1 : 0);
            final alignedLen = totalLen & ~1;
            if (alignedLen <= 0) {
              _pendingOddByte = chunk.first;
              return;
            }

            final bytes = Uint8List(alignedLen);
            var dst = 0;
            var src = 0;
            if (_pendingOddByte != null) {
              bytes[dst++] = _pendingOddByte!;
              _pendingOddByte = null;
            }
            final copyFromChunk = alignedLen - dst;
            bytes.setRange(dst, alignedLen, chunk, src);
            src += copyFromChunk;
            if (src < chunk.length) {
              _pendingOddByte = chunk[src];
            }

            _voskSendPort!.send({'cmd': 'chunk', 'bytes': bytes});
          },
          onError: (_) {},
        );
        return null;
      } catch (e) {
        _voskSendPort?.send({'cmd': 'cancel'});
        _isLinuxFfiActive = false;
        _isLinuxListening = false;
        _pendingOddByte = null;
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
    if (_isLinuxSherpaActive) {
      _isLinuxSherpaActive = false;
      _isLinuxListening = false;
      _sherpaPreviewTimer?.cancel();
      _sherpaPreviewTimer = null;

      final proc = _linuxRecordProc;
      final sub = _linuxPcmSub;
      final errSub = _linuxStderrSub;
      _linuxRecordProc = null;
      _linuxPcmSub = null;
      _linuxStderrSub = null;
      _pendingOddByte = null;

      await sub?.cancel();
      await errSub?.cancel();
      if (proc != null) {
        proc.kill(ProcessSignal.sigterm);
        await proc.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        );
      }

      final remaining = _sherpaBuffer.takeBytes();
      _sherpaHasSpeech = false;
      _sherpaSilentMs = 0;
      if (remaining.length >= 6400) {
        final tail = await _sherpaDecode(remaining, isFinal: true);
        if (tail.isNotEmpty) {
          _ffiCommittedSegments.add(tail);
        }
      }
      final finalText = _ffiCommittedSegments.join(' ').trim();
      final cb = _ffiOnResult;
      _ffiOnResult = null;
      _ffiCommittedSegments.clear();
      _ffiLastPartial = '';
      if (cb != null && finalText.isNotEmpty) {
        cb(finalText, true);
      }
      return finalText.isNotEmpty ? finalText : null;
    }

    if (_isLinuxFfiActive) {
      _isLinuxFfiActive = false;
      _isLinuxListening = false;
      final proc = _linuxRecordProc;
      final sub = _linuxPcmSub;
      final errSub = _linuxStderrSub;
      _linuxRecordProc = null;
      _linuxPcmSub = null;
      _linuxStderrSub = null;
      _pendingOddByte = null;

      await sub?.cancel();
      await errSub?.cancel();
      if (proc != null) {
        proc.kill(ProcessSignal.sigterm);
        await proc.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => -1,
        );
      }

      String tail = '';
      if (_voskSendPort != null) {
        _voskFinishCompleter = Completer<String>();
        _voskSendPort!.send({'cmd': 'finish'});
        tail = await _voskFinishCompleter!.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => '',
        );
        _voskFinishCompleter = null;
      }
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
      if (_isLinuxSherpaActive) {
        _isLinuxSherpaActive = false;
        _sherpaPreviewTimer?.cancel();
        _sherpaPreviewTimer = null;
        _sherpaBuffer.clear();
        _sherpaHasSpeech = false;
        _sherpaSilentMs = 0;
        await _linuxPcmSub?.cancel();
        await _linuxStderrSub?.cancel();
        _linuxPcmSub = null;
        _linuxStderrSub = null;
        _pendingOddByte = null;
        _ffiOnResult = null;
        _ffiCommittedSegments.clear();
        _ffiLastPartial = '';
      }
      if (_isLinuxFfiActive) {
        _isLinuxFfiActive = false;
        _voskSendPort?.send({'cmd': 'cancel'});
        await _linuxPcmSub?.cancel();
        await _linuxStderrSub?.cancel();
        _linuxPcmSub = null;
        _linuxStderrSub = null;
        _pendingOddByte = null;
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
