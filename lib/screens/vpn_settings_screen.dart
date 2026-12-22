import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/vpn_service.dart';
import '../theme/m3e_tokens.dart';
import '../widgets/app_snackbar.dart';

class VpnSettingsScreen extends StatefulWidget {
  const VpnSettingsScreen({super.key});

  @override
  State<VpnSettingsScreen> createState() => _VpnSettingsScreenState();
}

class _VpnSettingsScreenState extends State<VpnSettingsScreen> {
  final VpnService _vpnService = VpnService();
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _lanIpController = TextEditingController();
  final TextEditingController _portController = TextEditingController();
  final TextEditingController _socksAddrController = TextEditingController();
  final TextEditingController _proxyAddrController = TextEditingController();
  final TextEditingController _proxyUserController = TextEditingController();
  final TextEditingController _proxyPassController = TextEditingController();
  final TextEditingController _nodeHostnameController = TextEditingController();
  final TextEditingController _authKeyController = TextEditingController();

  VpnConfig _config = const VpnConfig();
  VpnMode _selectedMode = VpnMode.tailscale;
  VpnStatus? _status;
  bool _isLoading = true;
  bool _isChecking = false;
  bool _isOperating = false;
  bool _obscureAuthKey = true;
  bool _obscureProxyPass = true;
  bool _showAdvanced = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hostController.dispose();
    _lanIpController.dispose();
    _portController.dispose();
    _socksAddrController.dispose();
    _proxyAddrController.dispose();
    _proxyUserController.dispose();
    _proxyPassController.dispose();
    _nodeHostnameController.dispose();
    _authKeyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final config = await _vpnService.loadConfig();
    final authKey = await _vpnService.getAuthKey();
    final proxyPass = await _vpnService.getProxyPassword();
    if (!mounted) return;
    setState(() {
      _config = config;
      _selectedMode = config.mode;
      _hostController.text = config.tailscaleIp;
      _lanIpController.text = config.lanIp;
      _portController.text = config.port.toString();
      _socksAddrController.text = config.socksAddr;
      _proxyAddrController.text = config.proxyAddr;
      _proxyUserController.text = config.proxyUsername;
      _proxyPassController.text = proxyPass ?? '';
      _nodeHostnameController.text = config.nodeHostname;
      _authKeyController.text = authKey ?? '';
      _isLoading = false;
    });
    await _checkStatus();
  }

  VpnConfig? _buildValidatedConfig() {
    final host = _hostController.text.trim();
    final lanIp = _lanIpController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final socksAddr = _socksAddrController.text.trim();
    final proxyAddr = _proxyAddrController.text.trim();
    final proxyUser = _proxyUserController.text.trim();
    final nodeHostname = _nodeHostnameController.text.trim();

    if (host.isNotEmpty && !VpnConfig.isValidHost(host)) {
      AppSnackBar.error(context, 'Địa chỉ server không hợp lệ');
      return null;
    }
    if (lanIp.isNotEmpty && !VpnConfig.isValidHost(lanIp)) {
      AppSnackBar.error(context, 'IP LAN không hợp lệ');
      return null;
    }
    if (port == null || port < 1 || port > 65535) {
      AppSnackBar.error(context, 'Cổng phải từ 1–65535');
      return null;
    }
    if (_selectedMode == VpnMode.tailscale &&
        socksAddr.isNotEmpty &&
        !VpnConfig.isValidHostPort(socksAddr)) {
      AppSnackBar.error(context, 'Proxy phải có dạng host:port');
      return null;
    }
    if ((_selectedMode == VpnMode.socks5 ||
            _selectedMode == VpnMode.httpProxy) &&
        proxyAddr.isNotEmpty &&
        !VpnConfig.isValidHostPort(proxyAddr)) {
      AppSnackBar.error(context, 'Proxy phải có dạng host:port');
      return null;
    }

    return _config.copyWith(
      mode: _selectedMode,
      lanIp: lanIp,
      tailscaleIp: host,
      port: port,
      socksAddr: socksAddr.isNotEmpty ? socksAddr : '127.0.0.1:10555',
      proxyAddr: proxyAddr,
      proxyUsername: proxyUser,
      nodeHostname: nodeHostname.isNotEmpty ? nodeHostname : 'inkveil-app',
    );
  }

  Future<void> _saveConfig() async {
    final updated = _buildValidatedConfig();
    if (updated == null) return;

    await _vpnService.saveConfig(updated);
    await _vpnService.saveAuthKey(_authKeyController.text);
    await _vpnService.saveProxyPassword(_proxyPassController.text);

    if (!mounted) return;
    setState(() => _config = updated);
    AppSnackBar.success(context, 'Đã lưu ${updated.mode.displayName}');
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

  Future<void> _connect() async {
    if (_isOperating) return;
    setState(() => _isOperating = true);
    final result = await _vpnService.connectLocalTailscale();
    if (!mounted) return;
    setState(() => _isOperating = false);
    if (result.success) {
      AppSnackBar.success(context, result.message);
    } else if (result.authUrl != null) {
      await _copy(result.authUrl!, 'Đã sao chép link xác thực');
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

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppSnackBar.success(context, message);
  }

  Color _accentFor(ColorScheme cs, VpnConnectionState state) {
    switch (state) {
      case VpnConnectionState.connected:
        return M3ETokens.vaultSafeEmerald;
      case VpnConnectionState.lanOnly:
      case VpnConnectionState.needsLogin:
        return M3ETokens.vaultOpenAmber;
      case VpnConnectionState.disconnected:
      case VpnConnectionState.error:
        return cs.error;
      case VpnConnectionState.unconfigured:
        return cs.outline;
    }
  }

  String _titleFor(VpnConnectionState state) {
    switch (state) {
      case VpnConnectionState.connected:
        return 'Đã kết nối';
      case VpnConnectionState.lanOnly:
        return 'Chỉ nội bộ LAN';
      case VpnConnectionState.needsLogin:
        return 'Cần đăng nhập';
      case VpnConnectionState.disconnected:
        return 'Chưa kết nối';
      case VpnConnectionState.error:
        return 'Lỗi kiểm tra';
      case VpnConnectionState.unconfigured:
        return 'Chưa cấu hình';
    }
  }

  String _metaLine(VpnStatus? status) {
    if (status == null) return 'Đang kiểm tra trạng thái...';
    final parts = <String>[status.mode.displayName];
    if (status.latencyMs != null) parts.add('${status.latencyMs} ms');
    if (status.selfTailscaleIp != null) parts.add(status.selfTailscaleIp!);
    if (status.embeddedCoreRunning && status.mode == VpnMode.tailscale) {
      parts.add('Go');
    }
    return parts.join(' • ');
  }

  InputDecoration _m3eInput(
    ColorScheme cs, {
    required String label,
    String? hint,
    String? helper,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      filled: true,
      fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: cs.primary, width: 1.6),
      ),
      suffixIcon: suffix,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('VPN & Proxy'),
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            onPressed: _isChecking ? null : _checkStatus,
            icon: _isChecking
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            tooltip: 'Kiểm tra lại',
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                _buildHeroStatus(theme, cs),
                const SizedBox(height: 20),
                _buildModePills(cs),
                const SizedBox(height: 16),
                _buildConfigSurface(theme, cs),
              ],
            ),
    );
  }

  Widget _buildHeroStatus(ThemeData theme, ColorScheme cs) {
    final status = _status;
    final state = status?.state ?? VpnConnectionState.unconfigured;
    final accent = _accentFor(cs, state);
    final isTailscale = _config.mode == VpnMode.tailscale;
    final canDisconnect = isTailscale &&
        (status?.embeddedCoreRunning == true || status?.cliAvailable == true);

    return AnimatedContainer(
      duration: M3ETokens.springDuration,
      curve: M3ETokens.springCurve,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                _metaLine(status),
                style: M3ETokens.monoStyle(
                  fontSize: 12,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            _titleFor(state),
            style: theme.textTheme.headlineSmall,
          ),
          if (status?.message.isNotEmpty == true) ...[
            const SizedBox(height: 4),
            Text(
              status!.message,
              style: theme.textTheme.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (status?.authUrl != null) ...[
            const SizedBox(height: 12),
            TextButton(
              onPressed: () => _copy(status!.authUrl!, 'Đã sao chép link xác thực'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                foregroundColor: accent,
              ),
              child: const Text('Sao chép link đăng nhập'),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              if (isTailscale) ...[
                Expanded(
                  child: FilledButton(
                    onPressed: _isOperating ? null : _connect,
                    style: FilledButton.styleFrom(
                      shape: const StadiumBorder(),
                      minimumSize: const Size.fromHeight(44),
                    ),
                    child: const Text('Kết nối', maxLines: 1),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: FilledButton.tonal(
                  onPressed: _isChecking ? null : _checkStatus,
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: const Text('Kiểm tra', maxLines: 1),
                ),
              ),
              if (canDisconnect) ...[
                const SizedBox(width: 10),
                IconButton.filledTonal(
                  onPressed: _isOperating ? null : _disconnect,
                  icon: const Icon(Icons.power_settings_new_rounded, size: 20),
                  tooltip: 'Ngắt',
                  style: IconButton.styleFrom(
                    minimumSize: const Size(44, 44),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildModePills(ColorScheme cs) {
    final labels = {
      VpnMode.tailscale: 'Tailscale',
      VpnMode.socks5: 'SOCKS5',
      VpnMode.httpProxy: 'HTTP',
      VpnMode.direct: 'Khác',
    };

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: VpnMode.values.map((mode) {
          final selected = _selectedMode == mode;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GestureDetector(
              onTap: () => setState(() => _selectedMode = mode),
              child: AnimatedContainer(
                duration: M3ETokens.springDuration,
                curve: M3ETokens.springCurve,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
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
                  labels[mode]!,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? cs.onPrimary : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildConfigSurface(ThemeData theme, ColorScheme cs) {
    final isTailscale = _selectedMode == VpnMode.tailscale;
    final isProxy =
        _selectedMode == VpnMode.socks5 || _selectedMode == VpnMode.httpProxy;
    final isDirect = _selectedMode == VpnMode.direct;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(M3ETokens.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isProxy) ...[
            TextField(
              controller: _proxyAddrController,
              style: M3ETokens.monoStyle(fontSize: 14, color: cs.onSurface),
              keyboardType: TextInputType.url,
              decoration: _m3eInput(
                cs,
                label: _selectedMode == VpnMode.socks5
                    ? 'Proxy SOCKS5'
                    : 'Proxy HTTP',
                hint: '127.0.0.1:1080',
              ),
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _hostController,
                  style: M3ETokens.monoStyle(fontSize: 14, color: cs.onSurface),
                  keyboardType: TextInputType.url,
                  decoration: _m3eInput(
                    cs,
                    label: isTailscale
                        ? 'IP / MagicDNS'
                        : isProxy
                            ? 'Đích kiểm tra'
                            : 'Host / IP',
                    hint: isTailscale ? '100.x.y.z' : 'example.com',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 1,
                child: TextField(
                  controller: _portController,
                  style: M3ETokens.monoStyle(fontSize: 14, color: cs.onSurface),
                  keyboardType: TextInputType.number,
                  decoration: _m3eInput(cs, label: 'Port', hint: '8080'),
                ),
              ),
            ],
          ),
          if (isTailscale) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _authKeyController,
              obscureText: _obscureAuthKey,
              style: M3ETokens.monoStyle(fontSize: 13.5, color: cs.onSurface),
              decoration: _m3eInput(
                cs,
                label: 'Auth Key',
                hint: 'tskey-auth-...',
                helper: 'Để trống nếu muốn đăng nhập qua trình duyệt.',
                suffix: IconButton(
                  icon: Icon(
                    _obscureAuthKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _obscureAuthKey = !_obscureAuthKey),
                ),
              ),
            ),
          ],
          if (isDirect) ...[
            const SizedBox(height: 10),
            Text(
              'Hỗ trợ WireGuard, ZeroTier, OpenVPN, WARP hoặc mạng nội bộ.',
              style: theme.textTheme.bodyMedium,
            ),
          ],
          const SizedBox(height: 8),
          InkWell(
            onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Row(
                children: [
                  Text(
                    'Nâng cao',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    _showAdvanced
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
            child: _showAdvanced
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      children: [
                        if (isTailscale || isDirect) ...[
                          TextField(
                            controller: _lanIpController,
                            style: M3ETokens.monoStyle(
                              fontSize: 14,
                              color: cs.onSurface,
                            ),
                            keyboardType: TextInputType.url,
                            decoration: _m3eInput(
                              cs,
                              label: 'IP LAN dự phòng',
                              hint: '192.168.1.10',
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (isTailscale) ...[
                          TextField(
                            controller: _socksAddrController,
                            style: M3ETokens.monoStyle(
                              fontSize: 14,
                              color: cs.onSurface,
                            ),
                            keyboardType: TextInputType.url,
                            decoration: _m3eInput(
                              cs,
                              label: 'Proxy SOCKS5 cục bộ',
                              hint: '127.0.0.1:10555',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _nodeHostnameController,
                            style: M3ETokens.monoStyle(
                              fontSize: 14,
                              color: cs.onSurface,
                            ),
                            decoration: _m3eInput(
                              cs,
                              label: 'Tên node',
                              hint: 'inkveil-app',
                            ),
                          ),
                        ],
                        if (isProxy) ...[
                          TextField(
                            controller: _proxyUserController,
                            decoration: _m3eInput(cs, label: 'Username'),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _proxyPassController,
                            obscureText: _obscureProxyPass,
                            decoration: _m3eInput(
                              cs,
                              label: 'Password',
                              helper: 'Lưu cục bộ, không đồng bộ.',
                              suffix: IconButton(
                                icon: Icon(
                                  _obscureProxyPass
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 20,
                                ),
                                onPressed: () => setState(
                                  () => _obscureProxyPass = !_obscureProxyPass,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saveConfig,
              style: FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size.fromHeight(48),
              ),
              child: const Text('Lưu cấu hình'),
            ),
          ),
        ],
      ),
    );
  }
}
