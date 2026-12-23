import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/screen_security_service.dart';

/// Banking-app-style privacy blur overlay (defense-in-depth).
///
/// Active whenever [ScreenSecurityService.effectiveBlur] is `true`
/// (i.e., either "Tự làm mờ khi rời cửa sổ" is ON or Veil Keep is unlocked).
///
/// - Obscures immediately whenever the app loses focus (`inactive`, `hidden`,
///   `paused`) on all platforms.
/// - On Linux, listens directly to GTK `notify::is-active`, `focus-out-event`,
///   and (when strict protection is active: Vault unlocked or "Chặn chụp màn
///   hình toàn app" ON) `leave-notify-event` so moving the cursor off the
///   window toward a screenshot button/tray blurs the app before capture.
class PrivacyShieldOverlay extends StatefulWidget {
  final Widget child;
  final bool enabled;

  const PrivacyShieldOverlay({
    super.key,
    required this.child,
    this.enabled = true,
  });

  /// Broadcasts whether the privacy shield is currently obscuring the app so
  /// sensitive views (like Vault dialogs) can immediately re-mask revealed text.
  static final ValueNotifier<bool> isObscured = ValueNotifier<bool>(false);

  @override
  State<PrivacyShieldOverlay> createState() => _PrivacyShieldOverlayState();
}

class _PrivacyShieldOverlayState extends State<PrivacyShieldOverlay>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('inkveil/screen_security');
  final ScreenSecurityService _security = ScreenSecurityService();

  bool _isFocused = true;
  bool _isPointerInside = true;

  bool get _shouldObscure {
    if (!widget.enabled) return false;
    if (!_security.effectiveBlur.value) return false;
    if (!_isFocused) return true;
    // Strict pointer-leave guard on Linux when Vault is unlocked or global
    // screenshot blocking is enabled.
    if (!kIsWeb &&
        Platform.isLinux &&
        _security.effectiveProtected.value &&
        !_isPointerInside) {
      return true;
    }
    return false;
  }

  void _syncObscuredState() {
    final next = _shouldObscure;
    if (PrivacyShieldOverlay.isObscured.value != next) {
      PrivacyShieldOverlay.isObscured.value = next;
    }
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _security.effectiveProtected.addListener(_syncObscuredState);
    _security.effectiveBlur.addListener(_syncObscuredState);
    if (!kIsWeb && Platform.isLinux) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  @override
  void dispose() {
    _security.effectiveProtected.removeListener(_syncObscuredState);
    _security.effectiveBlur.removeListener(_syncObscuredState);
    if (!kIsWeb && Platform.isLinux) {
      _channel.setMethodCallHandler(null);
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (!widget.enabled) return null;
    if (call.method == 'windowActiveChanged') {
      final isActive = call.arguments == true;
      if (_isFocused != isActive) {
        _isFocused = isActive;
        _syncObscuredState();
      }
    } else if (call.method == 'windowPointerChanged') {
      final isInside = call.arguments == true;
      if (_isPointerInside != isInside) {
        _isPointerInside = isInside;
        if (_security.effectiveProtected.value) {
          _syncObscuredState();
        }
      }
    }
    return null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.enabled) return;
    final focused = state == AppLifecycleState.resumed;
    if (_isFocused != focused) {
      _isFocused = focused;
      _syncObscuredState();
    }
  }

  @override
  Widget build(BuildContext context) {
    final obscure = _shouldObscure;
    if (!obscure) {
      return widget.child;
    }

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned.fill(
          child: AbsorbPointer(
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: ColoredBox(
                  color: cs.surface.withValues(alpha: isDark ? 0.35 : 0.28),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
