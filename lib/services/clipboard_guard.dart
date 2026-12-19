import 'dart:async';
import 'package:flutter/services.dart';

/// Manages sensitive clipboard copies with automatic 30-second expiration.
class ClipboardGuard {
  final Duration clearDelay;
  final Future<void> Function(String text) _writeClipboard;
  final Future<void> Function() _clearClipboard;

  Timer? _clearTimer;

  ClipboardGuard({
    this.clearDelay = const Duration(seconds: 30),
    Future<void> Function(String text)? writeClipboard,
    Future<void> Function()? clearClipboard,
  })  : _writeClipboard = writeClipboard ??
            ((text) => Clipboard.setData(ClipboardData(text: text))),
        _clearClipboard = clearClipboard ??
            (() => Clipboard.setData(const ClipboardData(text: '')));

  Future<void> copySensitive(String secret) async {
    _clearTimer?.cancel();
    await _writeClipboard(secret);
    _clearTimer = Timer(clearDelay, () async {
      await _clearClipboard();
    });
  }

  Future<void> clearNow() async {
    _clearTimer?.cancel();
    _clearTimer = null;
    await _clearClipboard();
  }

  void dispose() {
    _clearTimer?.cancel();
    _clearTimer = null;
  }
}
