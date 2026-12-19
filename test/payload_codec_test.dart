import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/payload_codec.dart';

void main() {
  group('PayloadCodec compression & integrity', () {
    test('achieves strong compression on repetitive Vietnamese text', () {
      final sample = List.generate(
        80,
        (i) => 'Ghi chú cá nhân số $i: đồng bộ nén an toàn không mất dữ liệu! ',
      ).join('\n');

      final encoded = PayloadCodec.compress(sample);
      expect(encoded.startsWith('z9:'), isTrue);
      expect(encoded.length, lessThan(sample.length ~/ 3));

      final decoded = PayloadCodec.decompress(encoded);
      expect(decoded, equals(sample));
    });

    test('preserves Unicode, Vietnamese accents, and emoji losslessly', () {
      const sample = 'Xin chào thế giới 🇻🇳 — Mã hóa XChaCha20 + Nén ZLib-9! 🚀\n\t12345';
      final encoded = PayloadCodec.compress(sample);
      expect(PayloadCodec.decompress(encoded), equals(sample));
    });

    test('detects tampered SHA-256 header and throws FormatException', () {
      final encoded = PayloadCodec.compress('Dữ liệu gốc quan trọng');
      final parts = encoded.split(':');
      final tampered = 'z9:${'0' * 64}:${parts[2]}';
      expect(() => PayloadCodec.decompress(tampered), throwsFormatException);
    });

    test('passes through legacy uncompressed text untouched', () {
      const legacy = 'Plain legacy text without z9 prefix';
      expect(PayloadCodec.decompress(legacy), equals(legacy));
    });

    test('blocks embedded image payloads', () {
      expect(
        PayloadCodec.containsImageContent('data:image/png;base64,iVBORw0KGgo='),
        isTrue,
      );
      expect(
        PayloadCodec.containsImageContent('[{"insert":{"image":"https://x/a.png"}}]'),
        isTrue,
      );
      expect(
        PayloadCodec.containsImageContent('![pic](data:image/jpeg;base64,abc123)'),
        isTrue,
      );
      expect(
        PayloadCodec.containsImageContent('Đây chỉ là văn bản ghi chú bình thường.'),
        isFalse,
      );
    });
  });
}
