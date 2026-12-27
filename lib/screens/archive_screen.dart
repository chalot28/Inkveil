import 'dart:async';
import 'package:flutter/material.dart';
import '../models/note.dart';
import '../services/sync_service.dart';
import '../services/vault_service.dart';
import '../services/biometric_service.dart';
import '../services/vault_pin_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/privacy_shield_overlay.dart';
import '../widgets/vault_item_card.dart';
import '../widgets/vault_item_dialog.dart';
import '../widgets/vault_pin_dialog.dart';
import '../widgets/add_vault_item_dialog.dart';
import '../services/screen_security_service.dart';
import '../theme/m3e_tokens.dart';
import '../services/auth_service.dart';

class ArchiveScreen extends StatefulWidget {
  const ArchiveScreen({super.key});

  @override
  State<ArchiveScreen> createState() => _ArchiveScreenState();
}

class _ArchiveScreenState extends State<ArchiveScreen> {
  final SyncService _syncService = SyncService();
  final VaultService _vaultService = VaultService();
  final BiometricService _biometricService = BiometricService();
  final VaultPinService _vaultPinService = VaultPinService();
  final PageController _pageController = PageController();
  final AuthService _authService = AuthService();
  
  int _currentPage = 0;
  List<Note> _deletedNotes = [];
  bool _isLoading = false;
  
  // Vault state
  bool _isVaultUnlocked = false;
  bool _isUnlocking = false;
  List<Map<String, dynamic>> _vaultItems = [];
  bool _canUseBiometric = false;
  bool _hasVaultPin = false;
  Timer? _awayLockTimer;
  Timer? _idleLockTimer;
  static const Duration _awayLockDuration = Duration(seconds: 15);
  static const Duration _idleLockDuration = Duration(seconds: 60);

  @override
  void initState() {
    super.initState();
    _authService.addListener(_handleAuthChange);
    PrivacyShieldOverlay.isObscured.addListener(_handlePrivacyObscuredChange);
    _loadDeletedNotes();
    _checkBiometric();
  }

  void _handlePrivacyObscuredChange() {
    if (!_isVaultUnlocked) return;
    if (PrivacyShieldOverlay.isObscured.value) {
      // Start away auto-lock countdown when obscured/unfocused
      _awayLockTimer?.cancel();
      _awayLockTimer = Timer(_awayLockDuration, () {
        if (mounted && _isVaultUnlocked) {
          _lockVault();
          AppSnackBar.warning(context, 'Đã tự động khóa Veil Keep do rời ứng dụng');
        }
      });
    } else {
      _awayLockTimer?.cancel();
      _awayLockTimer = null;
      _resetIdleLockTimer();
    }
  }

  void _resetIdleLockTimer() {
    _idleLockTimer?.cancel();
    if (!_isVaultUnlocked) return;
    _idleLockTimer = Timer(_idleLockDuration, () {
      if (mounted && _isVaultUnlocked) {
        _lockVault();
        AppSnackBar.warning(context, 'Đã tự động khóa Veil Keep do không hoạt động');
      }
    });
  }

  void _handleAuthChange() {
    _loadDeletedNotes();
    _lockVault();
  }

  Future<void> _checkBiometric() async {
    final canAuth = await _biometricService.canAuthenticate();
    final hasPin = await _vaultPinService.hasPin();
    print('🔐 Biometric available: $canAuth, hasVaultPin: $hasPin');
    if (!mounted) return;
    setState(() {
      _canUseBiometric = canAuth;
      _hasVaultPin = hasPin;
    });
  }

  Future<void> _loadDeletedNotes() async {
    setState(() => _isLoading = true);
    try {
      final notes = await _syncService.getDeletedNotes();
      setState(() {
        _deletedNotes = notes;
        _isLoading = false;
      });
    } catch (e) {
      setState(() => _isLoading = false);
      print('Error loading deleted notes: $e');
    }
  }

  Future<void> _restoreNote(Note note) async {
    if (note.id == null) return;

    final success = await _syncService.restoreNote(note.id!);
    if (success && mounted) {
      AppSnackBar.success(context, 'Đã khôi phục ghi chú');
      _loadDeletedNotes();
    }
  }

