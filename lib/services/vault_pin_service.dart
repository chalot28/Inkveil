import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'encryption_service.dart';

/// Secure fallback PIN storage for devices without biometrics/lock screen.
///
/// Stores only a random-salted PBKDF2-HMAC-SHA256 derived hash inside
/// [SecureKeyStore] (`FlutterSecureStorage` in production).
class VaultPinService {
  static const String _storageKey = 'inkveil_vault_pin_v1';
  static const String _prefix = 'v1:';
  static const int _saltBytes = 16;
  static const int _iterations = 100000;
  static const int _bits = 256;

  final SecureKeyStore _keyStore;
  final Pbkdf2 _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _iterations,
    bits: _bits,
  );

  VaultPinService({SecureKeyStore? keyStore})
      : _keyStore = keyStore ?? FlutterSecureStorageKeyStore();

  Future<bool> hasPin() async {
    final stored = await _keyStore.read(_storageKey);
    return stored != null && stored.startsWith(_prefix);
  }

  Future<void> setPin(String pin) async {
    final normalized = pin.trim();
    if (!_isValidPin(normalized)) {
      throw ArgumentError('Mã PIN phải gồm từ 4 đến 8 chữ số.');
    }
    final salt = _randomBytes(_saltBytes);
    final hash = await _derive(normalized, salt);
    final encoded = '$_prefix${base64.encode(salt)}:${base64.encode(hash)}';
    await _keyStore.write(_storageKey, encoded);
  }

  Future<bool> verifyPin(String pin) async {
    final normalized = pin.trim();
    if (normalized.isEmpty) return false;
    final stored = await _keyStore.read(_storageKey);
    if (stored == null || !stored.startsWith(_prefix)) return false;

    final parts = stored.substring(_prefix.length).split(':');
    if (parts.length != 2) return false;

    try {
      final salt = base64.decode(parts[0]);
      final expected = base64.decode(parts[1]);
      final actual = await _derive(normalized, salt);
      return _constantTimeEquals(actual, expected);
    } catch (_) {
      return false;
    }
  }

  Future<void> clearPin() async {
    await _keyStore.delete(_storageKey);
  }

  bool _isValidPin(String pin) {
    return RegExp(r'^\d{4,8}$').hasMatch(pin);
  }

  List<int> _randomBytes(int length) {
    final rng = Random.secure();
    return List<int>.generate(length, (_) => rng.nextInt(256));
  }

  Future<List<int>> _derive(String pin, List<int> salt) async {
    final secretKey = await _pbkdf2.deriveKeyFromPassword(
      password: pin,
      nonce: salt,
    );
    return secretKey.extractBytes();
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
