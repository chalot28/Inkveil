import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/note.dart';
import '../services/sync_service.dart';
import '../services/vault_service.dart';
import '../services/biometric_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/m3e_loading_indicator.dart';
import '../widgets/vault_item_card.dart';
import '../widgets/vault_item_dialog.dart';
import '../widgets/add_vault_item_dialog.dart';
import 'package:screen_protector/screen_protector.dart';
import '../services/auth_service.dart';
import 'dart:io';

class ArchiveScreen extends StatefulWidget {
  const ArchiveScreen({super.key});

  @override
  State<ArchiveScreen> createState() => _ArchiveScreenState();
}

class _ArchiveScreenState extends State<ArchiveScreen> {
  final SyncService _syncService = SyncService();
  final VaultService _vaultService = VaultService();
  final BiometricService _biometricService = BiometricService();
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

  @override
  void initState() {
    super.initState();
    _authService.addListener(_handleAuthChange);
    _loadDeletedNotes();
    _checkBiometric();
  }

  void _handleAuthChange() {
    _loadDeletedNotes();
    _lockVault();
  }

  Future<void> _checkBiometric() async {
    final canAuth = await _biometricService.canAuthenticate();
    print('🔐 Biometric available: $canAuth');
    setState(() => _canUseBiometric = canAuth);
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
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Lưu Trữ'),
            Text(
              'Trang ${_currentPage + 1}/2',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal),
            ),
          ],
        ),
        actions: [
          if (_currentPage == 1 && _deletedNotes.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep, color: Colors.red),
              onPressed: _deleteAllNotes,
              tooltip: 'Xóa tất cả',
            ),
        ],
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Column(
        children: [
          // Page indicator dots with navigation arrows
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Left arrow
                IconButton(
                  icon: const Icon(Icons.arrow_back_ios),
                  onPressed: _currentPage > 0 ? () => _goToPage(0) : null,
                  tooltip: 'Trang trước',
                ),
                const SizedBox(width: 8),
                // Page dots
                ...List.generate(
                  2,
                  (index) => GestureDetector(
                    onTap: () => _goToPage(index),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _currentPage == index
                            ? Theme.of(context).primaryColor
                            : Colors.grey[400],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Right arrow
                IconButton(
                  icon: const Icon(Icons.arrow_forward_ios),
                  onPressed: _currentPage < 1 ? () => _goToPage(1) : null,
                  tooltip: 'Trang sau',
                ),
              ],
            ),
          ),
          // PageView with mouse drag support
          Expanded(
            child: Stack(
              children: [
                PageView(
                  controller: _pageController,
                  onPageChanged: (index) {
                    setState(() => _currentPage = index);
                  },
                  // Enable physics for better mouse scrolling
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    _buildPlaceholderPage(),
                    _buildTrashPage(),
                  ],
                ),
                // Navigation hint overlays
                if (_currentPage == 0)
                  Positioned(
                    right: 16,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.3),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.arrow_forward,
                          color: Colors.white,
                          size: 32,
                        ),
                      ),
                    ),
                  ),
                if (_currentPage == 1)
                  Positioned(
                    left: 16,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.3),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.arrow_back,
                          color: Colors.white,
                          size: 32,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _unlockVault() async {
    if (_isUnlocking) return;
    
    print('🔓 Attempting to unlock vault. Biometric available: $_canUseBiometric');
    setState(() => _isUnlocking = true);

    try {
      // Always try to authenticate - the service will return appropriate result
      print('🔐 Requesting biometric authentication...');
      final authResult = await _biometricService.authenticate(
        reason: 'Xác thực để mở Vault',
      );
      print('🔐 Authentication result: $authResult');

      if (authResult == AuthResult.success) {
        // User authenticated successfully
        print('✅ Authenticated, loading vault items...');
        _vaultService.setEncryptionKey('vault_key_${DateTime.now().millisecondsSinceEpoch}');
        
        await _loadVaultItems();
        
        setState(() {
          _isVaultUnlocked = true;
          _isUnlocking = false;
        });
        
        if (mounted) {
          AppSnackBar.success(context, 'Đã mở khóa Vault');
        }
        
        // Enable screenshot protection
        await ScreenProtector.protectDataLeakageOn();
      } else if (authResult == AuthResult.noCredentials) {
        // Device has no lock screen - allow access with warning
        print('⚠️  No security credentials, allowing access without authentication');
        _vaultService.setEncryptionKey('vault_key_${DateTime.now().millisecondsSinceEpoch}');
        
        await _loadVaultItems();
        
        setState(() {
          _isVaultUnlocked = true;
          _isUnlocking = false;
        });
        
        if (mounted) {
          AppSnackBar.warning(context, 'Thiết bị không có khóa bảo mật - Vault mở không cần xác thực');
        }
      } else {
        // User cancelled or failed authentication
        print('❌ Authentication failed');
        setState(() => _isUnlocking = false);
        if (mounted) {
          AppSnackBar.error(context, 'Xác thực thất bại');
        }
      }
    } catch (e) {
      print('❌ Error unlocking vault: $e');
      setState(() => _isUnlocking = false);
      if (mounted) {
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
        AppSnackBar.error(context, 'Lỗi tải vault: $e');
      }
    }
  }

  void _lockVault() {
    _vaultService.lock();
    setState(() {
      _isVaultUnlocked = false;
      _vaultItems = [];
    });
    
    // Disable screenshot protection
    ScreenProtector.protectDataLeakageOff();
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
    
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.shield_outlined,
            size: 96,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 24),
          Text(
            'Vault Bảo Mật',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.onSurface,
            ),
          ),

          const SizedBox(height: 32),
          FilledButton.icon(
            onPressed: _isUnlocking ? null : _unlockVault,
            icon: _isUnlocking
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.colorScheme.onPrimary,
                    ),
                  )
                : Icon(_canUseBiometric ? Icons.fingerprint : Icons.lock_open),
            label: Text(
              _isUnlocking 
                  ? 'Đang xác thực...' 
                  : (_canUseBiometric 
                      ? 'Mở khóa với Sinh trắc học' 
                      : 'Mở Vault (Không có bảo mật)')
            ),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            ),
          ),
          if (!_canUseBiometric) ...[
            const SizedBox(height: 16),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 48),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: theme.colorScheme.error,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Thiết bị không có khóa bảo mật.\nHãy cài đặt PIN/vân tay để bảo vệ vault.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ],

        ],
      ),
    );
  }



  Widget _buildVaultGrid() {
    final theme = Theme.of(context);
    final screenWidth = MediaQuery.of(context).size.width;
    
    // Responsive column count
    int columnCount;
    if (screenWidth < 600) {
      columnCount = 3; // Mobile: 3 columns
    } else if (screenWidth < 900) {
      columnCount = 6; // Tablet: 6 columns
    } else if (screenWidth < 1200) {
      columnCount = 8; // Small desktop: 8 columns
    } else {
      columnCount = 12; // Large desktop: 12 columns
    }

    return Column(
      children: [
        // Header bar
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceVariant,
            border: Border(
              bottom: BorderSide(color: theme.colorScheme.outline.withOpacity(0.2)),
            ),
          ),
          child: Row(
            children: [
              Icon(Icons.shield, color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Vault Mở - ${_vaultItems.length} mục',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(Icons.add_circle_outline, color: theme.colorScheme.primary),
                onPressed: _showAddItemDialog,
                tooltip: 'Thêm mục',
              ),
              IconButton(
                icon: Icon(Icons.lock_outline, color: theme.colorScheme.error),
                onPressed: _lockVault,
                tooltip: 'Khóa Vault',
              ),
            ],
          ),
        ),
        // Responsive grid
        Expanded(
          child: _vaultItems.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.key_off,
                          size: 64,
                          color: theme.colorScheme.onSurfaceVariant.withOpacity(0.5),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Vault trống',
                          style: theme.textTheme.titleLarge?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Nhấn + để thêm mục đầu tiên',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columnCount, // Responsive columns
                    childAspectRatio: 1,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: _vaultItems.length + 1,
                  itemBuilder: (context, index) {
                    if (index == _vaultItems.length) {
                      // Add new button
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
    );
  }

  Widget _buildTrashPage() {
    if (_isLoading) {
      return const Center(
        child: M3ELoadingIndicator(size: 46, contained: true),
      );
    }

    if (_deletedNotes.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.delete_outline,
              size: 64,
              color: Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Text(
              'Thùng rác trống',
              style: TextStyle(
                fontSize: 18,
                color: Colors.grey[600],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Các ghi chú đã xóa sẽ tự động bị xóa vĩnh viễn sau 15 ngày',
              style: TextStyle(color: Colors.grey[500]),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadDeletedNotes,
      child: ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: _deletedNotes.length,
        itemBuilder: (context, index) {
          final note = _deletedNotes[index];
          return _buildTrashCard(note);
        },
      ),
    );
  }

  Widget _buildTrashCard(Note note) {
    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');
    final daysInTrash = note.deletedAt != null
        ? DateTime.now().difference(note.deletedAt!).inDays
        : 0;
    final daysRemaining = 15 - daysInTrash;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: ListTile(
        title: Text(
          note.title.isEmpty ? 'Không có tiêu đề' : note.title,
          style: const TextStyle(fontWeight: FontWeight.bold),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (note.deletedAt != null) ...[
              const SizedBox(height: 4),
              Text(
                'Đã xóa: ${_getDeletedDaysText(note.deletedAt!)}',
                style: TextStyle(
                  fontSize: 12,
                  color: daysRemaining < 5 ? Colors.red[700] : Colors.grey[600],
                ),
              ),
              if (daysRemaining > 0)
                Text(
                  'Tự động xóa sau $daysRemaining ngày',
                  style: TextStyle(
                    fontSize: 11,
                    color: daysRemaining < 5 ? Colors.red[500] : Colors.grey[500],
                  ),
                ),
            ],
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.restore, color: Colors.blue),
              onPressed: () => _restoreNote(note),
              tooltip: 'Khôi phục',
            ),
            IconButton(
              icon: const Icon(Icons.delete_forever, color: Colors.red),
              onPressed: () => _permanentDeleteNote(note),
              tooltip: 'Xóa vĩnh viễn',
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _authService.removeListener(_handleAuthChange);
    // Ensure screenshot protection is cleared when leaving the screen
    ScreenProtector.protectDataLeakageOff();
    _pageController.dispose();
    super.dispose();
  }
}
