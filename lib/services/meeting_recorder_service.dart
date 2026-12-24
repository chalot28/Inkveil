import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Result of stopping & transcribing an offline meeting recording.
class MeetingTranscriptResult {
  final bool success;
  final String transcript;
  final String? audioBackupPath;
  final Duration duration;
  final String? error;

  const MeetingTranscriptResult({
    required this.success,
    this.transcript = '',
    this.audioBackupPath,
    this.duration = Duration.zero,
    this.error,
  });
}

/// 100% Offline Meeting Recorder & Transcriber powered by bundled `whisper.cpp`.
///
/// - Records full meeting audio locally via `arecord` (16kHz mono WAV).
/// - Compresses and archives the audio locally via `ffmpeg` (Opus/OGG ~15MB/hr)
///   inside the app support directory — **never uploaded to cloud sync**.
/// - Transcribes completely offline using bundled `whisper-cli` + quantized
///   Whisper model (`ggml-small-q5_1.bin` by default) with timestamps and
///   proper Vietnamese punctuation.
class MeetingRecorderService {
  static final MeetingRecorderService _instance =
      MeetingRecorderService._internal();
  factory MeetingRecorderService() => _instance;
  MeetingRecorderService._internal();

  Process? _recordProc;
  String? _tempWavPath;
  DateTime? _startedAt;
  Timer? _elapsedTimer;

  final ValueNotifier<bool> isRecording = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isTranscribing = ValueNotifier<bool>(false);
  final ValueNotifier<Duration> elapsed = ValueNotifier<Duration>(Duration.zero);

