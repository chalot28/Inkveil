import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/vault_pin_service.dart';
import '../theme/m3e_tokens.dart';

enum _PinDialogMode { create, confirm, verify }

/// Material 3 Expressive PIN dialog supporting both touch keypad and desktop
/// physical keyboard input (0–9, Backspace, Escape).
class VaultPinDialog extends StatefulWidget {
  final VaultPinService pinService;
  final bool isSetup;
  final int pinLength;

  const VaultPinDialog._({
    required this.pinService,
    required this.isSetup,
    this.pinLength = 6,
  });

  /// Prompts the user to create and confirm a new Vault PIN.
  /// Returns `true` if the PIN was saved successfully.
  static Future<bool> showCreate(
    BuildContext context, {
    required VaultPinService pinService,
    int pinLength = 6,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (_) => VaultPinDialog._(
        pinService: pinService,
        isSetup: true,
        pinLength: pinLength,
      ),
    );
    return result == true;
  }

  /// Prompts the user to verify an existing Vault PIN.
  /// Returns `true` if the entered PIN matches.
  static Future<bool> showVerify(
    BuildContext context, {
    required VaultPinService pinService,
    int pinLength = 6,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (_) => VaultPinDialog._(
        pinService: pinService,
        isSetup: false,
        pinLength: pinLength,
      ),
    );
    return result == true;
  }

  @override
  State<VaultPinDialog> createState() => _VaultPinDialogState();
}

class _VaultPinDialogState extends State<VaultPinDialog> {
  final FocusNode _keyboardFocusNode = FocusNode();
  late _PinDialogMode _mode;
  String _input = '';
  String _firstPin = '';
  String? _errorText;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.isSetup ? _PinDialogMode.create : _PinDialogMode.verify;
  }

  @override
  void dispose() {
    _input = '';
    _firstPin = '';
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  String get _title {
    switch (_mode) {
      case _PinDialogMode.create:
        return 'Tạo mã PIN Veil Keep';
      case _PinDialogMode.confirm:
        return 'Xác nhận mã PIN';
      case _PinDialogMode.verify:
        return 'Nhập mã PIN Veil Keep';
    }
  }

  String get _subtitle {
    switch (_mode) {
      case _PinDialogMode.create:
        return 'Đặt ${widget.pinLength} chữ số để bảo vệ Veil Keep trên thiết bị này';
      case _PinDialogMode.confirm:
        return 'Nhập lại mã PIN vừa tạo để xác nhận';
      case _PinDialogMode.verify:
        return 'Nhập ${widget.pinLength} chữ số để mở khóa Veil Keep';
    }
  }

  void _onDigit(String digit) {
    if (_isBusy || _input.length >= widget.pinLength) return;
    setState(() {
      _errorText = null;
      _input += digit;
    });
    if (_input.length == widget.pinLength) {
      _handleComplete();
    }
  }

  void _onBackspace() {
    if (_isBusy || _input.isEmpty) return;
    setState(() {
      _errorText = null;
      _input = _input.substring(0, _input.length - 1);
    });
  }

  Future<void> _handleComplete() async {
    if (_mode == _PinDialogMode.create) {
      setState(() {
        _firstPin = _input;
        _input = '';
        _mode = _PinDialogMode.confirm;
      });
      return;
    }

    if (_mode == _PinDialogMode.confirm) {
      if (_input != _firstPin) {
        setState(() {
          _errorText = 'Mã PIN không khớp. Vui lòng thử lại.';
          _input = '';
        });
        return;
      }
      setState(() => _isBusy = true);
      try {
        final pinToSave = _input;
        _input = '';
        _firstPin = '';
        await widget.pinService.setPin(pinToSave);
        if (mounted) Navigator.pop(context, true);
      } catch (e) {
        if (mounted) {
          setState(() {
            _isBusy = false;
            _errorText = 'Không thể lưu mã PIN: $e';
            _input = '';
          });
        }
      }
      return;
    }

    // Verify mode
    setState(() => _isBusy = true);
    final candidate = _input;
    _input = '';
    final ok = await widget.pinService.verifyPin(candidate);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _isBusy = false;
        _errorText = 'Mã PIN không đúng. Vui lòng thử lại.';
        _input = '';
      });
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.delete) {
      _onBackspace();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      Navigator.pop(context, false);
      return KeyEventResult.handled;
    }
    final char = event.character;
    if (char != null && char.length == 1 && RegExp(r'^\d$').hasMatch(char)) {
      _onDigit(char);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Focus(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Dialog(
        backgroundColor: cs.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(M3ETokens.bottomSheetRadius),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.pin_rounded,
                    color: cs.onPrimaryContainer,
                    size: 26,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  _subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                // PIN dots indicator
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(widget.pinLength, (i) {
                    final filled = i < _input.length;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      width: filled ? 14 : 12,
                      height: filled ? 14 : 12,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: filled ? cs.primary : Colors.transparent,
                        border: Border.all(
                          color: _errorText != null
                              ? cs.error
                              : (filled ? cs.primary : cs.outline),
                          width: 1.6,
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 20,
                  child: _isBusy
                      ? Center(
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: cs.primary,
                            ),
                          ),
                        )
                      : (_errorText != null
                          ? Text(
                              _errorText!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.error,
                                fontWeight: FontWeight.w600,
                              ),
                              textAlign: TextAlign.center,
                            )
                          : null),
                ),
                const SizedBox(height: 10),
                // Semantics-isolated numeric keypad (no IME, no ripple)
                ExcludeSemantics(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildKeypadRow(const ['1', '2', '3'], cs),
                      const SizedBox(height: 10),
                      _buildKeypadRow(const ['4', '5', '6'], cs),
                      const SizedBox(height: 10),
                      _buildKeypadRow(const ['7', '8', '9'], cs),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          SizedBox(
                            width: 64,
                            height: 52,
                            child: TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              style: TextButton.styleFrom(
                                shape: const StadiumBorder(),
                              ),
                              child: Text(
                                'Hủy',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          _buildDigitButton('0', cs),
                          SizedBox(
                            width: 64,
                            height: 52,
                            child: IconButton(
                              onPressed:
                                  _isBusy || _input.isEmpty ? null : _onBackspace,
                              icon: Icon(
                                Icons.backspace_outlined,
                                size: 20,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeypadRow(List<String> digits, ColorScheme cs) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: digits.map((d) => _buildDigitButton(d, cs)).toList(),
    );
  }

  Widget _buildDigitButton(String digit, ColorScheme cs) {
    // No ripple/hover highlight so shoulder-surfing or video capture cannot
    // tell which key was pressed; handled purely in-memory without OS IME.
    return SizedBox(
      width: 64,
      height: 52,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _isBusy ? null : (_) => _onDigit(digit),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Center(
            child: Text(
              digit,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
