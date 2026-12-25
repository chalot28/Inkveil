import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/auth_service.dart';
import '../providers/theme_provider.dart';

enum _AuthMode { login, register, verifyOtp, forgotPassword, resetPassword }

class LoginScreen extends StatefulWidget {
  final ThemeProvider themeProvider;

  const LoginScreen({super.key, required this.themeProvider});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with SingleTickerProviderStateMixin {
  final AuthService _authService = AuthService();
  final _usernameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _otpController = TextEditingController();
  final _newPasswordController = TextEditingController();

  _AuthMode _mode = _AuthMode.login;
  bool _isLoading = false;
  bool _obscurePassword = true;
  String? _errorMessage;
  String? _infoMessage;
  String? _pendingEmail;
  String? _pendingPassword;
  int _resendCooldown = 0;
  Timer? _cooldownTimer;

  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 280),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeIn,
    );
    _animationController.forward();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _animationController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _otpController.dispose();
    _newPasswordController.dispose();
    super.dispose();
  }

  void _startCooldown([int seconds = 60]) {
    _cooldownTimer?.cancel();
    setState(() => _resendCooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendCooldown <= 1) {
        timer.cancel();
        setState(() => _resendCooldown = 0);
      } else {
        setState(() => _resendCooldown -= 1);
      }
    });
  }

  void _switchMode(_AuthMode next, {String? info, String? error}) {
    setState(() {
      _mode = next;
      _infoMessage = info;
      _errorMessage = error;
      _animationController.reset();
      _animationController.forward();
    });
  }

  Future<void> _handleSubmit() async {
    switch (_mode) {
      case _AuthMode.login:
        await _handleLogin();
      case _AuthMode.register:
        await _handleRegister();
      case _AuthMode.verifyOtp:
        await _handleVerifyOtp();
      case _AuthMode.forgotPassword:
        await _handleForgotPassword();
      case _AuthMode.resetPassword:
        await _handleResetPassword();
    }
  }

  Future<void> _handleLogin() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'Vui lòng nhập đầy đủ thông tin.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final success = await _authService.login(username, password);
    if (!mounted) return;

    if (success) {
      Navigator.of(context).pop(true);
      return;
    }

    setState(() => _isLoading = false);

    if (_authService.requiresOtpVerification) {
      _pendingEmail = _authService.pendingOtpEmail ?? _emailController.text.trim();
      _pendingPassword = password;
      _emailController.text = _pendingEmail ?? '';
      _otpController.clear();
      _switchMode(
        _AuthMode.verifyOtp,
        info: 'Tài khoản chưa xác minh Gmail. Vui lòng nhập mã OTP 6 số.',
      );
      return;
    }

    setState(() {
      _errorMessage = _authService.lastAuthError ??
          'Đăng nhập thất bại. Vui lòng kiểm tra lại.';
    });
  }

  Future<void> _handleRegister() async {
    final username = _usernameController.text.trim();
    final email = _emailController.text.trim().toLowerCase();
    final password = _passwordController.text;

    if (username.isEmpty || email.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'Vui lòng nhập đầy đủ tên đăng nhập, Gmail và mật khẩu.');
      return;
    }
    if (!AuthService.isValidGmail(email)) {
      setState(() => _errorMessage = 'Chỉ chấp nhận địa chỉ Gmail (@gmail.com).');
      return;
    }
    if (password.length < 8) {
      setState(() => _errorMessage = 'Mật khẩu phải dài tối thiểu 8 ký tự.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final success = await _authService.register(username, password, email: email);
    if (!mounted) return;

    if (success) {
      Navigator.of(context).pop(true);
      return;
    }

    setState(() => _isLoading = false);

    if (_authService.requiresOtpVerification) {
      _pendingEmail = _authService.pendingOtpEmail ?? email;
      _pendingPassword = password;
      _otpController.clear();
      _startCooldown(60);
      _switchMode(
        _AuthMode.verifyOtp,
        info: _authService.lastAuthError ??
            'Đã gửi mã OTP 6 số đến $_pendingEmail.',
      );
      return;
    }

    setState(() {
      _errorMessage = _authService.lastAuthError ??
          'Đăng ký thất bại. Tên đăng nhập hoặc Gmail có thể đã tồn tại.';
    });
  }

  Future<void> _handleVerifyOtp() async {
    final email = (_pendingEmail ?? _emailController.text).trim().toLowerCase();
    final code = _otpController.text.trim();

    if (!AuthService.isValidGmail(email)) {
      setState(() => _errorMessage = 'Vui lòng nhập địa chỉ Gmail hợp lệ.');
      return;
    }
    if (code.length != 6) {
      setState(() => _errorMessage = 'Vui lòng nhập đúng mã OTP gồm 6 chữ số.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final ok = await _authService.verifyEmailOtp(
      email: email,
      code: code,
      password: _pendingPassword,
    );
    if (!mounted) return;

    if (ok) {
      Navigator.of(context).pop(true);
      return;
    }

    setState(() {
      _isLoading = false;
      _errorMessage = _authService.lastAuthError ?? 'Mã OTP không đúng hoặc đã hết hạn.';
    });
  }

  Future<void> _handleResendOtp({String purpose = 'verify_email'}) async {
    if (_resendCooldown > 0 || _isLoading) return;
    final email = (_pendingEmail ?? _emailController.text).trim().toLowerCase();
    if (!AuthService.isValidGmail(email)) {
      setState(() => _errorMessage = 'Chỉ chấp nhận địa chỉ Gmail (@gmail.com).');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final ok = await _authService.resendEmailOtp(email: email, purpose: purpose);
    if (!mounted) return;

    setState(() {
      _isLoading = false;
      if (ok) {
        _infoMessage = 'Đã gửi lại mã OTP mới đến $email.';
        _startCooldown(60);
      } else {
        _errorMessage = _authService.lastAuthError ?? 'Không thể gửi lại mã OTP.';
      }
    });
  }

  Future<void> _handleForgotPassword() async {
    final email = _emailController.text.trim().toLowerCase();
    if (!AuthService.isValidGmail(email)) {
      setState(() => _errorMessage = 'Chỉ chấp nhận địa chỉ Gmail (@gmail.com).');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final ok = await _authService.forgotPassword(email);
    if (!mounted) return;

    setState(() => _isLoading = false);
    if (ok) {
      _pendingEmail = email;
      _otpController.clear();
      _newPasswordController.clear();
      _startCooldown(60);
      _switchMode(
        _AuthMode.resetPassword,
        info: 'Nếu Gmail đã đăng ký, mã OTP 6 số đã được gửi.',
      );
    } else {
      setState(() {
        _errorMessage = _authService.lastAuthError ?? 'Không thể gửi mã OTP lúc này.';
      });
    }
  }

  Future<void> _handleResetPassword() async {
    final email = (_pendingEmail ?? _emailController.text).trim().toLowerCase();
    final code = _otpController.text.trim();
    final newPassword = _newPasswordController.text;

    if (code.length != 6) {
      setState(() => _errorMessage = 'Mã OTP phải gồm đúng 6 chữ số.');
      return;
    }
    if (newPassword.length < 8) {
      setState(() => _errorMessage = 'Mật khẩu mới phải dài tối thiểu 8 ký tự.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final ok = await _authService.resetPassword(
      email: email,
      code: code,
      newPassword: newPassword,
    );
    if (!mounted) return;

    setState(() => _isLoading = false);
    if (ok) {
      _passwordController.text = newPassword;
      _switchMode(
        _AuthMode.login,
        info: 'Đặt lại mật khẩu thành công. Bạn có thể đăng nhập ngay.',
      );
    } else {
      setState(() {
        _errorMessage = _authService.lastAuthError ?? 'Không thể đặt lại mật khẩu.';
      });
    }
  }

  InputDecoration _inputDecoration(
    ThemeData theme,
    bool isDark, {
    required String label,
    required IconData icon,
    String? helperText,
    Widget? suffixIcon,
  }) {
    final cs = theme.colorScheme;
    return InputDecoration(
      labelText: label,
      helperText: helperText,
      prefixIcon: Icon(icon, size: 20),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: cs.surfaceContainerHighest.withValues(alpha: isDark ? 0.4 : 0.55),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: cs.primary, width: 1.5),
      ),
    );
  }

  String get _title {
    switch (_mode) {
      case _AuthMode.login:
        return 'Đăng Nhập';
      case _AuthMode.register:
        return 'Đăng Ký';
      case _AuthMode.verifyOtp:
        return 'Xác Minh Gmail';
      case _AuthMode.forgotPassword:
        return 'Quên Mật Khẩu';
      case _AuthMode.resetPassword:
        return 'Đặt Lại Mật Khẩu';
    }
  }

  String get _subtitle {
    switch (_mode) {
      case _AuthMode.login:
        return 'Chào mừng trở lại!';
      case _AuthMode.register:
        return 'Chỉ nhận tài khoản @gmail.com';
      case _AuthMode.verifyOtp:
        return 'Nhập mã 6 số đã gửi đến ${_pendingEmail ?? "Gmail của bạn"}';
      case _AuthMode.forgotPassword:
        return 'Nhập Gmail đã đăng ký để nhận mã OTP';
      case _AuthMode.resetPassword:
        return 'Nhập mã OTP và mật khẩu mới';
    }
  }

  String get _submitLabel {
    switch (_mode) {
      case _AuthMode.login:
        return 'Đăng Nhập';
      case _AuthMode.register:
        return 'Đăng Ký';
      case _AuthMode.verifyOtp:
        return 'Xác Minh OTP';
      case _AuthMode.forgotPassword:
        return 'Gửi Mã OTP';
      case _AuthMode.resetPassword:
        return 'Xác Nhận Đổi Mật Khẩu';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Stack(
        children: [
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: FadeTransition(
                    opacity: _fadeAnimation,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: _mode == _AuthMode.verifyOtp ||
                                  _mode == _AuthMode.resetPassword
                              ? Container(
                                  width: 68,
                                  height: 68,
                                  decoration: BoxDecoration(
                                    color: cs.primaryContainer,
                                    borderRadius: BorderRadius.circular(22),
                                  ),
                                  child: Icon(
                                    Icons.mark_email_read_rounded,
                                    size: 34,
                                    color: cs.onPrimaryContainer,
                                  ),
                                )
                              : Image.asset(
                                  isDark
                                      ? 'assets/icon/inkveil_logo_color.png'
                                      : 'assets/icon/inkveil_logo_color_light.png',
                                  width: 72,
                                  height: 72,
                                  fit: BoxFit.contain,
                                  filterQuality: FilterQuality.high,
                                ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          _title,
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                            letterSpacing: -0.3,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _subtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 28),
                        Container(
                          padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainer,
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(
                              color: cs.outlineVariant.withValues(alpha: 0.28),
                              width: 0.8,
                            ),
                          ),
                          child: Column(
                            children: [
                              ..._buildFormFields(theme, isDark),
                              if (_infoMessage != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Text(
                                    _infoMessage!,
                                    style: TextStyle(
                                      color: cs.primary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              if (_errorMessage != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Text(
                                    _errorMessage!,
                                    style: TextStyle(
                                      color: cs.error,
                                      fontSize: 13,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              const SizedBox(height: 20),
                              SizedBox(
                                width: double.infinity,
                                height: 50,
                                child: FilledButton(
                                  onPressed: _isLoading ? null : _handleSubmit,
                                  style: FilledButton.styleFrom(
                                    shape: const StadiumBorder(),
                                    elevation: 0,
                                  ),
                                  child: _isLoading
                                      ? SizedBox(
                                          height: 20,
                                          width: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: cs.onPrimary,
                                          ),
                                        )
                                      : Text(
                                          _submitLabel,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                ),
                              ),
                              if (_mode == _AuthMode.verifyOtp || _mode == _AuthMode.resetPassword)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: TextButton(
                                    onPressed: (_resendCooldown > 0 || _isLoading)
                                        ? null
                                        : () => _handleResendOtp(
                                              purpose: _mode == _AuthMode.resetPassword
                                                  ? 'reset_password'
                                                  : 'verify_email',
                                            ),
                                    child: Text(
                                      _resendCooldown > 0
                                          ? 'Gửi lại mã sau ${_resendCooldown}s'
                                          : 'Gửi lại mã OTP',
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _buildFooter(theme),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 12,
            left: 16,
            child: IconButton.filledTonal(
              tooltip: 'Quay lại',
              icon: const Icon(Icons.arrow_back_rounded, size: 20),
              onPressed: () {
                if (_mode != _AuthMode.login && _mode != _AuthMode.register) {
                  _switchMode(_AuthMode.login);
                } else {
                  Navigator.of(context).pop();
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildFormFields(ThemeData theme, bool isDark) {
    final passwordSuffix = IconButton(
      icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
      onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
    );

    switch (_mode) {
      case _AuthMode.login:
        return [
          TextField(
            controller: _usernameController,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Tên đăng nhập hoặc Gmail',
              icon: Icons.person_outline,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Mật khẩu',
              icon: Icons.lock_outline,
              suffixIcon: passwordSuffix,
            ),
            onSubmitted: (_) => _handleSubmit(),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () {
                _errorMessage = null;
                _infoMessage = null;
                _switchMode(_AuthMode.forgotPassword);
              },
              child: const Text('Quên mật khẩu?'),
            ),
          ),
        ];

      case _AuthMode.register:
        return [
          TextField(
            controller: _usernameController,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Tên đăng nhập',
              icon: Icons.person_outline,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Gmail',
              icon: Icons.email_outlined,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Mật khẩu',
              icon: Icons.lock_outline,
              suffixIcon: passwordSuffix,
            ),
            onSubmitted: (_) => _handleSubmit(),
          ),
        ];

      case _AuthMode.verifyOtp:
        return [
          if (_pendingEmail == null || _pendingEmail!.isEmpty) ...[
            TextField(
              controller: _emailController,
              keyboardType: TextInputType.emailAddress,
              decoration: _inputDecoration(
                theme,
                isDark,
                label: 'Gmail',
                icon: Icons.email_outlined,
              ),
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _otpController,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              letterSpacing: 8,
            ),
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Mã OTP 6 chữ số',
              icon: Icons.pin_outlined,
            ).copyWith(counterText: ''),
            onSubmitted: (_) => _handleSubmit(),
          ),
        ];

      case _AuthMode.forgotPassword:
        return [
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Gmail đã đăng ký',
              icon: Icons.email_outlined,
            ),
            onSubmitted: (_) => _handleSubmit(),
          ),
        ];

      case _AuthMode.resetPassword:
        return [
          TextField(
            controller: _otpController,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              letterSpacing: 8,
            ),
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Mã OTP 6 chữ số',
              icon: Icons.pin_outlined,
            ).copyWith(counterText: ''),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _newPasswordController,
            obscureText: _obscurePassword,
            decoration: _inputDecoration(
              theme,
              isDark,
              label: 'Mật khẩu mới',
              icon: Icons.lock_reset_outlined,
              suffixIcon: passwordSuffix,
            ),
            onSubmitted: (_) => _handleSubmit(),
          ),
        ];
    }
  }

  Widget _buildFooter(ThemeData theme) {
    if (_mode == _AuthMode.login) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'Chưa có tài khoản?',
            style: TextStyle(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
              fontSize: 15,
            ),
          ),
          TextButton(
            onPressed: () => _switchMode(_AuthMode.register),
            child: Text(
              'Đăng ký ngay',
              style: TextStyle(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.bold,
                fontSize: 15,
              ),
            ),
          ),
        ],
      );
    }

    return Center(
      child: TextButton(
        onPressed: () => _switchMode(_AuthMode.login),
        child: Text(
          'Quay lại Đăng nhập',
          style: TextStyle(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.bold,
            fontSize: 15,
          ),
        ),
      ),
    );
  }
}