  Future<void> _permanentDeleteNote(Note note) async {
    if (note.id == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa vĩnh viễn'),
        content: Text(
          'Bạn có chắc muốn xóa vĩnh viễn ghi chú "${note.title}"?\n\nHành động này không thể hoàn tác.'
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Xóa vĩnh viễn'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final success = await _syncService.permanentDeleteNote(note.id!);
      if (success && mounted) {
        AppSnackBar.success(context, 'Đã xóa vĩnh viễn');
        _loadDeletedNotes();
      }
    }
  }

  Future<void> _deleteAllNotes() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa tất cả?'),
        content: const Text(
          'Bạn có chắc muốn xóa vĩnh viễn TẤT CẢ ghi chú trong thùng rác?\n\nHành động này không thể hoàn tác.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Xóa tất cả'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      setState(() => _isLoading = true);
      final success = await _syncService.permanentDeleteAllDeleted();
      
      if (mounted) {
        setState(() => _isLoading = false);
        if (success) {
          AppSnackBar.success(context, 'Đã làm sạch thùng rác');
          _loadDeletedNotes();
        } else {
          AppSnackBar.error(context, 'Có lỗi xảy ra khi xóa');
        }
      }
    }
  }

  String _getDeletedDaysText(DateTime deletedAt) {
    final days = DateTime.now().difference(deletedAt).inDays;
    if (days == 0) return 'Hôm nay';
    if (days == 1) return 'Hôm qua';
    return '$days ngày trước';
  }

