import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../providers/theme_provider.dart';
import '../services/sync_service.dart';
import '../services/ai_service.dart';
import '../services/auth_service.dart';
import '../models/user.dart';
import '../widgets/app_snackbar.dart';
import 'archive_screen.dart';
import 'login_screen.dart';
import 'vpn_settings_screen.dart';

class SettingsScreen extends StatefulWidget {
  final ThemeProvider themeProvider;

  const SettingsScreen({super.key, required this.themeProvider});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final SyncService _syncService = SyncService();
  final AiService _aiService = AiService();
  final AuthService _authService = AuthService();
  User? _currentUser;
  bool _isSyncing = false;
  DateTime? _lastSyncTime;
  bool _isColorPickerExpanded = false;

  // AI Settings State
  String _apiKey = ''; 
  String _selectedModel = AiService.modelFlash;
  bool _saveHistory = false;
  bool _isLoadingAiSettings = true;
  final TextEditingController _apiKeyController = TextEditingController();
  String _groqApiKey = ''; 
  final TextEditingController _groqApiKeyController = TextEditingController();

  @override
  void dispose() {
    _apiKeyController.dispose();
    _groqApiKeyController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  Future<void> _loadInitialData() async {
    _currentUser = await _authService.getCurrentUser();
    await _loadAiSettings();
  }

  Future<void> _loadAiSettings() async {
    final key = await _aiService.getApiKey();
    final groqKey = await _aiService.getGroqApiKey();
    final model = await _aiService.getModel();
    final history = await _aiService.getSaveHistory();
    
    if (mounted) {
      setState(() {
        _apiKey = key ?? '';
        _apiKeyController.text = _apiKey;
        _groqApiKey = groqKey ?? '';
        _groqApiKeyController.text = _groqApiKey;
        _selectedModel = model;
        _saveHistory = history;
        _isLoadingAiSettings = false;
      });
    }
  }

  Future<void> _saveApiKey(String key) async {
    await _aiService.saveApiKey(key);
    setState(() => _apiKey = key);
    if (mounted) AppSnackBar.success(context, 'Đã lưu API Key');
  }

  Future<void> _deleteApiKey() async {
    await _aiService.deleteApiKey();
    setState(() {
      _apiKey = '';
      _apiKeyController.clear();
    });
    if (mounted) AppSnackBar.success(context, 'Đã xóa API Key');
  }

  Future<void> _saveGroqApiKey(String key) async {
    await _aiService.saveGroqApiKey(key);
    setState(() => _groqApiKey = key);
    if (mounted) AppSnackBar.success(context, 'Đã lưu Groq API Key');
  }

  Future<void> _deleteGroqApiKey() async {
    await _aiService.deleteGroqApiKey();
    setState(() {
      _groqApiKey = '';
      _groqApiKeyController.clear();
    });
    if (mounted) AppSnackBar.success(context, 'Đã xóa Groq API Key');
  }

  void _confirmDeleteGroqApiKey() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa Groq API Key API Key?'),
        content: const Text('Bạn có chắc chắn muốn xóa Groq API Key không?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteGroqApiKey();
            },
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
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
      
      if (mounted) {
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
        } else {
          AppSnackBar.error(context, result.message.isNotEmpty 
              ? result.message 
              : 'Đồng bộ thất bại');
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSyncing = false);
        AppSnackBar.error(context, 'Lỗi đồng bộ: $e');
      }
    }
  }

  String _formatLastSync() {
    if (_lastSyncTime == null) return 'Chưa đồng bộ';
    
    final now = DateTime.now();
    final difference = now.difference(_lastSyncTime!);
    
    if (difference.inMinutes < 1) {
      return 'Vừa xong';
    } else if (difference.inMinutes < 60) {
      return '${difference.inMinutes} phút trước';
    } else if (difference.inHours < 24) {
      return '${difference.inHours} giờ trước';
    } else {
      return DateFormat('dd/MM/yyyy HH:mm').format(_lastSyncTime!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cài đặt'),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          // Account Section
          _buildSectionHeader('Tài Khoản', Icons.account_circle_outlined),
          _buildAccountCard(theme),

          const SizedBox(height: 16),

          // Theme Section
          _buildSectionHeader('Giao Diện', Icons.palette_outlined),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                RadioListTile<ThemeMode>(
                  title: const Text('Sáng'),
                  subtitle: const Text('Giao diện sáng'),
                  value: ThemeMode.light,
                  groupValue: widget.themeProvider.themeMode,
                  onChanged: (mode) {
                    if (mode != null) widget.themeProvider.setThemeMode(mode);
                  },
                  secondary: Icon(Icons.light_mode, color: theme.colorScheme.primary),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                RadioListTile<ThemeMode>(
                  title: const Text('Tối'),
                  subtitle: const Text('Giao diện tối'),
                  value: ThemeMode.dark,
                  groupValue: widget.themeProvider.themeMode,
                  onChanged: (mode) {
                    if (mode != null) widget.themeProvider.setThemeMode(mode);
                  },
                  secondary: Icon(Icons.dark_mode, color: theme.colorScheme.primary),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                RadioListTile<ThemeMode>(
                  title: const Text('Theo hệ thống'),
                  subtitle: const Text('Tự động theo cài đặt thiết bị'),
                  value: ThemeMode.system,
                  groupValue: widget.themeProvider.themeMode,
                  onChanged: (mode) {
                    if (mode != null) widget.themeProvider.setThemeMode(mode);
                  },
                  secondary: Icon(Icons.brightness_auto, color: theme.colorScheme.primary),
                ),
              ],
            ),
          ),


          // Expandable Color Picker Section
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 16, 16, 8),
            child: Row(
              children: [
                Icon(Icons.color_lens, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Màu Sắc',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
          
          // Expandable color picker card
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            elevation: 0,
            color: theme.colorScheme.surfaceContainerHigh,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                setState(() {
                  _isColorPickerExpanded = !_isColorPickerExpanded;
                });
              },
              child: Column(
                children: [
                  // Collapsed header (always visible)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        // Current color preview
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: widget.themeProvider.seedColor,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: theme.colorScheme.outline.withOpacity(0.5),
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: widget.themeProvider.seedColor.withOpacity(0.3),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        // Current color name
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.themeProvider.getCurrentColorName(),
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                'Material You',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Expand/collapse icon
                        Icon(
                          _isColorPickerExpanded 
                              ? Icons.expand_less_rounded 
                              : Icons.expand_more_rounded,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                  
                  // Expanded content with proper clipping
                  ClipRect(
                    child: AnimatedSize(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                      child: _isColorPickerExpanded
                          ? _buildColorPicker(theme)
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),

          // Sync Section
          _buildSectionHeader('Đồng Bộ', Icons.sync),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.cloud_sync, color: theme.colorScheme.primary),
                  title: const Text('Đồng bộ hóa'),
                  subtitle: Text(
                    'Lần cuối: ${_formatLastSync()}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: FilledButton.icon(
                    onPressed: _isSyncing ? null : _performManualSync,
                    icon: _isSyncing
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: theme.colorScheme.onPrimary,
                            ),
                          )
                        : const Icon(Icons.sync),
                    label: Text(_isSyncing ? 'Đang đồng bộ...' : 'Đồng bộ ngay'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),

          // VPN / Tunnel Section
          _buildSectionHeader('Mạng Riêng Ảo (VPN)', Icons.vpn_lock_rounded),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: ListTile(
              leading: Icon(Icons.shield_outlined, color: theme.colorScheme.primary),
              title: const Text('Tailscale VPN'),
              subtitle: const Text('Tự nhập cấu hình server, proxy & trạng thái tunnel'),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const VpnSettingsScreen(),
                  ),
                );
              },
            ),
          ),

          const SizedBox(height: 24),

          // Security Section
          _buildSectionHeader('Bảo Mật', Icons.security),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.shield, color: theme.colorScheme.primary),
                  title: const Text('Vault Bảo Mật'),
                  subtitle: const Text('Lưu trữ mật khẩu an toàn (chỉ local)'),
                  trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                  onTap: () {
                    // Navigate to Archive screen (Vault tab)
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => const ArchiveScreen(),
                      ),
                    );
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: Icon(Icons.fingerprint, color: theme.colorScheme.primary),
                  title: const Text('Sinh trắc học'),
                  subtitle: const Text('Bảo vệ Vault bằng vân tay/khuôn mặt'),
                  trailing: Icon(
                    Icons.info_outline,
                    size: 20,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Sinh trắc học'),
                        content: const Text(
                          'Sinh trắc học được sử dụng để bảo vệ Vault Bảo Mật. '
                          'Bạn có thể cài đặt sinh trắc học trong phần Cài đặt thiết bị.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Đóng'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),

          // AI Section
          _buildSectionHeader('Trí Tuệ Nhân Tạo (AI)', Icons.auto_awesome),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                _isLoadingAiSettings
                    ? const Padding(
                        padding: EdgeInsets.all(16.0),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: TextField(
                              controller: _apiKeyController,
                              obscureText: true,
                              obscuringCharacter: '•',
                              decoration: InputDecoration(
                                labelText: 'Gemini API Key',
                                hintText: 'Nhập API Key...',
                                filled: true,
                                fillColor: theme.colorScheme.surfaceContainerHighest.withOpacity(0.3),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide(
                                    color: theme.colorScheme.primary,
                                    width: 1.5,
                                  ),
                                ),
                                prefixIcon: Icon(Icons.vpn_key_outlined, color: theme.colorScheme.primary),
                                suffixIcon: _apiKeyController.text != _apiKey
                                    ? IconButton(
                                        icon: const Icon(Icons.save, color: Colors.blue),
                                        onPressed: () => _saveApiKey(_apiKeyController.text),
                                        tooltip: 'Lưu API Key',
                                      )
                                    : (_apiKey.isNotEmpty
                                        ? IconButton(
                                            icon: const Icon(Icons.delete_outline, color: Colors.red),
                                            onPressed: _confirmDeleteApiKey,
                                            tooltip: 'Xóa API Key',
                                          )
                                        : null),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              ),
                              onChanged: (value) {
                                // Rebuild to update suffix icon state
                                setState(() {});
                              },
                              onSubmitted: (value) {
                                _saveApiKey(value);
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: TextField(
                              controller: _groqApiKeyController,
                              obscureText: true,
                              obscuringCharacter: '•',
                              decoration: InputDecoration(
                                labelText: 'Groq API Key',
                                hintText: 'Nhập Groq API Key...',
                                filled: true,
                                fillColor: theme.colorScheme.surfaceContainerHighest.withOpacity(0.3),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide(
                                    color: theme.colorScheme.primary,
                                    width: 1.5,
                                  ),
                                ),
                                prefixIcon: Icon(Icons.bolt, color: theme.colorScheme.tertiary), // Different icon or color
                                suffixIcon: _groqApiKeyController.text != _groqApiKey
                                    ? IconButton(
                                        icon: const Icon(Icons.save, color: Colors.blue),
                                        onPressed: () => _saveGroqApiKey(_groqApiKeyController.text),
                                        tooltip: 'Lưu Groq API Key',
                                      )
                                    : (_groqApiKey.isNotEmpty
                                        ? IconButton(
                                            icon: const Icon(Icons.delete_outline, color: Colors.red),
                                            onPressed: _confirmDeleteGroqApiKey,
                                            tooltip: 'Xóa Groq API Key',
                                          )
                                        : null),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              ),
                              onChanged: (value) {
                                // Rebuild to update suffix icon state
                                setState(() {});
                              },
                              onSubmitted: (value) {
                                _saveGroqApiKey(value);
                              },
                            ),
                          ),
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          SwitchListTile(
                            secondary: Icon(Icons.history, color: theme.colorScheme.primary),
                            title: const Text('Lưu lịch sử chat'),
                            subtitle: const Text('Lưu lại nội dung trò chuyện vào máy'),
                            value: _saveHistory,
                            onChanged: (bool value) async {
                              await _aiService.setSaveHistory(value);
                              setState(() => _saveHistory = value);
                            },
                          ),
                          const Divider(height: 1, indent: 16, endIndent: 16),
                          ListTile(
                            leading: Icon(Icons.delete_sweep, color: theme.colorScheme.error),
                            title: Text(
                              'Xóa lịch sử chat',
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                            subtitle: const Text('Xóa toàn bộ nội dung đã lưu'),
                            onTap: _confirmClearHistory,
                          ),
                        ],
                      ),
              ],
            ),
          ),
          
          const SizedBox(height: 24),

          // App Info
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Icon(
                  Icons.note_alt_outlined,
                  size: 48,
                  color: theme.colorScheme.onSurfaceVariant.withOpacity(0.5),
                ),
                const SizedBox(height: 8),
                Text(
                  'Ghi Chú',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Phiên bản 1.1.0',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant.withOpacity(0.7),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 16, 16, 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  /// Build the expanded color picker content
  Widget _buildColorPicker(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 24),
          
          Text(
            'Chọn màu và phong cách',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Mỗi màu có 4 biến thể phong cách',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          
          // Color families grid
          ...ThemeProvider.colorFamilies.map((family) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Family name
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      family.name,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  // 4 variations in a row
                  Row(
                    children: ColorSchemeType.values.map((type) {
                      final color = family.getVariation(type);
                      final isSelected = widget.themeProvider.seedColor == color &&
                          widget.themeProvider.schemeType == type;
                      
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                widget.themeProvider.setColorScheme(color, type);
                              },
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                height: 56,
                                decoration: BoxDecoration(
                                  color: color,
                                  borderRadius: BorderRadius.circular(12),
                                  border: isSelected
                                      ? Border.all(
                                          color: theme.colorScheme.outline,
                                          width: 2,
                                        )
                                      : null,
                                  boxShadow: isSelected
                                      ? [
                                          BoxShadow(
                                            color: color.withOpacity(0.4),
                                            blurRadius: 8,
                                            spreadRadius: 1,
                                            offset: const Offset(0, 2),
                                          ),
                                        ]
                                      : [
                                          BoxShadow(
                                            color: Colors.black.withOpacity(0.1),
                                            blurRadius: 2,
                                            offset: const Offset(0, 1),
                                          ),
                                        ],
                                ),
                                child: isSelected
                                    ? Center(
                                        child: Icon(
                                          Icons.check_rounded,
                                          color: _getContrastColor(color),
                                          size: 20,
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  // Variation labels
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Cơ bản',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Rực rỡ',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Nhẹ nhàng',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Pastel',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ],
      ),
    );
  }

  /// Helper method to get contrasting color (white or black) for better visibility
  Color _getContrastColor(Color background) {
    // Calculate relative luminance
    final luminance = (0.299 * background.red + 
                       0.587 * background.green + 
                       0.114 * background.blue) / 255;
    
    // Return white for dark colors, black for light colors
    return luminance > 0.5 ? Colors.black : Colors.white;
  }

  Widget _buildAccountCard(ThemeData theme) {
    if (_currentUser == null) {
      return Card(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Icon(Icons.person_outline, color: theme.colorScheme.onPrimaryContainer),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Chưa đăng nhập',
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Đăng nhập hoặc tạo tài khoản để đồng bộ ghi chú',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _showLoginDialog,
                  icon: const Icon(Icons.login, size: 18),
                  label: const Text('Đăng nhập / Đăng ký'),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          ListTile(
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.primary,
              child: Text(
                _currentUser!.username[0].toUpperCase(),
                style: TextStyle(color: theme.colorScheme.onPrimary),
              ),
            ),
            title: Text(_currentUser!.username),
            subtitle: Text(_currentUser!.email ?? 'ID: ${_currentUser!.id}'),
            trailing: IconButton(
              icon: const Icon(Icons.logout, color: Colors.red),
              onPressed: _handleLogout,
            ),
          ),
        ],
      ),
    );
  }

  void _showLoginDialog() async {
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => LoginScreen(themeProvider: widget.themeProvider),
      ),
    );
    
    // Refresh user state after login
    if (mounted) {
      _currentUser = await _authService.getCurrentUser();
      setState(() {});
    }
  }

  Future<void> _handleLogout() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Đăng xuất'),
        content: const Text(
          'Bạn có muốn xóa toàn bộ dữ liệu local của tài khoản này không?\n\n'
          '⚠️ Nếu chọn "Xóa dữ liệu", tất cả ghi chú, chat và cài đặt sẽ bị xóa ngay lập tức!',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Chỉ đăng xuất'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Colors.red,
            ),
            child: const Text('Xóa dữ liệu'),
          ),
        ],
      ),
    );

    if (result == null) return; // User cancelled

    await _authService.logout(deleteData: result);
    setState(() {
      _currentUser = null;
    });
    
    if (mounted) {
      AppSnackBar.success(
        context, 
        result ? 'Đã đăng xuất và xóa dữ liệu' : 'Đã đăng xuất',
      );
    }
  }

  void _confirmDeleteApiKey() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa API Key?'),
        content: const Text('Bạn có chắc chắn muốn xóa API Key khỏi cơ sở dữ liệu không?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () {
              _deleteApiKey();
              Navigator.pop(context);
            },
            child: const Text('Xóa', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _confirmClearHistory() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xóa lịch sử chat?'),
        content: const Text('Toàn bộ lịch sử chat sẽ bị xóa vĩnh viễn.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () async {
              await _aiService.clearHistory();
              Navigator.pop(context);
              if (mounted) AppSnackBar.success(context, 'Đã xóa lịch sử chat');
            },
            child: const Text('Xóa', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }
}

