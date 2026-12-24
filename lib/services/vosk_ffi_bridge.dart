import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

// Native Vosk C API opaque structs
final class _VoskModel extends Opaque {}

final class _VoskRecognizer extends Opaque {}

// Native function typedefs
typedef _VoskSetLogLevelC = Void Function(Int32 logLevel);
typedef _VoskSetLogLevelDart = void Function(int logLevel);

typedef _VoskModelNewC = Pointer<_VoskModel> Function(Pointer<Utf8> modelPath);
typedef _VoskModelNewDart = Pointer<_VoskModel> Function(Pointer<Utf8> modelPath);

typedef _VoskModelFreeC = Void Function(Pointer<_VoskModel> model);
typedef _VoskModelFreeDart = void Function(Pointer<_VoskModel> model);

typedef _VoskRecNewC = Pointer<_VoskRecognizer> Function(
  Pointer<_VoskModel> model,
  Float sampleRate,
);
typedef _VoskRecNewDart = Pointer<_VoskRecognizer> Function(
  Pointer<_VoskModel> model,
  double sampleRate,
);

typedef _VoskRecFreeC = Void Function(Pointer<_VoskRecognizer> rec);
typedef _VoskRecFreeDart = void Function(Pointer<_VoskRecognizer> rec);

typedef _VoskAcceptWaveformC = Int32 Function(
  Pointer<_VoskRecognizer> rec,
  Pointer<Int8> data,
  Int32 length,
);
typedef _VoskAcceptWaveformDart = int Function(
  Pointer<_VoskRecognizer> rec,
  Pointer<Int8> data,
  int length,
);

typedef _VoskResultC = Pointer<Utf8> Function(Pointer<_VoskRecognizer> rec);
typedef _VoskResultDart = Pointer<Utf8> Function(Pointer<_VoskRecognizer> rec);

/// Result emitted by [VoskFfiBridge.acceptPcmChunk].
class VoskChunkResult {
  /// Committed sentence text when a phrase ends (or empty if still speaking).
  final String committed;

  /// Live partial hypothesis while the user is still speaking.
  final String partial;

  const VoskChunkResult({this.committed = '', this.partial = ''});

  bool get hasUpdate => committed.isNotEmpty || partial.isNotEmpty;
}

/// Self-contained `dart:ffi` bridge to the bundled `libvosk.so` runtime.
/// Enables 100% offline, zero-dependency, real-time Vietnamese Speech-to-Text
/// on Linux Desktop without requiring Python or external pip packages.
class VoskFfiBridge {
  static final VoskFfiBridge _instance = VoskFfiBridge._internal();
  factory VoskFfiBridge() => _instance;
  VoskFfiBridge._internal();

  DynamicLibrary? _lib;
  Pointer<_VoskModel>? _model;
  String? _loadedModelDir;

  late _VoskSetLogLevelDart _setLogLevel;
  late _VoskModelNewDart _modelNew;
  late _VoskModelFreeDart _modelFree;
  late _VoskRecNewDart _recNew;
  late _VoskRecFreeDart _recFree;
  late _VoskAcceptWaveformDart _acceptWaveform;
  late _VoskResultDart _result;
  late _VoskResultDart _partialResult;
  late _VoskResultDart _finalResult;

  Pointer<_VoskRecognizer>? _activeRecognizer;

