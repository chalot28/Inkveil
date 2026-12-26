import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../services/update_service.dart';
import '../theme/m3e_tokens.dart';
import 'm3e_loading_indicator.dart';

/// Authentic Material 3 Expressive (M3E) modal bottom sheet for app updates.
/// Uses M3E surface hierarchy, 28px top sheet geometry, expressive typography,
/// morphing loading indicator, spring transitions, and zero technical clutter.
class UpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const UpdateDialog({super.key, required this.info});

  static Future<void> show(BuildContext context, AppUpdateInfo info) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? M3ETokens.surfaceCardDark
          : M3ETokens.surfaceCardLight,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(M3ETokens.bottomSheetRadius),
        ),
      ),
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
      return 'Cải thiện hiệu năng, độ ổn định và trải nghiệm sử dụng.';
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
    return cleaned.isEmpty
        ? 'Cải thiện hiệu năng, độ ổn định và trải nghiệm sử dụng.'
        : cleaned;
  }

  void _startUpdate() {
    setState(() {
      _stage = UpdateStage.downloading;
      _progress = 0;
      _errorText = null;
      _statusText = 'Đang tải bản cập nhật…';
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
      _statusText = 'Đã hủy tải.';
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
    final isDark = theme.brightness == Brightness.dark;
    final info = widget.info;
    final elevatedSurface = isDark
        ? M3ETokens.surfaceCardElevatedDark
        : M3ETokens.surfaceCardElevatedLight;

    return PopScope(
      canPop: !_isWorking,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
          child: AnimatedSize(
            duration: M3ETokens.springDuration,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Expressive Hero Header
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0.75, end: 1.0),
                      duration: M3ETokens.springDuration,
                      curve: M3ETokens.springCurve,
                      builder: (_, scale, child) =>
                          Transform.scale(scale: scale, child: child),
                      child: Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: _stage == UpdateStage.completed
                              ? M3ETokens.vaultSafeEmerald.withValues(alpha: 0.16)
                              : cs.primaryContainer,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Icon(
                          _stage == UpdateStage.completed
                              ? Icons.check_rounded
                              : Icons.system_update_rounded,
                          size: 27,
                          color: _stage == UpdateStage.completed
                              ? M3ETokens.vaultSafeEmerald
                              : cs.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _stage == UpdateStage.completed
                                ? 'Sẵn sàng cài đặt'
                                : 'Bản cập nhật mới',
                            style: theme.textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer.withValues(
                                    alpha: isDark ? 0.55 : 0.75,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    M3ETokens.chipPillRadius,
                                  ),
                                ),
                                child: Text(
                                  info.tagName,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: cs.onPrimaryContainer,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (info.formattedSize.isNotEmpty)
                                Text(
                                  info.formattedSize,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (_stage == UpdateStage.error ||
                        _stage == UpdateStage.needsPermission)
                      IconButton.filledTonal(
                        tooltip: 'Tải trên trình duyệt',
                        onPressed: () => _service.openReleasePage(info.htmlUrl),
                        icon: const Icon(Icons.open_in_new_rounded, size: 19),
                      ),
                  ],
                ),

                const SizedBox(height: 20),

                // Animated Body
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: _buildBody(theme, cs, elevatedSurface, info),
                ),

                const SizedBox(height: 22),

                // Expressive Action Controls
                _buildActions(theme, cs, info),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    ThemeData theme,
    ColorScheme cs,
    Color elevatedSurface,
    AppUpdateInfo info,
  ) {
    if (_stage == UpdateStage.verifying || _stage == UpdateStage.installing) {
      return Container(
        key: const ValueKey('verifying'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
        decoration: BoxDecoration(
          color: elevatedSurface,
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
        child: Row(
          children: [
            const M3ELoadingIndicator(size: 30, contained: true),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                _statusText.isNotEmpty ? _statusText : 'Đang chuẩn bị cài đặt…',
                style: theme.textTheme.titleMedium,
              ),
            ),
          ],
        ),
      );
    }

    if (_stage == UpdateStage.downloading) {
      final pct = _progress != null ? (_progress! * 100).round() : null;
      return Container(
        key: const ValueKey('downloading'),
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: elevatedSurface,
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Đang tải về…',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (pct != null)
                  Text(
                    '$pct%',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
              child: LinearProgressIndicator(
                value: _progress,
                minHeight: 10,
                backgroundColor: cs.primaryContainer.withValues(alpha: 0.45),
              ),
            ),
            if (_bytesLabel.isNotEmpty || _speedLabel.isNotEmpty || _etaLabel.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (_bytesLabel.isNotEmpty)
                    Text(
                      _bytesLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  const Spacer(),
                  Text(
                    [
                      if (_speedLabel.isNotEmpty) _speedLabel,
                      if (_etaLabel.isNotEmpty) _etaLabel,
                    ].join(' • '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    if (_stage == UpdateStage.completed) {
      return Container(
        key: const ValueKey('completed'),
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: M3ETokens.vaultSafeEmerald.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
        child: Text(
          _statusText,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: cs.onSurface,
            fontWeight: FontWeight.w500,
          ),
        ),
      );
    }

    return Column(
      key: const ValueKey('idle'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: elevatedSurface,
              borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
            ),
            child: SingleChildScrollView(
              child: MarkdownBody(
                data: _extractMarkdownNotes(info.releaseNotes),
                selectable: false,
                onTapLink: (_, href, _) {
                  if (href != null) _service.openReleasePage(href);
                },
                styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                  p: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.onSurface.withValues(alpha: 0.88),
                  ),
                  listBullet: theme.textTheme.bodyMedium?.copyWith(
                    color: cs.primary,
                  ),
                  h3: theme.textTheme.titleMedium?.copyWith(fontSize: 14.5),
                ),
              ),
            ),
          ),
        ),
        if (_errorText != null &&
            (_stage == UpdateStage.error || _stage == UpdateStage.needsPermission)) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.errorContainer.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _stage == UpdateStage.needsPermission
                      ? Icons.admin_panel_settings_outlined
                      : Icons.error_outline_rounded,
                  size: 19,
                  color: cs.onErrorContainer,
                ),
                const SizedBox(width: 10),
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
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActions(ThemeData theme, ColorScheme cs, AppUpdateInfo info) {
    if (_isWorking) {
      if (_stage != UpdateStage.downloading) return const SizedBox.shrink();
      return FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
          ),
        ),
        onPressed: _cancelUpdate,
        icon: const Icon(Icons.close_rounded, size: 19),
        label: const Text('Hủy tải'),
      );
    }

    if (_stage == UpdateStage.completed) {
      return FilledButton(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
          ),
        ),
        onPressed: () {
          if (_shouldExit) {
            exit(0);
          } else {
            Navigator.pop(context);
          }
        },
        child: Text(
          _shouldExit ? 'Đóng & hoàn tất' : 'Xong',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
        ),
      );
    }

    final isRetry = _stage == UpdateStage.error ||
        _stage == UpdateStage.needsPermission ||
        _stage == UpdateStage.canceled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
            ),
          ),
          onPressed: _startUpdate,
          icon: Icon(
            isRetry ? Icons.refresh_rounded : Icons.download_rounded,
            size: 20,
          ),
          label: Text(
            isRetry ? 'Thử lại' : 'Cập nhật ngay',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                ),
                onPressed: () => Navigator.pop(context),
                child: const Text('Để sau'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  foregroundColor: cs.onSurfaceVariant,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
                  ),
                ),
                onPressed: () async {
                  await _service.skipVersion(info.version);
                  if (!mounted) return;
                  Navigator.pop(context);
                },
                child: const Text('Bỏ qua'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
