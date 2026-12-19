import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart' as crypto;

/// Lossless high-ratio compression + SHA-256 integrity codec for cloud sync.
///
/// Pipeline (MUST run BEFORE XChaCha20-Poly1305 encryption because
/// ciphertext is random noise and cannot be compressed):
///   plaintext -> UTF-8 -> ZLib (DEFLATE level 9) -> SHA-256 -> `z9:<sha256>:<base64>`
class PayloadCodec {
  static const String _prefix = 'z9:';
  static final ZLibCodec _zlibMax = ZLibCodec(level: 9);

  static final RegExp _imageDataUriRegex = RegExp(
    r'data\s*:\s*image\s*/[a-z0-9.+-]+;base64,',
    caseSensitive: false,
  );
  static final RegExp _imageJsonEmbedRegex = RegExp(
    r'"insert"\s*:\s*\{\s*"image"\s*:',
    caseSensitive: false,
  );
  static final RegExp _imageMarkdownDataRegex = RegExp(
    r'!\[[^\]]*\]\(\s*data:image/',
    caseSensitive: false,
  );

  /// Returns true if [text] contains embedded image data prohibited on cloud sync.
  static bool containsImageContent(String text) {
    if (text.isEmpty) return false;
    return _imageDataUriRegex.hasMatch(text) ||
        _imageJsonEmbedRegex.hasMatch(text) ||
        _imageMarkdownDataRegex.hasMatch(text);
  }

  /// Computes lowercase SHA-256 hex digest of UTF-8 encoded [value].
  static String sha256Hex(String value) {
    return crypto.sha256.convert(utf8.encode(value)).toString();
  }

  /// Compresses [plaintext] with ZLib level 9 and attaches a SHA-256 checksum
  /// of the original plaintext bytes to guarantee 100% lossless integrity.
  static String compress(String plaintext) {
    final rawBytes = utf8.encode(plaintext);
    final integrityHex = crypto.sha256.convert(rawBytes).toString();
    final compressedBytes = _zlibMax.encode(rawBytes);
    final b64 = base64.encode(compressedBytes);
    return '$_prefix$integrityHex:$b64';
  }

  /// Decompresses a `z9:` payload and verifies its SHA-256 integrity hash.
  /// Throws [FormatException] if corrupted or tampered.
  /// Returns legacy non-`z9:` strings unchanged for backward compatibility.
  static String decompress(String encoded) {
    if (!encoded.startsWith(_prefix)) {
      return encoded;
    }

    final body = encoded.substring(_prefix.length);
    final sepIndex = body.indexOf(':');
    if (sepIndex <= 0) {
      throw const FormatException('Corrupted compressed payload header.');
    }

    final expectedHash = body.substring(0, sepIndex).toLowerCase();
    final b64Payload = body.substring(sepIndex + 1);

    final compressedBytes = base64.decode(b64Payload);
    final rawBytes = _zlibMax.decode(compressedBytes);
    final actualHash = crypto.sha256.convert(rawBytes).toString();

    if (actualHash != expectedHash) {
      throw const FormatException(
        'Compressed payload integrity check failed (SHA-256 mismatch).',
      );
    }

    return utf8.decode(rawBytes);
  }
}