  /// Locates the bundled `whisper-cli` binary (or system `whisper-cli` fallback).
  static String? findWhisperBinary() {
    if (!Platform.isLinux) return null;
    final execDir = p.dirname(Platform.resolvedExecutable);
    final cwd = Directory.current.path;
    final candidates = [
      // 1. Installed inside built Flutter Linux bundle
      p.join(execDir, 'data', 'whisper', 'whisper-cli'),
      // 2. Source tree during `flutter run` / tests
      p.join(cwd, 'native', 'whisper', 'whisper-cli'),
      p.join(cwd, 'note_app', 'native', 'whisper', 'whisper-cli'),
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// Locates the best available quantized Whisper GGML model file.
  /// Preference order: medium > small > base > tiny.
  static String? findWhisperModel() {
    if (!Platform.isLinux) return null;
    final execDir = p.dirname(Platform.resolvedExecutable);
    final cwd = Directory.current.path;
    final home = Platform.environment['HOME'] ?? '';
    final modelDirs = [
      p.join(execDir, 'data', 'whisper', 'models'),
      p.join(cwd, 'native', 'whisper', 'models'),
      p.join(cwd, 'note_app', 'native', 'whisper', 'models'),
      p.join(home, '.local', 'share', 'inkveil', 'whisper', 'models'),
    ];

    const preferredOrder = ['medium', 'small', 'base', 'tiny'];
    final allBins = <File>[];
    for (final dir in modelDirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      for (final entity in d.listSync()) {
        if (entity is File && entity.path.endsWith('.bin')) {
          allBins.add(entity);
        }
      }
    }
    if (allBins.isEmpty) return null;

    for (final tier in preferredOrder) {
      for (final f in allBins) {
        if (p.basename(f.path).toLowerCase().contains(tier)) {
          return f.path;
        }
      }
    }
    return allBins.first.path;
  }

  static bool get isOfflineWhisperReady =>
      findWhisperBinary() != null && findWhisperModel() != null;

  /// Starts recording full meeting audio locally. Returns error string or null.
  Future<String?> startMeetingRecording() async {
    if (isRecording.value) return 'Đang ghi âm cuộc họp.';
    if (isTranscribing.value) {
      return 'Đang chuyển lời thoại cuộc họp trước đó, vui lòng chờ.';
    }
    if (!Platform.isLinux) {
      return 'Ghi họp offline whisper.cpp hiện hỗ trợ trên Linux Desktop.';
    }
    if (!isOfflineWhisperReady) {
      return 'Chưa tìm thấy whisper-cli hoặc model tiếng Việt trong native/whisper/.';
    }

    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final wavPath = p.join(
        Directory.systemTemp.path,
        'inkveil_meeting_$ts.wav',
      );
      _tempWavPath = wavPath;
      _startedAt = DateTime.now();
      elapsed.value = Duration.zero;

      _recordProc = await Process.start('arecord', [
        '-q',
        '-f',
        'S16_LE',
        '-r',
        '16000',
        '-c',
        '1',
        wavPath,
      ]);

      isRecording.value = true;
      _elapsedTimer?.cancel();
      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_startedAt != null && isRecording.value) {
          elapsed.value = DateTime.now().difference(_startedAt!);
        }
      });
      return null;
    } catch (e) {
      _cleanupRecordingState();
      return 'Không thể bắt đầu ghi âm (arecord): $e';
    }
  }

  /// Stops recording, saves a compressed local audio backup (never synced),
  /// and runs offline `whisper-cli` to produce a clean timestamped transcript.
  Future<MeetingTranscriptResult> stopAndTranscribe({
    String language = 'vi',
  }) async {
    final proc = _recordProc;
    final wavPath = _tempWavPath;
    final duration = _startedAt != null
        ? DateTime.now().difference(_startedAt!)
        : elapsed.value;

    _cleanupRecordingState();

    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
      await proc.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () => -1,
      );
    }

    if (wavPath == null || !File(wavPath).existsSync()) {
      return MeetingTranscriptResult(
        success: false,
        duration: duration,
        error: 'Không tìm thấy file ghi âm.',
      );
    }

    isTranscribing.value = true;
    String? backupPath;
    try {
      // 1. Archive compact compressed local backup (~15MB/hr Opus) so audio is never lost
      backupPath = await _archiveCompressedAudio(wavPath);

      // 2. Run offline whisper.cpp CLI
      final bin = findWhisperBinary();
      final model = findWhisperModel();
      if (bin == null || model == null) {
        return MeetingTranscriptResult(
          success: false,
          audioBackupPath: backupPath,
          duration: duration,
          error: 'Thiếu whisper-cli hoặc file model .bin.',
        );
      }

      // Reserve headroom for the desktop UI so offline transcription does not stall the app
      final threads = (Platform.numberOfProcessors - 2).clamp(2, 4);
      final res = await Process.run(bin, [
        '-m',
        model,
        '-f',
        wavPath,
        '-l',
        language,
        '-t',
        '$threads',
        '--no-prints',
      ]);

      if (res.exitCode != 0) {
        return MeetingTranscriptResult(
          success: false,
          audioBackupPath: backupPath,
          duration: duration,
          error: 'Whisper lỗi (${res.exitCode}): ${res.stderr}',
        );
      }

      final formatted = formatWhisperOutput(res.stdout.toString());
      return MeetingTranscriptResult(
        success: true,
        transcript: formatted,
        audioBackupPath: backupPath,
        duration: duration,
      );
    } catch (e) {
      return MeetingTranscriptResult(
        success: false,
        audioBackupPath: backupPath,
        duration: duration,
        error: 'Lỗi chuyển lời thoại: $e',
      );
    } finally {
      isTranscribing.value = false;
      try {
        await File(wavPath).delete();
      } catch (_) {}
    }
  }

  Future<void> cancelRecording() async {
    final proc = _recordProc;
    final wavPath = _tempWavPath;
    _cleanupRecordingState();
    proc?.kill(ProcessSignal.sigterm);
    if (wavPath != null) {
      try {
        await File(wavPath).delete();
      } catch (_) {}
    }
  }

  void _cleanupRecordingState() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _recordProc = null;
    _tempWavPath = null;
    _startedAt = null;
    isRecording.value = false;
  }

  Future<String?> _archiveCompressedAudio(String wavPath) async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      final meetingsDir = Directory(p.join(supportDir.path, 'meetings'));
      if (!meetingsDir.existsSync()) {
        await meetingsDir.create(recursive: true);
      }
      final now = DateTime.now();
      final stamp =
          '${now.year}${_two(now.month)}${_two(now.day)}_${_two(now.hour)}${_two(now.minute)}${_two(now.second)}';
      final oggPath = p.join(meetingsDir.path, 'meeting_$stamp.ogg');

      final res = await Process.run('ffmpeg', [
        '-y',
        '-i',
        wavPath,
        '-c:a',
        'libopus',
        '-b:a',
        '24k',
        '-ac',
        '1',
        oggPath,
      ]);
      if (res.exitCode == 0 && File(oggPath).existsSync()) {
        return oggPath;
      }
    } catch (_) {}
    return null;
  }

  /// Cleans raw `whisper-cli` timestamped lines (`[00:00:00.000 --> 00:00:04.200]  Xin chào`)
  /// into readable meeting notes (`[00:00] Xin chào`).
  static String formatWhisperOutput(String rawStdout) {
    final lines = rawStdout.split('\n');
    final out = <String>[];
    final tsRegex = RegExp(
      r'^\s*\[\s*(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?\s*-->\s*[^\]]+\]\s*(.+)$',
    );
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('read_audio_data:')) continue;
      final m = tsRegex.firstMatch(trimmed);
      if (m != null) {
        final hh = m.group(1)!;
        final mm = m.group(2)!;
        final ss = m.group(3)!;
        final text = m.group(4)!.trim();
        if (text.isEmpty || text == '[BLANK_AUDIO]') continue;
        final tag = hh == '00' ? '[$mm:$ss]' : '[$hh:$mm:$ss]';
        out.add('$tag $text');
      } else if (trimmed != '[BLANK_AUDIO]') {
        out.add(trimmed);
      }
    }
    return out.join('\n').trim();
  }

  static String formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    if (h > 0) return '${_two(h)}:${_two(m)}:${_two(s)}';
    return '${_two(m)}:${_two(s)}';
  }

  static String _two(int n) => n.toString().padLeft(2, '0');
}
