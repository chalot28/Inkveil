import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/user.dart';
import '../providers/theme_provider.dart';
import '../services/ai_service.dart';
import '../services/auth_service.dart';
import '../services/encryption_service.dart';
import '../services/screen_security_service.dart';
import '../services/sync_metadata.dart';
import '../services/sync_service.dart';
import '../services/update_service.dart';
import '../services/worker_api_client.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/inkveil_ai_mark.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/update_dialog.dart';
import 'archive_screen.dart';
import 'login_screen.dart';
import 'plans_screen.dart';
import 'vpn_settings_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ThemeProvider themeProvider;
  final VoidCallback? onOpenPlans;

  const SettingsScreen({
    super.key,
    required this.themeProvider,
    this.onOpenPlans,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final SyncService _syncService = SyncService();
  final AiService _aiService = AiService();
  final AuthService _authService = AuthService();
  final WorkerApiClient _workerClient = WorkerApiClient();
  final UpdateService _updateService = UpdateService();

  bool _isCheckingUpdate = false;
  bool _autoCheckUpdates = true;

  User? _currentUser;
  bool _isSyncing = false;
  DateTime? _lastSyncTime;
  bool _isColorPickerExpanded = false;

  // Cloud Quota State
  int? _usedBytes;
  int _quotaBytes = 100 * 1024 * 1024;
  bool _isLoadingQuota = false;

  // AI Credit Quota State
  String _aiPlanName = 'Standard';
  int _aiCreditsUsed = 0;
  int _aiCreditsLimit = 300;
  String? _aiResetAt;
  bool _aiQuotaLoaded = false;

  // AI Settings State
  bool _saveHistory = false;
  bool _isLoadingAiSettings = true;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    _currentUser = await _authService.getCurrentUser();
    final autoCheck = await _updateService.isAutoCheckEnabled();
    final lastSync = await SyncMetadata.getLastSyncTime();
    if (mounted) {
      setState(() {
        _autoCheckUpdates = autoCheck;
        _lastSyncTime = lastSync;
      });
    }
    await _loadAiSettings();
    await _fetchCloudQuota();
    await _fetchAiQuota();
  }

  Future<void> _fetchAiQuota() async {
    if (_currentUser == null || !_workerClient.isConfigured) {
      if (mounted) setState(() => _aiQuotaLoaded = false);
      return;
    }
    try {
      final q = await _workerClient.getAiQuota();
      if (!mounted) return;
      setState(() {
        _aiPlanName = (q['plan_name'] ?? q['plan'] ?? 'Standard').toString();
        _aiCreditsUsed = (q['credits_used'] as num?)?.toInt() ?? 0;
        _aiCreditsLimit = (q['credits_limit'] as num?)?.toInt() ?? 300;
        _aiResetAt = q['reset_at']?.toString();
        _aiQuotaLoaded = true;
      });
    } catch (_) {
      // Keep default fallback values if server doesn't expose /api/ai/quota yet
      if (mounted) setState(() => _aiQuotaLoaded = false);
    }
  }

  Future<void> _fetchCloudQuota() async {
    if (_currentUser == null || !_workerClient.isConfigured) {
      if (mounted) {
        setState(() {
          _usedBytes = null;
          _isLoadingQuota = false;
        });
      }
      return;
    }

    if (mounted) setState(() => _isLoadingQuota = true);
    try {
      final quota = await _workerClient.getQuota();
      if (!mounted) return;
      setState(() {
        _usedBytes = (quota['used_bytes'] as num?)?.toInt() ?? 0;
        _quotaBytes = (quota['quota_bytes'] as num?)?.toInt() ??
            (100 * 1024 * 1024);
        _isLoadingQuota = false;
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingQuota = false);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _loadAiSettings() async {
    final history = await _aiService.getSaveHistory();

    if (!mounted) return;
    setState(() {
      _saveHistory = history;
      _isLoadingAiSettings = false;
    });
  }

  Future<void> _performManualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);

    try {
      final hasInternet = await _syncService.hasInternetConnection();
      if (!hasInternet && mounted) {
        AppSnackBar.error(context, 'Không có kết nối internet');
        setState(() => _isSyncing = false);
        return;
      }

      final result = await _syncService.syncAll();
      if (!mounted) return;
      setState(() {
        _lastSyncTime = DateTime.now();
        _isSyncing = false;
      });
      if (result.success) {
        AppSnackBar.success(
          context,
          result.message.isNotEmpty
              ? result.message
              : 'Đã đồng bộ: ${result.changesCount} thay đổi',
        );
        await _fetchCloudQuota();
      } else {
        AppSnackBar.error(
          context,
          result.message.isNotEmpty ? result.message : 'Đồng bộ thất bại',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSyncing = false);
      AppSnackBar.error(context, 'Lỗi đồng bộ: $e');
    }
  }

  String _formatLastSync() {
    if (_lastSyncTime == null) return 'Chưa đồng bộ';
    final diff = DateTime.now().difference(_lastSyncTime!);
    if (diff.inMinutes < 1) return 'Vừa xong';
    if (diff.inMinutes < 60) return '${diff.inMinutes} phút trước';
    if (diff.inHours < 24) return '${diff.inHours} giờ trước';
    return DateFormat('dd/MM/yyyy HH:mm').format(_lastSyncTime!);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Cài đặt'),
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 920;

          if (!isWide) {
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: [
                _buildAccountSurface(theme, cs),
                const SizedBox(height: 20),

                _buildSectionLabel(theme, cs, 'Giao diện'),
                _buildAppearanceSurface(theme, cs),
                const SizedBox(height: 20),

                _buildSectionLabel(theme, cs, 'Kết nối'),
                _buildConnectionSurface(theme, cs),
                const SizedBox(height: 20),

                _buildSectionLabel(theme, cs, 'Bảo mật'),
                _buildSecuritySurface(theme, cs),
                const SizedBox(height: 20),

                _buildSectionLabel(theme, cs, 'Cập nhật phần mềm'),
                _buildUpdateSurface(theme, cs),
                const SizedBox(height: 20),

                _buildSectionLabel(theme, cs, 'Trí tuệ nhân tạo'),
                _buildAiQuotaSurface(theme, cs),
                const SizedBox(height: 24),

                Center(
                  child: Text(
                    'Inkveil • v${UpdateService.currentVersion}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ],
            );
          }

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
                children: [
                  _buildAccountSurface(theme, cs),
                  const SizedBox(height: 24),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildSectionLabel(theme, cs, 'Giao diện'),
                            _buildAppearanceSurface(theme, cs),
                            const SizedBox(height: 22),
                            _buildSectionLabel(theme, cs, 'Kết nối'),
                            _buildConnectionSurface(theme, cs),
                            const SizedBox(height: 22),
                            _buildSectionLabel(theme, cs, 'Trí tuệ nhân tạo'),
                            _buildAiQuotaSurface(theme, cs),
                          ],
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildSectionLabel(theme, cs, 'Bảo mật'),
                            _buildSecuritySurface(theme, cs),
                            const SizedBox(height: 22),
                            _buildSectionLabel(theme, cs, 'Cập nhật phần mềm'),
                            _buildUpdateSurface(theme, cs),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  Center(
                    child: Text(
                      'Inkveil • v${UpdateService.currentVersion}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _handleCheckForUpdate() async {
    if (_isCheckingUpdate) return;
    setState(() => _isCheckingUpdate = true);
    try {
      // On Windows/macOS, prefer native WinSparkle/Sparkle updater when appcast.xml is published.
      if (Platform.isWindows || Platform.isMacOS) {
        final handled = await _updateService.tryNativeDesktopUpdate(inBackground: false);
        if (handled) return;
      }

      final info = await _updateService.checkForUpdate(force: true);
      if (!mounted) return;
      if (info == null) {
        AppSnackBar.success(
          context,
          'Bạn đang dùng phiên bản mới nhất (v${UpdateService.currentVersion}).',
        );
      } else {
        await UpdateDialog.show(context, info);
      }
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.error(
        context,
        e.toString().replaceFirst('Bad state: ', ''),
      );
    } finally {
      if (mounted) {
        setState(() => _isCheckingUpdate = false);
      }
    }
  }

  Widget _buildUpdateSurface(ThemeData theme, ColorScheme cs) {
    return Container(
      decoration: _surfaceDecoration(cs),
      child: Column(
        children: [
          ValueListenableBuilder<AppUpdateInfo?>(
            valueListenable: _updateService.availableUpdate,
            builder: (context, pending, _) {
              return ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(M3ETokens.cardRadius),
                  ),
                ),
                leading: Icon(Icons.system_update_rounded, color: cs.primary),
                title: Row(
                  children: [
                    const Flexible(
                      child: Text(
                        'Kiểm tra cập nhật',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (pending != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: cs.primaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          pending.tagName,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                subtitle: Text('Phiên bản v${UpdateService.currentVersion}'),
                trailing: _isCheckingUpdate
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right_rounded),
                onTap: _isCheckingUpdate ? null : _handleCheckForUpdate,
              );
            },
          ),
          Divider(height: 1, indent: 56, color: cs.outlineVariant.withValues(alpha: 0.35)),
          SwitchListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(
                bottom: Radius.circular(M3ETokens.cardRadius),
              ),
            ),
            secondary: Icon(Icons.autorenew_rounded, color: cs.onSurfaceVariant),
            title: const Text('Tự động kiểm tra'),
            subtitle: const Text('Khi mở ứng dụng'),
            value: _autoCheckUpdates,
            onChanged: (value) async {
              setState(() => _autoCheckUpdates = value);
              await _updateService.setAutoCheckEnabled(value);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAiQuotaSurface(ThemeData theme, ColorScheme cs) {
    final isLoggedIn = _currentUser != null;
    final planLabel = isLoggedIn ? _aiPlanName : 'Free';
    final usedCredits = isLoggedIn ? _aiCreditsUsed : 0;
    final maxCredits = isLoggedIn ? _aiCreditsLimit : 0;
    final progress = maxCredits > 0 ? (usedCredits / maxCredits).clamp(0.0, 1.0) : 0.0;
    String resetSuffix = '';
    if (_aiResetAt != null && _aiResetAt!.isNotEmpty) {
      final parsed = DateTime.tryParse(_aiResetAt!);
      if (parsed != null) {
        resetSuffix = ' • Làm mới ${DateFormat('dd/MM').format(parsed.toLocal())}';
      }
    }
    final statusText = isLoggedIn
        ? (_aiQuotaLoaded
            ? 'Còn ${maxCredits - usedCredits < 0 ? 0 : maxCredits - usedCredits} credits$resetSuffix'
            : 'Chờ kết nối máy chủ AI')
        : 'Đăng nhập để sử dụng AI';

    return Container(
      decoration: _surfaceDecoration(cs),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    InkveilAiMark(
                      size: 26,
                      color: isLoggedIn ? cs.primary : cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Gói $planLabel',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            statusText,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: isLoggedIn
                            ? cs.primaryContainer
                            : cs.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        isLoggedIn ? '$usedCredits / $maxCredits cr' : 'Khóa',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: isLoggedIn
                              ? cs.onPrimaryContainer
                              : cs.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 6,
                          backgroundColor: cs.surfaceContainerHighest
                              .withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.tonal(
                      onPressed: () {
                        if (widget.onOpenPlans != null) {
                          widget.onOpenPlans!();
                          return;
                        }
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => PlansScreen(
                              currentPlanId: _aiPlanName,
                              isLoggedIn: isLoggedIn,
                            ),
                          ),
                        );
                      },
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('Nâng cấp'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            indent: 16,
            endIndent: 16,
            color: cs.outlineVariant.withValues(alpha: 0.4),
          ),
          _buildAiControls(theme, cs),
        ],
      ),
    );
  }

  Widget _buildSectionLabel(ThemeData theme, ColorScheme cs, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
      child: Text(
        label,
        style: theme.textTheme.labelLarge?.copyWith(
          color: cs.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  BoxDecoration _surfaceDecoration(ColorScheme cs) {
    return BoxDecoration(
      color: cs.surfaceContainer,
      borderRadius: BorderRadius.circular(24),
      border: Border.all(
        color: cs.outlineVariant.withValues(alpha: 0.28),
        width: 0.8,
      ),
    );
  }

  Widget _buildAccountSurface(ThemeData theme, ColorScheme cs) {
    if (_currentUser == null) {
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: cs.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: cs.primary.withValues(alpha: 0.14),
              child: Icon(Icons.person_outline_rounded, color: cs.primary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Chưa đăng nhập', style: theme.textTheme.titleMedium),
                  Text(
                    'Đăng nhập để đồng bộ ghi chú',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _openLogin,
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text('Đăng nhập'),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: _surfaceDecoration(cs),
      child: Column(
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 21,
                backgroundColor: cs.primary,
                child: Text(
                  _currentUser!.username[0].toUpperCase(),
                  style: TextStyle(
                    color: cs.onPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _currentUser!.username,
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      _currentUser!.email ?? 'ID: ${_currentUser!.id}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Đăng xuất',
                onPressed: _handleLogout,
                icon: Icon(Icons.logout_rounded, color: cs.error),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildCloudQuotaBar(cs),
        ],
      ),
    );
  }

  Widget _buildAppearanceSurface(ThemeData theme, ColorScheme cs) {
    final modes = const [
      (mode: ThemeMode.light, label: 'Sáng'),
      (mode: ThemeMode.dark, label: 'Tối'),
      (mode: ThemeMode.system, label: 'Hệ thống'),
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _surfaceDecoration(cs),
      child: Column(
        children: [
          // Compact M3E morphing 3-pill theme switcher
          Row(
            children: modes.map((item) {
              final selected = widget.themeProvider.themeMode == item.mode;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: GestureDetector(
                    onTap: () => widget.themeProvider.setThemeMode(item.mode),
                    child: AnimatedContainer(
                      duration: M3ETokens.springDuration,
                      curve: M3ETokens.springCurve,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      decoration: BoxDecoration(
                        color: selected
                            ? cs.primary
                            : cs.surfaceContainerHighest.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(
                          selected
                              ? M3ETokens.chipSelectedRadius
                              : M3ETokens.chipPillRadius,
                        ),
                      ),
                      child: Text(
                        item.label,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected ? cs.onPrimary : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          // Expandable Material You color row
          InkWell(
            onTap: () =>
                setState(() => _isColorPickerExpanded = !_isColorPickerExpanded),
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: widget.themeProvider.seedColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.themeProvider.getCurrentColorName(),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(
                    _isColorPickerExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: M3ETokens.springDuration,
            curve: M3ETokens.springCurve,
            child: _isColorPickerExpanded
                ? _buildColorPicker(theme, cs)
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildColorPicker(ThemeData theme, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: ThemeProvider.colorFamilies.map((family) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  family.name,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: ColorSchemeType.values.map((type) {
                    final color = family.getVariation(type);
                    final isSelected =
                        widget.themeProvider.seedColor == color &&
                            widget.themeProvider.schemeType == type;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: InkWell(
                          onTap: () =>
                              widget.themeProvider.setColorScheme(color, type),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            height: 42,
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(12),
                              border: isSelected
                                  ? Border.all(color: cs.onSurface, width: 2)
                                  : null,
                            ),
                            child: isSelected
                                ? Icon(
                                    Icons.check_rounded,
                                    color: _contrastColor(color),
                                    size: 18,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildConnectionSurface(ThemeData theme, ColorScheme cs) {
    return Container(
      decoration: _surfaceDecoration(cs),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
            leading: _isSyncing
                ? const M3ELoadingIndicator(size: 22)
                : Icon(Icons.sync_rounded, color: cs.primary),
            title: const Text('Đồng bộ'),
            subtitle: Text(_isSyncing ? 'Đang đồng bộ...' : _formatLastSync()),
            trailing: FilledButton.tonal(
              onPressed: _isSyncing ? null : _performManualSync,
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              child: const Text('Chạy'),
            ),
          ),
          Divider(
            height: 1,
            indent: 54,
            endIndent: 18,
            color: cs.outlineVariant.withValues(alpha: 0.4),
          ),
          ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
            leading: Icon(Icons.vpn_lock_rounded, color: cs.primary),
            title: const Text('VPN & Proxy'),
            subtitle: const Text('Tailscale, SOCKS5, HTTP'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const VpnSettingsScreen()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCloudQuotaBar(ColorScheme cs) {
    final used = _usedBytes ?? 0;
    final total = _quotaBytes > 0 ? _quotaBytes : (100 * 1024 * 1024);
    final ratio = (used / total).clamp(0.0, 1.0);
    final barColor = ratio >= 0.9
        ? cs.error
        : (ratio >= 0.75 ? M3ETokens.vaultOpenAmber : cs.primary);

    final label = _usedBytes == null
        ? (_isLoadingQuota ? '...' : '—')
        : '${_formatBytes(used)} / ${_formatBytes(total)}';

    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: _usedBytes == null
                  ? (_isLoadingQuota ? null : 0)
                  : (ratio > 0 && ratio < 0.02 ? 0.02 : ratio),
              minHeight: 5,
              backgroundColor:
                  cs.surfaceContainerHighest.withValues(alpha: 0.65),
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          label,
          style: M3ETokens.monoStyle(
            fontSize: 10.5,
            color: cs.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildSecuritySurface(ThemeData theme, ColorScheme cs) {
    return Container(
      decoration: _surfaceDecoration(cs),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
            leading: const Icon(
              Icons.shield_outlined,
              color: M3ETokens.vaultSafeEmerald,
            ),
            title: const Text('Veil Keep'),
            subtitle: const Text('Lưu cục bộ'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ArchiveScreen()),
            ),
          ),
          Divider(
            height: 1,
            indent: 54,
            endIndent: 18,
            color: cs.outlineVariant.withValues(alpha: 0.4),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: ScreenSecurityService().blockAll,
            builder: (context, blockAll, _) {
              final isLinux = Platform.isLinux;
              return SwitchListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
                secondary: Icon(
                  (!isLinux && blockAll)
                      ? Icons.no_photography_rounded
                      : Icons.no_photography_outlined,
                  color: isLinux
                      ? cs.onSurfaceVariant.withValues(alpha: 0.4)
                      : (blockAll ? cs.primary : cs.onSurfaceVariant),
                ),
                title: Text(
                  'Chặn chụp màn hình toàn app',
                  style: isLinux
                      ? TextStyle(
                          color: cs.onSurface.withValues(alpha: 0.45),
                        )
                      : null,
                ),
                subtitle: Text(
                  isLinux
                      ? 'Không hỗ trợ trên Linux'
                      : 'Chặn chụp & quay màn hình',
                  style: isLinux
                      ? TextStyle(
                          color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                        )
                      : null,
                ),
                value: isLinux ? false : blockAll,
                onChanged: isLinux
                    ? null
                    : (value) async {
                        await ScreenSecurityService().setBlockAll(value);
                        if (context.mounted) {
                          AppSnackBar.success(
                            context,
                            value
                                ? 'Đã bật chặn chụp màn hình toàn app'
                                : 'Đã tắt chặn chụp màn hình toàn app',
                          );
                        }
                      },
              );
            },
          ),
          Divider(
            height: 1,
            indent: 54,
            endIndent: 18,
            color: cs.outlineVariant.withValues(alpha: 0.4),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: ScreenSecurityService().blurOnUnfocus,
            builder: (context, blurOnUnfocus, _) {
              return SwitchListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
                secondary: Icon(
                  blurOnUnfocus
                      ? Icons.blur_on_rounded
                      : Icons.blur_off_outlined,
                  color: blurOnUnfocus ? cs.primary : cs.onSurfaceVariant,
                ),
                title: const Text('Tự làm mờ khi rời cửa sổ'),
                subtitle: const Text('Làm mờ khi rời app hoặc chuyển tab'),
                value: blurOnUnfocus,
                onChanged: (value) async {
                  await ScreenSecurityService().setBlurOnUnfocus(value);
                  if (context.mounted) {
                    AppSnackBar.success(
                      context,
                      value
                          ? 'Đã bật tự làm mờ khi rời cửa sổ'
                          : 'Đã tắt tự làm mờ (vẫn áp dụng cho Veil Keep)',
                    );
                  }
                },
              );
            },
          ),
          Divider(
            height: 1,
            indent: 54,
            endIndent: 18,
            color: cs.outlineVariant.withValues(alpha: 0.4),
          ),
          ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
            leading: const Icon(
              Icons.key_outlined,
              color: M3ETokens.vaultSafeEmerald,
            ),
            title: const Text('Khóa mã hóa E2EE'),
            subtitle: const Text('Đồng bộ theo mật khẩu • Sao lưu thủ công'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _showRecoveryKeyDialog,
          ),
          if (_currentUser != null) ...[
            Divider(
              height: 1,
              indent: 54,
              endIndent: 18,
              color: cs.outlineVariant.withValues(alpha: 0.4),
            ),
            ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
              leading: Icon(Icons.password_rounded, color: cs.primary),
              title: const Text('Đổi mật khẩu tài khoản'),
              subtitle: const Text('Cập nhật khóa mã hóa tự động'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _showChangePasswordDialog,
            ),
            Divider(
              height: 1,
              indent: 54,
              endIndent: 18,
              color: cs.outlineVariant.withValues(alpha: 0.4),
            ),
            ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
              leading: Icon(Icons.delete_forever_outlined, color: cs.error),
              title: Text(
                'Xóa tài khoản & dữ liệu đám mây',
                style: TextStyle(color: cs.error),
              ),
              subtitle: const Text('Xóa vĩnh viễn trên server & máy'),
              onTap: _showDeleteAccountDialog,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showRecoveryKeyDialog() async {
    final encryption = EncryptionService();
    final key = await encryption.exportRecoveryKey();
    final importCtrl = TextEditingController();
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Khóa mã hóa E2EE'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Khi đăng nhập bằng tài khoản, khóa này được tự động đồng bộ Zero-Knowledge theo mật khẩu của bạn. Bạn cũng có thể sao lưu hoặc nhập lại thủ công:',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    key,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Sao chép khóa'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: key));
                      AppSnackBar.success(context, 'Đã sao chép khóa khôi phục');
                    },
                  ),
                ),
                const Divider(height: 20),
                TextField(
                  controller: importCtrl,
                  decoration: _m3eInput(cs, label: 'Nhập khóa khôi phục (Base64)'),
                  maxLines: 2,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Đóng'),
            ),
            FilledButton(
              onPressed: () async {
                final input = importCtrl.text.trim();
                if (input.isEmpty) {
                  Navigator.pop(ctx);
                  return;
                }
                try {
                  await encryption.importRecoveryKey(input);
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) {
                    AppSnackBar.success(
                      context,
                      'Đã khôi phục khóa mã hóa thành công',
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    AppSnackBar.error(context, 'Khóa không hợp lệ: $e');
                  }
                }
              },
              child: const Text('Khôi phục'),
            ),
          ],
        );
      },
    );
    importCtrl.dispose();
  }

  Future<void> _showChangePasswordDialog() async {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Đổi mật khẩu tài khoản'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: currentCtrl,
                obscureText: true,
                decoration: _m3eInput(cs, label: 'Mật khẩu hiện tại'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: newCtrl,
                obscureText: true,
                decoration: _m3eInput(cs, label: 'Mật khẩu mới (tối thiểu 8 ký tự)'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                decoration: _m3eInput(cs, label: 'Xác nhận mật khẩu mới'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () async {
                final cur = currentCtrl.text;
                final next = newCtrl.text;
                final confirm = confirmCtrl.text;
                if (next.length < 8) {
                  AppSnackBar.error(context, 'Mật khẩu mới phải từ 8 ký tự');
                  return;
                }
                if (next != confirm) {
                  AppSnackBar.error(context, 'Xác nhận mật khẩu không khớp');
                  return;
                }
                final ok = await _authService.changePassword(
                  currentPassword: cur,
                  newPassword: next,
                );
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.pop(ctx);
                  if (mounted) {
                    AppSnackBar.success(context, 'Đã đổi mật khẩu & cập nhật khóa E2EE');
                  }
                } else {
                  if (mounted) {
                    AppSnackBar.error(
                      context,
                      _authService.lastAuthError ?? 'Đổi mật khẩu thất bại',
                    );
                  }
                }
              },
              child: const Text('Lưu'),
            ),
          ],
        );
      },
    );
    currentCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _showDeleteAccountDialog() async {
    final passwordCtrl = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text('Xóa tài khoản', style: TextStyle(color: cs.error)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Thao tác này sẽ xóa vĩnh viễn tài khoản và toàn bộ ghi chú trên máy chủ đám mây cũng như dữ liệu cục bộ của tài khoản này. Không thể hoàn tác.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordCtrl,
                obscureText: true,
                decoration: _m3eInput(cs, label: 'Nhập mật khẩu để xác nhận'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Hủy'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
              ),
              onPressed: () async {
                final ok = await _authService.deleteAccount(
                  password: passwordCtrl.text,
                );
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.pop(ctx);
                  if (mounted) {
                    setState(() {
                      _currentUser = null;
                      _usedBytes = null;
                    });
                    AppSnackBar.success(context, 'Đã xóa tài khoản và dữ liệu');
                  }
                } else {
                  if (mounted) {
                    AppSnackBar.error(
                      context,
                      _authService.lastAuthError ?? 'Xóa tài khoản thất bại',
                    );
                  }
                }
              },
              child: const Text('Xóa vĩnh viễn'),
            ),
          ],
        );
      },
    );
    passwordCtrl.dispose();
  }

  InputDecoration _m3eInput(
    ColorScheme cs, {
    required String label,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: cs.primary, width: 1.5),
      ),
      suffixIcon: suffix,
    );
  }

  Widget _buildAiControls(ThemeData theme, ColorScheme cs) {
    if (_isLoadingAiSettings) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 10, 6),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () async {
                final next = !_saveHistory;
                await _aiService.setSaveHistory(next);
                setState(() => _saveHistory = next);
              },
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    const Text(
                      'Lưu lịch sử chat',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                    ),
                    const Spacer(),
                    Transform.scale(
                      scale: 0.85,
                      child: Switch(
                        value: _saveHistory,
                        onChanged: (value) async {
                          await _aiService.setSaveHistory(value);
                          setState(() => _saveHistory = value);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Xóa lịch sử chat',
            onPressed: _confirmClearHistory,
            icon: Icon(Icons.delete_outline_rounded, color: cs.error, size: 20),
          ),
        ],
      ),
    );
  }

  Color _contrastColor(Color background) {
    final luminance = (0.299 * (background.r * 255) +
            0.587 * (background.g * 255) +
            0.114 * (background.b * 255)) /
        255;
    return luminance > 0.5 ? Colors.black : Colors.white;
  }

  Future<void> _openLogin() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LoginScreen(themeProvider: widget.themeProvider),
      ),
    );
    if (!mounted) return;
    _currentUser = await _authService.getCurrentUser();
    setState(() {});
    await _fetchCloudQuota();
  }

  Future<void> _handleLogout() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Đăng xuất'),
        content: const Text(
          'Bạn có muốn xóa toàn bộ dữ liệu local của tài khoản này không?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, null),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Chỉ đăng xuất'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Xóa dữ liệu'),
          ),
        ],
      ),
    );
    if (result == null) return;
    await _authService.logout(deleteData: result);
    if (!mounted) return;
    setState(() {
      _currentUser = null;
      _usedBytes = null;
      _aiQuotaLoaded = false;
      _aiCreditsUsed = 0;
      _aiCreditsLimit = 300;
      _aiPlanName = 'Standard';
      _aiResetAt = null;
    });
    AppSnackBar.success(
      context,
      result ? 'Đã đăng xuất và xóa dữ liệu' : 'Đã đăng xuất',
    );
  }

  void _confirmClearHistory() {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Xóa lịch sử chat?'),
        content: const Text('Toàn bộ lịch sử chat sẽ bị xóa vĩnh viễn.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () async {
              await _aiService.clearHistory();
              if (!dialogCtx.mounted) return;
              Navigator.pop(dialogCtx);
              if (!mounted) return;
              AppSnackBar.success(context, 'Đã xóa lịch sử chat');
            },
            child: const Text('Xóa', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }
}
