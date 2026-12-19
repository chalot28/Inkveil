import 'package:flutter/material.dart';
import '../models/vault_item.dart';
import '../services/vault_service.dart';
import '../widgets/app_snackbar.dart';

/// Dialog for adding or editing vault item
class AddVaultItemDialog extends StatefulWidget {
  final VaultService vaultService;
  final VoidCallback onSaved;
  final VaultItem? initialItem;

  const AddVaultItemDialog({
    super.key,
    required this.vaultService,
    required this.onSaved,
    this.initialItem,
  });

  @override
  State<AddVaultItemDialog> createState() => _AddVaultItemDialogState();
}

class _AddVaultItemDialogState extends State<AddVaultItemDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _notesController;
  bool _isSaving = false;
  bool _passwordVisible = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initialItem?.title);
    _usernameController = TextEditingController(text: widget.initialItem?.username);
    _passwordController = TextEditingController(text: widget.initialItem?.password);
    _notesController = TextEditingController(text: widget.initialItem?.notes);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);

    try {
      final item = widget.initialItem != null
          ? widget.initialItem!.copyWith(
              title: _titleController.text.trim(),
              username: _usernameController.text.trim(),
              password: _passwordController.text,
              notes: _notesController.text.trim(),
            )
          : VaultItem(
              title: _titleController.text.trim(),
              username: _usernameController.text.trim(),
              password: _passwordController.text,
              notes: _notesController.text.trim(),
            );

      await widget.vaultService.saveItem(item);
      widget.onSaved();
      
      if (mounted) {
        Navigator.pop(context);
        AppSnackBar.success(
          context, 
          widget.initialItem != null ? 'Đã cập nhật' : 'Đã thêm mục mới'
        );
      }
    } catch (e) {
      setState(() => _isSaving = false);
      if (mounted) {
        AppSnackBar.error(context, 'Lỗi: $e');
      }
    }
  }

  void _generatePassword() {
    // Simple password generator
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#\$%^&*';
    final random = DateTime.now().millisecondsSinceEpoch;
    final password = List.generate(
      16,
      (index) => chars[(random + index) % chars.length],
    ).join();
    
    _passwordController.text = password;
    setState(() => _passwordVisible = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEditing = widget.initialItem != null;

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
                  Icon(
                    isEditing ? Icons.edit_note_outlined : Icons.add_circle_outline, 
                    color: theme.colorScheme.onPrimaryContainer
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      isEditing ? 'Chỉnh sửa mục' : 'Thêm mục mới',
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

            // Form
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Form(
                  key: _formKey,
                  child: Column(
                    children: [
                      // Title
                      TextFormField(
                        controller: _titleController,
                        decoration: InputDecoration(
                          labelText: 'Tiêu đề *',
                          hintText: 'VD: Gmail, Facebook...',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          prefixIcon: Icon(Icons.title_outlined, color: theme.colorScheme.primary),
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Vui lòng nhập tiêu đề';
                          }
                          return null;
                        },
                        autofocus: !isEditing,
                      ),
                      const SizedBox(height: 16),

                      // Username
                      TextFormField(
                        controller: _usernameController,
                        decoration: InputDecoration(
                          labelText: 'Username/Email *',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          prefixIcon: Icon(Icons.person_outline, color: theme.colorScheme.primary),
                        ),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Vui lòng nhập username';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 16),

                      // Password
                      TextFormField(
                        controller: _passwordController,
                        obscureText: !_passwordVisible,
                        decoration: InputDecoration(
                          labelText: 'Password *',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          prefixIcon: Icon(Icons.lock_outline, color: theme.colorScheme.primary),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(Icons.autorenew, color: theme.colorScheme.primary),
                                onPressed: _generatePassword,
                                tooltip: 'Tạo mật khẩu',
                              ),
                              IconButton(
                                icon: Icon(
                                  _passwordVisible ? Icons.visibility_off : Icons.visibility,
                                  color: theme.colorScheme.primary,
                                ),
                                onPressed: () => setState(() => _passwordVisible = !_passwordVisible),
                              ),
                            ],
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return 'Vui lòng nhập mật khẩu';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 16),

                      // Notes
                      TextFormField(
                        controller: _notesController,
                        decoration: InputDecoration(
                          labelText: 'Ghi chú (tùy chọn)',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          prefixIcon: Icon(Icons.notes_outlined, color: theme.colorScheme.primary),
                        ),
                        maxLines: 3,
                      ),
                      const SizedBox(height: 24),

                      // Save button
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _isSaving ? null : _save,
                          icon: _isSaving
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: theme.colorScheme.onPrimary,
                                  ),
                                )
                              : const Icon(Icons.save),
                          label: Text(
                            _isSaving 
                              ? 'Đang lưu...' 
                              : (isEditing ? 'Cập nhật' : 'Lưu')
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