  void _goToPage(int page) {
    _pageController.animateToPage(
      page,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        backgroundColor: cs.surface,
        scrolledUnderElevation: 0,
        title: Text(
          _currentPage == 0 ? 'Veil Keep' : 'Thùng rác',
          style: theme.textTheme.headlineSmall,
        ),
        actions: [
          if (_currentPage == 1 && _deletedNotes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton.filledTonal(
                icon: const Icon(Icons.delete_sweep_rounded, size: 20),
                color: cs.error,
                style: IconButton.styleFrom(
                  backgroundColor: cs.errorContainer.withValues(alpha: 0.7),
                ),
                onPressed: _deleteAllNotes,
                tooltip: 'Xóa tất cả',
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          // M3E Segmented Pill Switcher
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Container(
              height: 46,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerHigh
                    : cs.surfaceContainerHighest.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
              ),
              child: Row(
                children: [
                  _buildSegmentTab(
                    index: 0,
                    label: 'Veil Keep',
                    icon: _isVaultUnlocked
                        ? Icons.shield_rounded
                        : Icons.shield_outlined,
                  ),
                  _buildSegmentTab(
                    index: 1,
                    label: _deletedNotes.isEmpty
                        ? 'Thùng rác'
                        : 'Thùng rác (${_deletedNotes.length})',
                    icon: Icons.delete_outline_rounded,
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: PageView(
              controller: _pageController,
              onPageChanged: (index) {
                setState(() => _currentPage = index);
              },
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                _buildPlaceholderPage(),
                _buildTrashPage(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentTab({
    required int index,
    required String label,
    required IconData icon,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isSelected = _currentPage == index;
    final fgColor = isSelected ? cs.primary : cs.onSurfaceVariant;

    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _goToPage(index),
        child: AnimatedContainer(
          duration: M3ETokens.springDuration,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? cs.surfaceContainerLowest : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(M3ETokens.chipPillRadius),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.06),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: fgColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: fgColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _completeUnlock({String message = 'Đã mở khóa Veil Keep'}) async {
    _vaultService.setEncryptionKey('vault_key_${DateTime.now().millisecondsSinceEpoch}');
    await _loadVaultItems();
    if (!mounted) return;
    setState(() {
      _isVaultUnlocked = true;
      _isUnlocking = false;
    });
    AppSnackBar.success(context, message);
    await ScreenSecurityService().setVaultActive(true);
    _resetIdleLockTimer();
  }

  Future<void> _unlockWithPinFallback() async {
    final hasPin = await _vaultPinService.hasPin();
    if (!mounted) return;
    setState(() => _isUnlocking = false);

    if (hasPin) {
      final ok = await VaultPinDialog.showVerify(
        context,
        pinService: _vaultPinService,
      );
      if (ok && mounted) {
        await _completeUnlock();
      }
    } else {
      final created = await VaultPinDialog.showCreate(
        context,
        pinService: _vaultPinService,
      );
      if (created && mounted) {
        setState(() => _hasVaultPin = true);
        await _completeUnlock(message: 'Đã tạo mã PIN & mở khóa Veil Keep');
      }
    }
  }

  Future<void> _unlockVault() async {
    if (_isUnlocking) return;

    print('🔓 Attempting to unlock vault. Biometric available: $_canUseBiometric');
    setState(() => _isUnlocking = true);

    try {
      if (!_canUseBiometric) {
        await _unlockWithPinFallback();
        return;
      }

      print('🔐 Requesting biometric authentication...');
      final authResult = await _biometricService.authenticate(
        reason: 'Xác thực để mở Veil Keep',
      );
      print('🔐 Authentication result: $authResult');

      if (authResult == AuthResult.success) {
        print('✅ Authenticated, loading vault items...');
        await _completeUnlock();
      } else if (authResult == AuthResult.noCredentials) {
        print('⚠️ No security credentials — falling back to Vault PIN');
        await _unlockWithPinFallback();
      } else {
        print('❌ Authentication failed');
        if (mounted) {
          setState(() => _isUnlocking = false);
          AppSnackBar.error(context, 'Xác thực thất bại');
        }
      }
    } catch (e) {
      print('❌ Error unlocking vault: $e');
      if (mounted) {
        setState(() => _isUnlocking = false);
        AppSnackBar.error(context, 'Lỗi: $e');
      }
    }
  }

  Future<void> _loadVaultItems() async {
    try {
      final items = await _vaultService.getAllItemsEncrypted();
      setState(() => _vaultItems = items);
    } catch (e) {
      if (mounted) {
        AppSnackBar.error(context, 'Lỗi tải Veil Keep: $e');
      }
    }
  }

  void _lockVault() {
    _awayLockTimer?.cancel();
    _awayLockTimer = null;
    _idleLockTimer?.cancel();
    _idleLockTimer = null;
    _vaultService.lock();
    if (mounted) {
      setState(() {
        _isVaultUnlocked = false;
        _vaultItems = [];
      });
    }
    // Only releases Vault's hold; global setting in Settings stays respected
    ScreenSecurityService().setVaultActive(false);
  }

  Future<void> _showAddItemDialog() async {
    await showDialog(
      context: context,
      builder: (context) => AddVaultItemDialog(
        vaultService: _vaultService,
        onSaved: _loadVaultItems,
      ),
    );
  }

  Future<void> _showItemDialog(String itemId) async {
    await showDialog(
      context: context,
      builder: (context) => VaultItemDialog(
        itemId: itemId,
        vaultService: _vaultService,
        onUpdate: _loadVaultItems,
      ),
    );
  }

  Widget _buildPlaceholderPage() {
    if (!_isVaultUnlocked) {
      return _buildVaultLocked();
    }
    return _buildVaultGrid();
  }

  Widget _buildVaultLocked() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: isDark ? 0.55 : 0.72),
                borderRadius: BorderRadius.circular(32),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.shield_outlined,
                size: 48,
                color: cs.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Veil Keep',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Mã hóa Zero-Knowledge • Cô lập hoàn toàn khỏi AI',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: _isUnlocking ? null : _unlockVault,
              icon: _isUnlocking
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: cs.onPrimary,
                      ),
                    )
                  : Icon(
                      _canUseBiometric
                          ? Icons.fingerprint_rounded
                          : (_hasVaultPin
                              ? Icons.pin_rounded
                              : Icons.lock_outline_rounded),
                    ),
              label: Text(
                _isUnlocking
                    ? 'Đang xác thực...'
                    : (_canUseBiometric
                        ? 'Mở khóa bằng sinh trắc học'
                        : (_hasVaultPin
                            ? 'Mở khóa bằng mã PIN'
                            : 'Tạo mã PIN & mở Veil Keep')),
              ),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 50),
                padding: const EdgeInsets.symmetric(horizontal: 24),
                shape: const StadiumBorder(),
              ),
            ),
            if (!_canUseBiometric && !_hasVaultPin) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.pin_outlined,
                      color: cs.primary,
                      size: 19,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        'Thiết bị chưa hỗ trợ sinh trắc học. Bạn có thể tạo mã PIN riêng để bảo vệ Veil Keep.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildVaultGrid() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.of(context).size.width;

    // Responsive column count
    int columnCount;
    if (screenWidth < 600) {
      columnCount = 3;
    } else if (screenWidth < 900) {
      columnCount = 6;
    } else if (screenWidth < 1200) {
      columnCount = 8;
    } else {
      columnCount = 12;
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetIdleLockTimer(),
      child: Column(
      children: [
        // Floating M3E status card
        Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          decoration: BoxDecoration(
            color: cs.primaryContainer.withValues(alpha: isDark ? 0.35 : 0.45),
            borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
            border: Border.all(
              color: cs.primary.withValues(alpha: 0.18),
              width: 0.8,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isDark ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.shield_rounded,
                  size: 20,
                  color: cs.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Veil Keep đang mở',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    Text(
                      '${_vaultItems.length} mục đã mã hóa',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                icon: const Icon(Icons.add_rounded, size: 20),
                color: cs.onPrimaryContainer,
                style: IconButton.styleFrom(
                  backgroundColor: cs.primary.withValues(alpha: isDark ? 0.24 : 0.14),
                ),
                onPressed: _showAddItemDialog,
                tooltip: 'Thêm mục',
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                icon: const Icon(Icons.lock_rounded, size: 18),
                color: cs.error,
                style: IconButton.styleFrom(
                  backgroundColor: cs.errorContainer.withValues(alpha: 0.65),
                ),
                onPressed: _lockVault,
                tooltip: 'Khóa Veil Keep',
              ),
            ],
          ),
        ),
        // Responsive grid or M3E empty state
        Expanded(
          child: _vaultItems.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 88,
                          height: 88,
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(28),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.key_off_rounded,
                            size: 40,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Veil Keep trống',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Lưu mật khẩu, khóa và ghi chú mật an toàn tại đây',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 22),
                        FilledButton.tonalIcon(
                          onPressed: _showAddItemDialog,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Thêm mục đầu tiên'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            shape: const StadiumBorder(),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columnCount,
                    childAspectRatio: 1,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: _vaultItems.length + 1,
                  itemBuilder: (context, index) {
                    if (index == _vaultItems.length) {
                      return EmptyVaultCard(onTap: _showAddItemDialog);
                    }
                    final item = _vaultItems[index];
                    return VaultItemCard(
                      encryptedItem: item,
                      vaultService: _vaultService,
                      onTap: () => _showItemDialog(item['id'] as String),
                    );
                  },
                ),
        ),
      ],
    ),
    );
  }

  Widget _buildTrashPage() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (_isLoading) {
      return const Center(
        child: M3ELoadingIndicator(size: 46, contained: true),
      );
    }

    if (_deletedNotes.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(28),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.delete_outline_rounded,
                  size: 40,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Thùng rác trống',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Ghi chú đã xóa sẽ tự động dọn vĩnh viễn sau 30 ngày',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadDeletedNotes,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        itemCount: _deletedNotes.length,
        itemBuilder: (context, index) {
          final note = _deletedNotes[index];
          return _buildTrashCard(note);
        },
      ),
    );
  }

