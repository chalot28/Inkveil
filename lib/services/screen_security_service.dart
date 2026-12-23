import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:screen_protector/screen_protector.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Centralized cross-platform screenshot & screen-capture protection service.
///
/// Effective protection is enabled whenever either:
/// - the user enables "Chặn chụp màn hình toàn app" in Settings ([blockAll]), or
/// - the secure Vault is currently unlocked ([setVaultActive]).
///
/// Platform backends:
/// - Android / iOS: `screen_protector` plugin (`FLAG_SECURE` / secure layer).
/// - Windows: native `MethodChannel('inkveil/screen_security')` using
///   `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)`.
/// - macOS: native `MethodChannel('inkveil/screen_security')` using
///   `NSWindow.sharingType = .none`.
/// - Linux: OS/compositor does not expose a hard screenshot-block API; the
///   app still obscures content via `PrivacyShieldOverlay` when unfocused.
class ScreenSecurityService {
  static const String _prefKey = 'inkveil_block_all_screenshots';
  static const String _blurPrefKey = 'inkveil_blur_on_unfocus';
  static const MethodChannel _desktopChannel =
      MethodChannel('inkveil/screen_security');

  static final ScreenSecurityService _instance =
      ScreenSecurityService._internal();
  factory ScreenSecurityService() => _instance;

  ScreenSecurityService._internal();

  final ValueNotifier<bool> blockAll = ValueNotifier<bool>(false);
  final ValueNotifier<bool> blurOnUnfocus = ValueNotifier<bool>(true);
  final ValueNotifier<bool> effectiveProtected = ValueNotifier<bool>(false);
  final ValueNotifier<bool> effectiveBlur = ValueNotifier<bool>(true);
  bool _vaultActive = false;
  bool _initialized = false;
  bool? _lastApplied;

  bool get isEffectiveProtected => blockAll.value || _vaultActive;
  bool get isEffectiveBlur => blurOnUnfocus.value || _vaultActive;

  /// Loads persisted setting and applies initial protection state.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      blockAll.value = prefs.getBool(_prefKey) ?? false;
      blurOnUnfocus.value = prefs.getBool(_blurPrefKey) ?? true;
    } catch (_) {
      blockAll.value = false;
      blurOnUnfocus.value = true;
    }
    await _apply();
  }

  /// Toggles global screenshot blocking across the entire app.
  Future<void> setBlockAll(bool enabled) async {
    blockAll.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKey, enabled);
    } catch (_) {}
    await _apply();
  }

  /// Toggles privacy blur when leaving the app window.
  /// Never turns off blur while the secure Vault is unlocked.
  Future<void> setBlurOnUnfocus(bool enabled) async {
    blurOnUnfocus.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_blurPrefKey, enabled);
    } catch (_) {}
    await _apply();
  }

  /// Marks whether the secure Vault is currently unlocked/visible.
  /// Never turns off protection if [blockAll] is enabled.
  Future<void> setVaultActive(bool active) async {
    if (_vaultActive == active) return;
    _vaultActive = active;
    await _apply();
  }

  Future<void> _apply() async {
    final enabled = isEffectiveProtected;
    if (effectiveProtected.value != enabled) {
      effectiveProtected.value = enabled;
    }
    final blurEnabled = isEffectiveBlur;
    if (effectiveBlur.value != blurEnabled) {
      effectiveBlur.value = blurEnabled;
    }
    if (_lastApplied == enabled) return;
    _lastApplied = enabled;

    if (kIsWeb) return;

    try {
      if (Platform.isAndroid || Platform.isIOS) {
        if (enabled) {
          await ScreenProtector.protectDataLeakageOn();
        } else {
          await ScreenProtector.protectDataLeakageOff();
        }
      } else if (Platform.isWindows || Platform.isMacOS) {
        await _desktopChannel.invokeMethod<bool>(
          'setProtected',
          {'enabled': enabled},
        );
      }
    } catch (e) {
      debugPrint('ScreenSecurityService apply failed: $e');
    }
  }
}
