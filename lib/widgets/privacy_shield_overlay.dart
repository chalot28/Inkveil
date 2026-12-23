import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Banking-app-style privacy blur overlay.
///
/// Immediately obscures the entire app with a frosted blur when the app loses
/// focus or moves to the background (`inactive`, `hidden`, `paused`), and on
/// Linux listens directly to GTK's `notify::is-active` signal via
/// `MethodChannel('inkveil/screen_security')` so region-select screenshot UIs,
/// `Alt+Tab`, `Alt+Space`, Activities, or any external overlay trigger the blur
/// immediately across GNOME/KDE/XFCE/Sway/Hyprland (X11 & Wayland).
class PrivacyShieldOverlay extends StatefulWidget {
  final Widget child;
  final bool enabled;

  const PrivacyShieldOverlay({
    super.key,
    required this.child,
    this.enabled = true,
  });

  @override
  State<PrivacyShieldOverlay> createState() => _PrivacyShieldOverlayState();
}

class _PrivacyShieldOverlayState extends State<PrivacyShieldOverlay>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel('inkveil/screen_security');
  bool _isObscured = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb && Platform.isLinux) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  @override
  void dispose() {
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
      final shouldObscure = !isActive;
      if (shouldObscure != _isObscured && mounted) {
        setState(() => _isObscured = shouldObscure);
      }
    }
    return null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.enabled) return;
    final shouldObscure = state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused;
    if (shouldObscure != _isObscured && mounted) {
      setState(() => _isObscured = shouldObscure);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || !_isObscured) {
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
