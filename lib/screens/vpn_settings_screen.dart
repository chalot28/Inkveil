import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/vpn_service.dart';
import '../widgets/app_snackbar.dart';

class VpnSettingsScreen extends StatefulWidget {
  const VpnSettingsScreen({super.key});

  @override
  State<VpnSettingsScreen> createState() => _VpnSettingsScreenState();
}

class _VpnSettingsScreenState extends State<VpnSettingsScreen> {
  final VpnService _vpnService = VpnService();
  final TextEditingController _serverNameController = TextEditingController();
  final TextEditingController _lanIpController = TextEditingController();
  final TextEditingController _tailscaleIpController = TextEditingController();
  final TextEditingController _portController = TextEditingController();
  final TextEditingController _socksAddrController = TextEditingController();
  final TextEditingController _nodeHostnameController = TextEditingController();
  final TextEditingController _authKeyController = TextEditingController();

  VpnConfig _config = const VpnConfig();
  VpnStatus? _status;
  bool _isLoading = true;
  bool _isChecking = false;
  bool _isOperating = false;
  bool _obscureAuthKey = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _serverNameController.dispose();
    _lanIpController.dispose();
    _tailscaleIpController.dispose();
    _portController.dispose();
    _socksAddrController.dispose();
    _nodeHostnameController.dispose();
    _authKeyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final config = await _vpnService.loadConfig();
    final authKey = await _vpnService.getAuthKey();
    if (!mounted) return;
    setState(() {
      _config = config;
      _serverNameController.text = config.serverName;
      _lanIpController.text = config.lanIp;
      _tailscaleIpController.text = config.tailscaleIp;
      _portController.text = config.port.toString();
      _socksAddrController.text = config.socksAddr;
      _nodeHostnameController.text = config.nodeHostname;
      _authKeyController.text = authKey ?? '';
      _isLoading = false;
    });
    await _checkStatus();
  }

  Future<void> _checkStatus() async {
    if (_isChecking) return;
    setState(() => _isChecking = true);
    final status = await _vpnService.checkStatus(_config);
    if (!mounted) return;
    setState(() {
      _status = status;
      _isChecking = false;
    });
  }

  Future<void> _saveConfig() async {
    final serverName = _serverNameController.text.trim();
    final lanIp = _lanIpController.text.trim();
    final tailscaleIp = _tailscaleIpController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final socksAddr = _socksAddrController.text.trim();
    final nodeHostname = _nodeHostnameController.text.trim();

    if (lanIp.isNotEmpty && !VpnConfig.isValidHost(lanIp)) {
      AppSnackBar.error(context, 'IP LAN không hợp lệ');
      return;
    }
    if (tailscaleIp.isNotEmpty && !VpnConfig.isValidHost(tailscaleIp)) {
      AppSnackBar.error(context, 'IP / Hostname Tailscale không hợp lệ');
      return;
    }
    if (port == null || port < 1 || port > 65535) {
      AppSnackBar.error(context, 'Cổng phải nằm trong khoảng 1–65535');
      return;
    }
    if (socksAddr.isNotEmpty && !VpnConfig.isValidHostPort(socksAddr)) {
      AppSnackBar.error(context, 'Địa chỉ Proxy SOCKS5 phải có dạng host:port');
      return;
    }

    final updated = _config.copyWith(
      serverName: serverName,
      lanIp: lanIp,
      tailscaleIp: tailscaleIp,
      port: port,
      socksAddr: socksAddr.isNotEmpty ? socksAddr : '127.0.0.1:10555',
      nodeHostname: nodeHostname.isNotEmpty ? nodeHostname : 'inkveil-app',
    );
    await _vpnService.saveConfig(updated);
    await _vpnService.saveAuthKey(_authKeyController.text);

    if (!mounted) return;
    setState(() => _config = updated);
    AppSnackBar.success(context, 'Đã lưu cấu hình tunnel Tailscale');
    await _checkStatus();
  }

  Future<void> _connect() async {
    if (_isOperating) return;
    setState(() => _isOperating = true);
    final result = await _vpnService.connectLocalTailscale();
    if (!mounted) return;
    setState(() => _isOperating = false);
    if (result.success) {
      AppSnackBar.success(context, result.message);
    } else if (result.authUrl != null) {
      await _copyToClipboard(result.authUrl!, 'Đã sao chép link xác thực Tailscale');
    } else {
      AppSnackBar.info(context, result.message);
    }
    await _checkStatus();
  }

  Future<void> _disconnect() async {
    if (_isOperating) return;
    setState(() => _isOperating = true);
    final result = await _vpnService.disconnectLocalTailscale();
    if (!mounted) return;
    setState(() => _isOperating = false);
    if (result.success) {
      AppSnackBar.success(context, result.message);
    } else {
      AppSnackBar.info(context, result.message);
    }
    await _checkStatus();
  }

  Future<void> _copyToClipboard(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppSnackBar.success(context, message);
  }

  Color _statusColor(ThemeData theme, VpnConnectionState state) {
    switch (state) {
      case VpnConnectionState.connected:
        return Colors.green;
      case VpnConnectionState.lanOnly:
        return Colors.orange;
      case VpnConnectionState.needsLogin:
        return Colors.amber.shade700;
      case VpnConnectionState.disconnected:
      case VpnConnectionState.error:
        return theme.colorScheme.error;
      case VpnConnectionState.unconfigured:
        return theme.colorScheme.outline;
    }
  }

  IconData _statusIcon(VpnConnectionState state) {
    switch (state) {
      case VpnConnectionState.connected:
        return Icons.verified_user_rounded;
      case VpnConnectionState.lanOnly:
        return Icons.lan_rounded;
      case VpnConnectionState.needsLogin:
        return Icons.login_rounded;
      case VpnConnectionState.disconnected:
      case VpnConnectionState.error:
        return Icons.gpp_bad_outlined;
      case VpnConnectionState.unconfigured:
        return Icons.settings_ethernet_rounded;
    }
  }

  String _statusLabel(VpnConnectionState state) {
    switch (state) {
      case VpnConnectionState.connected:
        return 'Đã kết nối qua Tailscale';
      case VpnConnectionState.lanOnly:
        return 'Kết nối LAN nội bộ';
      case VpnConnectionState.needsLogin:
        return 'Cần đăng nhập Tailscale';
      case VpnConnectionState.disconnected:
        return 'Chưa kết nối';
      case VpnConnectionState.error:
        return 'Lỗi kiểm tra';
      case VpnConnectionState.unconfigured:
        return 'Chưa cấu hình';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('VPN & Tunnel (Tailscale)'),
        actions: [
          IconButton(
            onPressed: _isChecking ? null : _checkStatus,
            icon: _isChecking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            tooltip: 'Kiểm tra kết nối',
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildStatusCard(theme),
                const SizedBox(height: 16),
                _buildConfigCard(theme),
                const SizedBox(height: 16),
                _buildGuideCard(theme),
              ],
            ),
    );
  }

  Widget _buildStatusCard(ThemeData theme) {
    final status = _status;
    final state = status?.state ?? VpnConnectionState.unconfigured;
    final color = _statusColor(theme, state);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(_statusIcon(state), color: color),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _statusLabel(state),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status?.message ?? 'Đang kiểm tra trạng thái...',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (status?.reachableHost != null || status?.selfTailscaleIp != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (status?.reachableHost != null)
                    Chip(
                      avatar: const Icon(Icons.dns_outlined, size: 16),
                      label: Text('Đích: ${status!.reachableHost}:${_config.port}'),
                    ),
                  if (status?.latencyMs != null)
                    Chip(
                      avatar: const Icon(Icons.speed_rounded, size: 16),
                      label: Text('${status!.latencyMs} ms'),
                    ),
                  if (status?.selfTailscaleIp != null)
                    Chip(
                      avatar: const Icon(Icons.devices_rounded, size: 16),
                      label: Text('Máy này: ${status!.selfTailscaleIp}'),
                    ),
                  if (status?.embeddedCoreAvailable == true)
                    Chip(
                      avatar: const Icon(Icons.memory_rounded, size: 16),
                      label: Text(
                        status?.embeddedCoreRunning == true
                            ? 'Lõi Go tsnet: Đang chạy'
                            : 'Lõi Go tsnet: Sẵn sàng',
                      ),
                    ),
                  if (status?.socksAddr != null &&
                      status!.socksAddr!.isNotEmpty)
                    Chip(
                      avatar: const Icon(Icons.swap_horiz_rounded, size: 16),
                      label: Text('SOCKS5: ${status.socksAddr}'),
                    ),
                ],
              ),
            ],
            if (status?.authUrl != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _copyToClipboard(
                  status!.authUrl!,
                  'Đã sao chép link xác thực Tailscale',
                ),
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Sao chép link xác thực Tailscale'),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _isOperating ? null : _connect,
                    icon: const Icon(Icons.vpn_lock_rounded, size: 18),
                    label: Text(
                      (status?.embeddedCoreAvailable == true ||
                              status?.cliAvailable == true)
                          ? 'Kết nối'
                          : 'Hướng dẫn bật',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isChecking ? null : _checkStatus,
                    icon: const Icon(Icons.network_check_rounded, size: 18),
                    label: const Text('Kiểm tra'),
                  ),
                ),
                if (status?.embeddedCoreRunning == true ||
                    status?.cliAvailable == true) ...[
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: _isOperating ? null : _disconnect,
                    icon: const Icon(Icons.power_settings_new_rounded),
                    tooltip: 'Ngắt Tailscale',
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConfigCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cấu hình tunnel',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _serverNameController,
              decoration: const InputDecoration(
                labelText: 'Tên server (tùy chọn)',
                hintText: 'my-server',
                prefixIcon: Icon(Icons.dns_rounded),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tailscaleIpController,
              decoration: InputDecoration(
                labelText: 'IP Tailscale hoặc MagicDNS',
                hintText: '100.x.y.z hoặc my-server.ts.net',
                prefixIcon: const Icon(Icons.shield_outlined),
                border: const OutlineInputBorder(),
                suffixIcon: _tailscaleIpController.text.trim().isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.copy_rounded),
                        tooltip: 'Sao chép IP Tailscale',
                        onPressed: () => _copyToClipboard(
                          _tailscaleIpController.text.trim(),
                          'Đã sao chép IP Tailscale',
                        ),
                      )
                    : null,
              ),
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _lanIpController,
                    decoration: const InputDecoration(
                      labelText: 'IP LAN dự phòng (tùy chọn)',
                      hintText: '192.168.1.10',
                      prefixIcon: Icon(Icons.router_outlined),
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _portController,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      hintText: '8080',
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _socksAddrController,
                    decoration: const InputDecoration(
                      labelText: 'Local Proxy SOCKS5',
                      hintText: '127.0.0.1:10555',
                      prefixIcon: Icon(Icons.swap_horiz_rounded),
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _nodeHostnameController,
                    decoration: const InputDecoration(
                      labelText: 'Tên node',
                      hintText: 'inkveil-app',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _authKeyController,
              obscureText: _obscureAuthKey,
              decoration: InputDecoration(
                labelText: 'Tailscale Auth Key (tùy chọn)',
                hintText: 'tskey-auth-...',
                helperText: 'Chỉ lưu cục bộ trong Keychain/Keystore, không đồng bộ.',
                prefixIcon: const Icon(Icons.key_rounded),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureAuthKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscureAuthKey = !_obscureAuthKey),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _saveConfig,
                icon: const Icon(Icons.save_rounded),
                label: const Text('Lưu cấu hình & Kiểm tra'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGuideCard(ThemeData theme) {
    return Card(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.info_outline_rounded, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Cách kết nối nhanh',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            const Text(
              '1. Cài và đăng nhập Tailscale trên server riêng của bạn.\n'
              '2. Tự nhập IP Tailscale (100.x.y.z) hoặc tên MagicDNS, cổng, và địa chỉ SOCKS5 proxy cục bộ ở form trên.\n'
              '3. Mọi thông tin cấu hình & Auth Key chỉ lưu cục bộ trên máy bạn, không ghi cứng vào mã nguồn.',
            ),
          ],
        ),
      ),
    );
  }
}
