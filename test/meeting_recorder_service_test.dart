import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/meeting_recorder_service.dart';

void main() {
  test('formatWhisperOutput converts whisper timestamps cleanly', () {
    const raw = '''
[00:00:00.000 --> 00:00:04.200]   Xin chào mọi người, hôm nay chúng ta họp dự án Inkveil.
[00:00:04.200 --> 00:00:06.000]   [BLANK_AUDIO]
[01:02:15.500 --> 01:02:20.000]   Chốt deadline vào thứ Sáu tuần này.
''';
    final formatted = MeetingRecorderService.formatWhisperOutput(raw);
    expect(
      formatted,
      '[00:00] Xin chào mọi người, hôm nay chúng ta họp dự án Inkveil.\n'
      '[01:02:15] Chốt deadline vào thứ Sáu tuần này.',
    );
  });

  test('formatDuration formats minutes and hours properly', () {
    expect(MeetingRecorderService.formatDuration(const Duration(seconds: 65)), '01:05');
    expect(
      MeetingRecorderService.formatDuration(const Duration(hours: 1, minutes: 3, seconds: 9)),
      '01:03:09',
    );
  });

  test('findWhisperModel detects downloaded ggml-small-q5_1.bin when present', () {
    final model = MeetingRecorderService.findWhisperModel();
    if (model == null) {
      // Optional local model (excluded from Git via .gitignore due to 100 MB limit).
      return;
    }
    expect(model, contains('ggml-small-q5_1.bin'));
  });
}
