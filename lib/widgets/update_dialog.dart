import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../services/update_service.dart';
import '../theme/m3e_tokens.dart';

/// Material 3 Expressive modal bottom sheet guiding users through verified
/// per-OS updates (WinSparkle on Windows, Android OTA, Linux package installer).
class UpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const UpdateDialog({super.key, required this.info});

  static Future<void> show(BuildContext context, AppUpdateInfo info) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => UpdateDialog(info: info),
    );
  }

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  final UpdateService _service = UpdateService();
  StreamSubscription<UpdateProgressEvent>? _subscription;

  UpdateStage _stage = UpdateStage.idle;
  double? _progress;
  String _statusText = '';
  String? _errorText;
  String _bytesLabel = '';
  String _speedLabel = '';
  String _etaLabel = '';
  bool _shouldExit = false;

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  String _extractMarkdownNotes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Đã có phiên bản **${widget.info.tagName}** với các cải tiến hiệu năng và bản sửa lỗi mới.';
    }
    final lines = <String>[];
    for (final line in trimmed.split('\n')) {
      final l = line.trim();
      if (l.startsWith('### Android') ||
          l.startsWith('### Windows') ||
          l.startsWith('### Linux') ||
          l.startsWith('### Verify Checksums') ||
          l.startsWith('|')) {
        break;
      }
      if (l.toLowerCase().contains('cross-platform release built and verified')) {
        continue;
      }
      if (l.startsWith('## Inkveil ')) continue;
      lines.add(line);
    }
    final cleaned = lines.join('\n').trim();
    if (cleaned.isEmpty) {
      return 'Đã có phiên bản **${widget.info.tagName}** với các cải tiến hiệu năng và bản sửa lỗi mới.';
    }
    return cleaned;
  }

  void _startUpdate() {
    setState(() {
      _stage = UpdateStage.downloading;
      _progress = 0;
      _errorText = null;
      _statusText = 'Đang chuẩn bị tải bản cập nhật...';
      _bytesLabel = '';
      _speedLabel = '';
      _etaLabel = '';
    });

    _subscription?.cancel();
    _subscription = _service.performUpdate(widget.info).listen(
      (event) {
        if (!mounted) return;
        setState(() {
          _stage = event.stage;
          _progress = event.progress;
          _statusText = event.message;
          _bytesLabel = event.bytesLabel;
          _speedLabel = event.speedLabel;
          _etaLabel = event.etaLabel;
          _shouldExit = event.shouldExitApp;
          if (event.stage == UpdateStage.error ||
              event.stage == UpdateStage.needsPermission) {
            _errorText = event.message;
          }
        });
      },
      onError: (Object err) {
        if (!mounted) return;
        setState(() {
          _stage = UpdateStage.error;
          _errorText = err.toString().replaceFirst('Bad state: ', '');
        });
      },
    );
  }

  Future<void> _cancelUpdate() async {
    await _service.cancelActiveUpdate();
    await _subscription?.cancel();
    _subscription = null;
    if (!mounted) return;
    setState(() {
      _stage = UpdateStage.canceled;
      _progress = null;
      _speedLabel = '';
      _etaLabel = '';
      _statusText = 'Đã hủy tải bản cập nhật.';
    });
  }

  bool get _isWorking =>
      _stage == UpdateStage.downloading ||
      _stage == UpdateStage.verifying ||
      _stage == UpdateStage.installing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final info = widget.info;

    return PopScope(
      canPop: !_isWorking,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.35),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Drag handle
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),

            // Header
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    Icons.system_update_rounded,
                    color: cs.onPrimaryContainer,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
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
                      const SizedBox(height: 2),
                      Text(
                        'v${UpdateService.currentVersion} → ${info.tagName}'
                        '${info.formattedSize.isNotEmpty ? ' • ${info.formattedSize}' : ''}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Mở trang GitHub Release',
                  onPressed: () => _service.openReleasePage(info.htmlUrl),
                  icon: Icon(
                    Icons.open_in_new_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),

            // Badges row
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _InfoChip(
                  icon: Icons.bolt_rounded,
                  label: UpdateService.platformEngineLabel,
                  color: cs.primary,
                ),
                if (info.expectedSha256 != null)
                  const _InfoChip(
                    icon: Icons.verified_user_rounded,
                    label: 'SHA-256 đã xác minh',
                    color: M3ETokens.vaultSafeEmerald,
                  )
                else
                  _InfoChip(
                    icon: Icons.shield_outlined,
                    label: 'Chưa có checksum SHA-256',
                    color: cs.tertiary,
                  ),
              ],
            ),

            const SizedBox(height: 14),

            // Changelog (Markdown) when not actively downloading/completed
            if (!_isWorking && _stage != UpdateStage.completed)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: SingleChildScrollView(
                    child: MarkdownBody(
                      data: _extractMarkdownNotes(info.releaseNotes),
                      selectable: false,
                      onTapLink: (_, href, _) {
                        if (href != null) _service.openReleasePage(href);
                      },
                      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                        p: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                        listBullet: theme.textTheme.bodySmall,
                        h3: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // Live Download / Verify / Install progress panel
            if (_isWorking) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            _statusText,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (_progress != null)
                          Text(
                            '${(_progress! * 100).round()}%',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: _progress,
                      minHeight: 7,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    if (_bytesLabel.isNotEmpty ||
                        _speedLabel.isNotEmpty ||
                        _etaLabel.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (_bytesLabel.isNotEmpty)
                            Text(
                              _bytesLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          const Spacer(),
                          Text(
                            [
                              if (_speedLabel.isNotEmpty) _speedLabel,
                              if (_etaLabel.isNotEmpty) _etaLabel,
                            ].join(' • '),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],

            // Completed card
            if (_stage == UpdateStage.completed) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: M3ETokens.vaultSafeEmerald.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: M3ETokens.vaultSafeEmerald,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _statusText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurface,
                          fontWeight: FontWeight.w600,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Error / permission card
            if (_errorText != null &&
                (_stage == UpdateStage.error ||
                    _stage == UpdateStage.needsPermission)) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _stage == UpdateStage.needsPermission
                          ? Icons.admin_panel_settings_outlined
                          : Icons.error_outline_rounded,
                      size: 18,
                      color: cs.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onErrorContainer,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (_stage == UpdateStage.canceled) ...[
              const SizedBox(height: 10),
              Text(
                _statusText,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],

            const SizedBox(height: 18),

            // Actions
            if (_isWorking)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_stage == UpdateStage.downloading)
                    OutlinedButton.icon(
                      onPressed: _cancelUpdate,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      label: const Text('Hủy tải'),
                    ),
                ],
              )
            else if (_stage == UpdateStage.completed)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (!_shouldExit)
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Đóng'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      if (_shouldExit) {
                        exit(0);
                      } else {
                        Navigator.pop(context);
                      }
                    },
                    child: Text(_shouldExit ? 'Đóng & hoàn tất' : 'Xong'),
                  ),
                ],
              )
            else
              Row(
                children: [
                  TextButton(
                    onPressed: () async {
                      await _service.skipVersion(info.version);
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: const Text('Bỏ qua bản này'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Để sau'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _startUpdate,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(
                      _stage == UpdateStage.error ||
                              _stage == UpdateStage.needsPermission ||
                              _stage == UpdateStage.canceled
                          ? 'Thử lại'
                          : 'Cập nhật ngay',
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
