import 'dart:io';
import 'package:flutter/material.dart';
import '../services/update_service.dart';
import '../theme/m3e_tokens.dart';

/// Material 3 Expressive dialog guiding users through verified automatic updates.
class UpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const UpdateDialog({super.key, required this.info});

  static Future<void> show(BuildContext context, AppUpdateInfo info) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(info: info),
    );
  }

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  final UpdateService _service = UpdateService();
  bool _isWorking = false;
  double? _progress;
  String? _statusText;
  String? _errorText;
  bool _finished = false;
  bool _shouldExit = false;

  Future<void> _startUpdate() async {
    setState(() {
      _isWorking = true;
      _errorText = null;
      _progress = 0;
      _statusText = 'Đang kết nối GitHub Releases...';
    });

    try {
      final filePath = await _service.downloadAndVerify(
        widget.info,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
        onStatus: (s) {
          if (!mounted) return;
          setState(() => _statusText = s);
        },
      );

      if (!mounted) return;
      setState(() {
        _statusText = 'Đang cài đặt bản cập nhật...';
        _progress = null;
      });

      final result = await _service.installUpdate(widget.info, filePath);
      if (!mounted) return;
      setState(() {
        _isWorking = false;
        _finished = true;
        _shouldExit = result.shouldExitApp;
        _statusText = result.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isWorking = false;
        _errorText = e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final info = widget.info;

    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
      ),
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.system_update_rounded,
              color: cs.onPrimaryContainer,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Có bản cập nhật mới',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  'v${UpdateService.currentVersion} → ${info.tagName}'
                  '${info.formattedSize.isNotEmpty ? ' • ${info.formattedSize}' : ''}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (info.expectedSha256 != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    const Icon(Icons.verified_user_rounded, size: 15, color: M3ETokens.vaultSafeEmerald),
                    const SizedBox(width: 6),
                    Text(
                      'Tự động xác minh chữ ký toàn vẹn SHA-256',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: M3ETokens.vaultSafeEmerald,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            if (!_isWorking && !_finished)
              Flexible(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      info.releaseNotes.isEmpty
                          ? 'Đã có phiên bản ${info.tagName} với các cải tiến và bản sửa lỗi mới.'
                          : info.releaseNotes,
                      style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                    ),
                  ),
                ),
              ),
            if (_isWorking) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: _progress,
                borderRadius: BorderRadius.circular(999),
              ),
              const SizedBox(height: 10),
              Text(
                _statusText ?? 'Đang xử lý...',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (_finished && _statusText != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: M3ETokens.vaultSafeEmerald.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _statusText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _errorText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onErrorContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_isWorking && !_finished) ...[
          TextButton(
            onPressed: () async {
              await _service.skipVersion(info.version);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Bỏ qua bản này'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Để sau'),
          ),
          FilledButton(
            onPressed: _startUpdate,
            child: Text(_errorText != null ? 'Thử lại' : 'Cập nhật ngay'),
          ),
        ],
        if (_finished)
          FilledButton(
            onPressed: () {
              if (_shouldExit) {
                exit(0);
              } else {
                Navigator.pop(context);
              }
            },
            child: Text(_shouldExit ? 'Đóng app để cài đặt' : 'Xong'),
          ),
      ],
    );
  }
}