  Widget _buildTrashCard(Note note) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final daysInTrash = note.deletedAt != null
        ? DateTime.now().toUtc().difference(note.deletedAt!.toUtc()).inDays
        : 0;
    final daysRemaining = 30 - daysInTrash;
    final isUrgent = daysRemaining < 5;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  note.title.isEmpty ? 'Không có tiêu đề' : note.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (note.deletedAt != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Đã xóa: ${_getDeletedDaysText(note.deletedAt!)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: isUrgent ? cs.error : cs.onSurfaceVariant,
                    ),
                  ),
                  if (daysRemaining > 0)
                    Text(
                      'Tự động xóa sau $daysRemaining ngày',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: isUrgent
                            ? cs.error
                            : cs.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                ],
              ],
            ),
          ),
          IconButton.filledTonal(
            icon: const Icon(Icons.restore_rounded, size: 19),
            onPressed: () => _restoreNote(note),
            tooltip: 'Khôi phục',
          ),
          const SizedBox(width: 4),
          IconButton.filledTonal(
            icon: const Icon(Icons.delete_forever_rounded, size: 19),
            color: cs.error,
            style: IconButton.styleFrom(
              backgroundColor: cs.errorContainer.withValues(alpha: 0.65),
            ),
            onPressed: () => _permanentDeleteNote(note),
            tooltip: 'Xóa vĩnh viễn',
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _awayLockTimer?.cancel();
    _idleLockTimer?.cancel();
    PrivacyShieldOverlay.isObscured.removeListener(_handlePrivacyObscuredChange);
    _authService.removeListener(_handleAuthChange);
    // Release Vault's screenshot-protection hold when leaving the screen
    ScreenSecurityService().setVaultActive(false);
    _pageController.dispose();
    super.dispose();
  }
}
