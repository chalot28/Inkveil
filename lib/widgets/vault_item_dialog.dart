import 'dart:async';
import 'package:flutter/material.dart';
import '../models/vault_item.dart';
import '../services/clipboard_guard.dart';
import '../services/vault_service.dart';
import '../widgets/app_snackbar.dart';
import 'add_vault_item_dialog.dart';
import 'privacy_shield_overlay.dart';

/// Dialog for viewing vault item details (decrypted)
class VaultItemDialog extends StatefulWidget {
  final String itemId;
  final VaultService vaultService;
  final VoidCallback onUpdate;

  const VaultItemDialog({
    super.key,
    required this.itemId,
    required this.vaultService,
    required this.onUpdate,
  });

  @override
  State<VaultItemDialog> createState() => _VaultItemDialogState();
}

class _VaultItemDialogState extends State<VaultItemDialog> {
  VaultItem? _item;
  bool _isLoading = true;
  bool _passwordVisible = false;
  bool _notesVisible = false;
  Timer? _autoHideTimer;
  final ClipboardGuard _clipboardGuard = ClipboardGuard();
  static const Duration _autoHideDuration = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    PrivacyShieldOverlay.isObscured.addListener(_handleObscured);
    _loadItem();
  }

  @override
  void dispose() {
    _autoHideTimer?.cancel();
    PrivacyShieldOverlay.isObscured.removeListener(_handleObscured);
    super.dispose();
  }

  void _handleObscured() {
    if (PrivacyShieldOverlay.isObscured.value &&
        (_passwordVisible || _notesVisible)) {
      _hideSecrets();
    }
  }

  void _hideSecrets() {
    _autoHideTimer?.cancel();
    _autoHideTimer = null;
    if (!mounted) return;
    setState(() {
      _passwordVisible = false;
      _notesVisible = false;
    });
  }

  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    _autoHideTimer = Timer(_autoHideDuration, _hideSecrets);
  }

  Future<void> _loadItem() async {
    try {
      final item = await widget.vaultService.getItemDecrypted(widget.itemId);
      setState(() {
        _item = item;
        _isLoading = false;
      });
    } catch (e) {
      setState(() => _isLoading = false);
      if (mounted) {
        AppSnackBar.error(context, 'Lỗi giải mã: $e');
      }
    }
  }

  Future<void> _copyToClipboard(String text, String label) async {
    if (text.isEmpty) return;
    await _clipboardGuard.copySensitive(text);
    if (mounted) {
      AppSnackBar.success(context, 'Đã sao chép $label (tự xóa sau 30s)');
    }
  }

  Future<void> _deleteItem() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xác nhận xóa'),
        content: const Text('Bạn có chắc muốn xóa mục này?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      try {
        await widget.vaultService.deleteItem(widget.itemId);
        widget.onUpdate();
        if (mounted) {
          Navigator.pop(context);
          AppSnackBar.success(context, 'Đã xóa');
        }
      } catch (e) {
        if (mounted) {
          AppSnackBar.error(context, 'Lỗi xóa: $e');
        }
      }
    }
  }

  Future<void> _editItem() async {
    if (_item == null) return;
    
    await showDialog(
      context: context,
      builder: (context) => AddVaultItemDialog(
        vaultService: widget.vaultService,
        initialItem: _item,
        onSaved: () {
          _loadItem();
          widget.onUpdate();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoading) {
      return Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              const Text('Đang giải mã...'),
            ],
          ),
        ),
      );
    }

    if (_item == null) {
      return Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
              const SizedBox(height: 16),
              const Text('Không tìm thấy dữ liệu'),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Đóng'),
              ),
            ],
          ),
        ),
      );
    }

    return Dialog(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              ),
              child: Row(
                children: [
                  Icon(Icons.key, color: theme.colorScheme.onPrimaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _item!.title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        color: theme.colorScheme.onPrimaryContainer,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: theme.colorScheme.onPrimaryContainer),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            // Content
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Username
                    _buildField(
                      context,
                      'Username',
                      _item!.username,
                      Icons.person_outline,
                      () => _copyToClipboard(_item!.username, 'username'),
                    ),
                    const SizedBox(height: 16),

                    // Password
                    _buildField(
                      context,
                      'Password',
                      _passwordVisible ? _item!.password : '••••••••',
                      Icons.lock_outline,
                      () => _copyToClipboard(_item!.password, 'password'),
                      trailing: IconButton(
                        tooltip: _passwordVisible
                            ? 'Ẩn mật khẩu'
                            : 'Hiện mật khẩu (tự ẩn sau 8s)',
                        icon: Icon(
                          _passwordVisible ? Icons.visibility_off : Icons.visibility,
                          color: theme.colorScheme.primary,
                        ),
                        onPressed: () {
                          final next = !_passwordVisible;
                          setState(() => _passwordVisible = next);
                          if (next) {
                            _scheduleAutoHide();
                          } else if (!_notesVisible) {
                            _autoHideTimer?.cancel();
                          }
                        },
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Notes (masked by default for zero-trust display)
                    if (_item!.notes.isNotEmpty) ...[
                      _buildField(
                        context,
                        'Ghi chú mật',
                        _notesVisible ? _item!.notes : '••••••••',
                        Icons.notes_outlined,
                        null,
                        trailing: IconButton(
                          tooltip: _notesVisible
                              ? 'Ẩn ghi chú'
                              : 'Hiện ghi chú (tự ẩn sau 8s)',
                          icon: Icon(
                            _notesVisible ? Icons.visibility_off : Icons.visibility,
                            color: theme.colorScheme.primary,
                          ),
                          onPressed: () {
                            final next = !_notesVisible;
                            setState(() => _notesVisible = next);
                            if (next) {
                              _scheduleAutoHide();
                            } else if (!_passwordVisible) {
                              _autoHideTimer?.cancel();
                            }
                          },
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    // Actions
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _editItem,
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Chỉnh sửa'),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed: _deleteItem,
                          icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                          label: Text('Xóa', style: TextStyle(color: theme.colorScheme.error)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildField(
    BuildContext context,
    String label,
    String value,
    IconData icon,
    VoidCallback? onCopy, {
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outline),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  value,
                  style: theme.textTheme.bodyLarge,
                ),
              ),
              if (trailing != null) trailing,
              if (onCopy != null)
                IconButton(
                  icon: Icon(Icons.copy, size: 20, color: theme.colorScheme.primary),
                  onPressed: onCopy,
                  tooltip: 'Sao chép',
                ),
            ],
          ),
        ],
      ),
    );
  }
}