  /// Locates the bundled `libvosk.so` shared library on Linux.
  static String? findLibraryPath() {
    if (!Platform.isLinux) return null;
    final execDir = p.dirname(Platform.resolvedExecutable);
    final cwd = Directory.current.path;
    final candidates = [
      // 1. Installed inside built Flutter Linux bundle
      p.join(execDir, 'lib', 'libvosk.so'),
      p.join(execDir, 'libvosk.so'),
      // 2. Source tree during `flutter run` / tests
      p.join(cwd, 'native', 'vosk', 'libvosk.so'),
      p.join(cwd, 'note_app', 'native', 'vosk', 'libvosk.so'),
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// True when bundled `libvosk.so` exists on disk.
  static bool get isLibraryAvailable => findLibraryPath() != null;

  /// Loads `libvosk.so` and caches the model at [modelDir] in memory.
  bool ensureLoaded(String modelDir) {
    if (_lib == null) {
      final libPath = findLibraryPath();
      if (libPath == null) return false;
      try {
        final lib = DynamicLibrary.open(libPath);
        _setLogLevel = lib
            .lookupFunction<_VoskSetLogLevelC, _VoskSetLogLevelDart>(
              'vosk_set_log_level',
            );
        _modelNew = lib.lookupFunction<_VoskModelNewC, _VoskModelNewDart>(
          'vosk_model_new',
        );
        _modelFree = lib.lookupFunction<_VoskModelFreeC, _VoskModelFreeDart>(
          'vosk_model_free',
        );
        _recNew = lib.lookupFunction<_VoskRecNewC, _VoskRecNewDart>(
          'vosk_recognizer_new',
        );
        _recFree = lib.lookupFunction<_VoskRecFreeC, _VoskRecFreeDart>(
          'vosk_recognizer_free',
        );
        _acceptWaveform = lib
            .lookupFunction<_VoskAcceptWaveformC, _VoskAcceptWaveformDart>(
              'vosk_recognizer_accept_waveform',
            );
        _result = lib.lookupFunction<_VoskResultC, _VoskResultDart>(
          'vosk_recognizer_result',
        );
        _partialResult = lib.lookupFunction<_VoskResultC, _VoskResultDart>(
          'vosk_recognizer_partial_result',
        );
        _finalResult = lib.lookupFunction<_VoskResultC, _VoskResultDart>(
          'vosk_recognizer_final_result',
        );
        // Silence noisy Kaldi stderr logs in production
        _setLogLevel(-1);
        _lib = lib;
      } catch (_) {
        return false;
      }
    }

    if (_model != null && _loadedModelDir == modelDir) {
      return true;
    }

    if (_model != null) {
      _modelFree(_model!);
      _model = null;
      _loadedModelDir = null;
    }

    final cPath = modelDir.toNativeUtf8();
    try {
      final m = _modelNew(cPath);
      if (m == nullptr) return false;
      _model = m;
      _loadedModelDir = modelDir;
      return true;
    } finally {
      calloc.free(cPath);
    }
  }

  /// Starts a fresh streaming recognizer session at [sampleRate] Hz (default 16000).
  bool startSession({
    required String modelDir,
    double sampleRate = 16000.0,
  }) {
    if (!ensureLoaded(modelDir) || _model == null) return false;
    cancelSession();
    final rec = _recNew(_model!, sampleRate);
    if (rec == nullptr) return false;
    _activeRecognizer = rec;
    return true;
  }

  /// Feeds raw S16_LE mono PCM bytes into the active recognizer and returns
  /// either a committed phrase or a live partial hypothesis.
  VoskChunkResult acceptPcmChunk(List<int> pcmBytes) {
    final rec = _activeRecognizer;
    if (rec == null || pcmBytes.isEmpty) return const VoskChunkResult();
    // Ensure 16-bit S16_LE sample alignment (even byte length).
    final alignedLen = pcmBytes.length & ~1;
    if (alignedLen <= 0) return const VoskChunkResult();

    final buf = calloc<Uint8>(alignedLen);
    try {
      buf.asTypedList(alignedLen).setRange(0, alignedLen, pcmBytes);
      final isEndpoint = _acceptWaveform(rec, buf.cast<Int8>(), alignedLen);
      if (isEndpoint != 0) {
        final raw = _result(rec).toDartString();
        final text = _extractJsonField(raw, 'text');
        return VoskChunkResult(committed: text);
      } else {
        final raw = _partialResult(rec).toDartString();
        final partial = _extractJsonField(raw, 'partial');
        return VoskChunkResult(partial: partial);
      }
    } finally {
      calloc.free(buf);
    }
  }

  /// Flushes and ends the active session, returning any remaining buffered text.
  String finishSession() {
    final rec = _activeRecognizer;
    if (rec == null) return '';
    _activeRecognizer = null;
    try {
      final raw = _finalResult(rec).toDartString();
      return _extractJsonField(raw, 'text');
    } finally {
      _recFree(rec);
    }
  }

  /// Aborts the active session and releases recognizer memory.
  void cancelSession() {
    final rec = _activeRecognizer;
    if (rec == null) return;
    _activeRecognizer = null;
    _recFree(rec);
  }

  /// Releases the cached model too (optional, e.g. app shutdown).
  void disposeModel() {
    cancelSession();
    if (_model != null) {
      _modelFree(_model!);
      _model = null;
      _loadedModelDir = null;
    }
  }

  static String _extractJsonField(String jsonStr, String field) {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map && decoded[field] is String) {
        return (decoded[field] as String).trim();
      }
    } catch (_) {}
    return '';
  }
}
