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
  bool _installStarted = false;
  String? _downloadedPath;

  String _formatCleanNotes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Đã có phiên bản ${widget.info.tagName} với các cải tiến và bản sửa lỗi mới.';
    }
    final lines = <String>[];
    for (final line in trimmed.split('\n')) {
      final l = line.trim();
      if (l.isEmpty) continue;
      // Stop before the auto-generated platform download tables / checksums
      if (l.startsWith('### Android') ||
          l.startsWith('### Windows') ||
          l.startsWith('### Linux') ||
          l.startsWith('### Verify Checksums') ||
          l.startsWith('|')) {
        break;
      }
      if (l.startsWith('## ')) continue;
      if (l.toLowerCase().contains('cross-platform release built and verified')) {
        continue;
      }
      lines.add(l.replaceAll(RegExp(r'^[-*]\s+'), '• '));
    }
    if (lines.isEmpty) {
      return 'Đã có phiên bản ${widget.info.tagName} với các cải tiến và bản sửa lỗi mới.';
    }
    return lines.join('\n');
  }

  Future<void> _launchInstaller(String filePath) async {
    setState(() {
      _isWorking = true;
      _errorText = null;
      _statusText = 'Đang mở trình cài đặt...';
      _progress = null;
    });

    try {
      final result = await _service.installUpdate(widget.info, filePath);
      if (!mounted) return;
      setState(() {
        _isWorking = false;
        _finished = true;
        _installStarted = result.started;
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

  Future<void> _startUpdate() async {
    if (_downloadedPath != null && File(_downloadedPath!).existsSync()) {
      await _launchInstaller(_downloadedPath!);
      return;
    }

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
          final pct = (p * 100).round();
          setState(() {
            _progress = p;
            if (p < 1.0) {
              _statusText = 'Đang tải bản cập nhật... $pct%';
            }
          });
        },
        onStatus: (s) {
          if (!mounted) return;
          setState(() => _statusText = s);
        },
      );

      _downloadedPath = filePath;
      if (!mounted) return;
      await _launchInstaller(filePath);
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
                      _formatCleanNotes(info.releaseNotes),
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
        if (_finished) ...[
          if (!_shouldExit && _downloadedPath != null && Platform.isAndroid)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Đóng'),
            ),
          FilledButton(
            onPressed: () {
              if (_shouldExit) {
                exit(0);
              } else if (_downloadedPath != null && Platform.isAndroid) {
                _launchInstaller(_downloadedPath!);
              } else {
                Navigator.pop(context);
              }
            },
            child: Text(
              _shouldExit
                  ? 'Đóng app để cài đặt'
                  : (Platform.isAndroid && _downloadedPath != null
                      ? (_installStarted ? 'Cài đặt lại' : 'Cài đặt ngay')
                      : 'Xong'),
            ),
          ),
        ],
      ],
    );
  }
}
