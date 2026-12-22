import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vpn_native_bridge.dart';

enum VpnMode {
  tailscale,
  socks5,
  httpProxy,
  direct;

  String get storageKey => name;

  String get displayName {
    switch (this) {
      case VpnMode.tailscale:
        return 'Tailscale';
      case VpnMode.socks5:
        return 'SOCKS5';
      case VpnMode.httpProxy:
        return 'HTTP Proxy';
      case VpnMode.direct:
        return 'VPN khác / Direct';
    }
  }

  String get badgePrefix {
    switch (this) {
      case VpnMode.tailscale:
        return 'VPN';
      case VpnMode.socks5:
        return 'SOCKS5';
      case VpnMode.httpProxy:
        return 'HTTP';
      case VpnMode.direct:
        return 'Net';
    }
  }

  static VpnMode fromStorage(String? raw) {
    for (final mode in VpnMode.values) {
      if (mode.name == raw) return mode;
    }
    return VpnMode.tailscale;
  }
}

enum VpnConnectionState {
  connected,
  lanOnly,
  disconnected,
  needsLogin,
  unconfigured,
  error,
}

class VpnConfig {
  final VpnMode mode;
  final String serverName;
  final String lanIp;
  final String tailscaleIp;
  final int port;
  final String socksAddr;
  final String proxyAddr;
  final String proxyUsername;
  final String nodeHostname;
  final bool enabled;

  const VpnConfig({
    this.mode = VpnMode.tailscale,
    this.serverName = '',
    this.lanIp = '',
    this.tailscaleIp = '',
    this.port = 8080,
    this.socksAddr = '127.0.0.1:10555',
    this.proxyAddr = '',
    this.proxyUsername = '',
    this.nodeHostname = 'inkveil-app',
    this.enabled = false,
  });

  bool get hasTailscaleIp => tailscaleIp.trim().isNotEmpty;

  String get displayServerName =>
      serverName.trim().isNotEmpty ? serverName.trim() : preferredHost;

  String get preferredHost =>
      hasTailscaleIp ? tailscaleIp.trim() : lanIp.trim();

  VpnConfig copyWith({
    VpnMode? mode,
    String? serverName,
    String? lanIp,
    String? tailscaleIp,
    int? port,
    String? socksAddr,
    String? proxyAddr,
    String? proxyUsername,
    String? nodeHostname,
    bool? enabled,
  }) {
    return VpnConfig(
      mode: mode ?? this.mode,
      serverName: serverName ?? this.serverName,
      lanIp: lanIp ?? this.lanIp,
      tailscaleIp: tailscaleIp ?? this.tailscaleIp,
      port: port ?? this.port,
      socksAddr: socksAddr ?? this.socksAddr,
      proxyAddr: proxyAddr ?? this.proxyAddr,
      proxyUsername: proxyUsername ?? this.proxyUsername,
      nodeHostname: nodeHostname ?? this.nodeHostname,
      enabled: enabled ?? this.enabled,
    );
  }

  static ({String host, int port})? parseHostPort(String value) {
    final trimmed = value.trim();
    final sep = trimmed.lastIndexOf(':');
    if (sep <= 0 || sep >= trimmed.length - 1) return null;
    final host = trimmed.substring(0, sep).trim();
    final port = int.tryParse(trimmed.substring(sep + 1).trim());
    if (!isValidHost(host) || port == null || port < 1 || port > 65535) {
      return null;
    }
    return (host: host, port: port);
  }

  static bool isValidHostPort(String value) => parseHostPort(value) != null;

  static bool isValidHost(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    final hostPattern = RegExp(r'^[a-zA-Z0-9._-]+$');
    return hostPattern.hasMatch(trimmed);
  }

  static bool isTailscaleIpv4(String value) {
    final parts = value.trim().split('.');
    if (parts.length != 4) return false;
    final nums = parts.map(int.tryParse).toList();
    if (nums.any((n) => n == null || n < 0 || n > 255)) return false;
    // Tailscale CGNAT range: 100.64.0.0/10
    return nums[0] == 100 && nums[1]! >= 64 && nums[1]! <= 127;
  }
}

class VpnCliStatus {
  final bool cliAvailable;
  final String backendState;
  final String? selfIp;
  final String? authUrl;

  const VpnCliStatus({
    required this.cliAvailable,
    this.backendState = 'Unavailable',
    this.selfIp,
    this.authUrl,
  });

  factory VpnCliStatus.unavailable() => const VpnCliStatus(cliAvailable: false);

  static VpnCliStatus parseStatusJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return const VpnCliStatus(
          cliAvailable: true,
          backendState: 'Unknown',
        );
      }
      final backendState =
          (decoded['BackendState'] as String?)?.trim() ?? 'Unknown';
      final authUrl = (decoded['AuthURL'] as String?)?.trim();
      String? selfIp;
      final self = decoded['Self'];
      if (self is Map<String, dynamic>) {
        final ips = self['TailscaleIPs'];
        if (ips is List && ips.isNotEmpty) {
          selfIp = ips.first?.toString();
        }
      }
      return VpnCliStatus(
        cliAvailable: true,
        backendState: backendState,
        selfIp: selfIp,
        authUrl: (authUrl != null && authUrl.isNotEmpty) ? authUrl : null,
      );
    } catch (_) {
      return const VpnCliStatus(
        cliAvailable: true,
        backendState: 'Unknown',
      );
    }
  }
}

class VpnStatus {
  final VpnConnectionState state;
  final VpnMode mode;
  final String message;
  final String? reachableHost;
  final String? selfTailscaleIp;
  final String? authUrl;
  final int? latencyMs;
  final bool cliAvailable;
  final bool embeddedCoreAvailable;
  final bool embeddedCoreRunning;
  final String? socksAddr;
  final DateTime checkedAt;

  const VpnStatus({
    required this.state,
    this.mode = VpnMode.tailscale,
    required this.message,
    this.reachableHost,
    this.selfTailscaleIp,
    this.authUrl,
    this.latencyMs,
    this.cliAvailable = false,
    this.embeddedCoreAvailable = false,
    this.embeddedCoreRunning = false,
    this.socksAddr,
    required this.checkedAt,
  });

  bool get isConnected =>
      state == VpnConnectionState.connected ||
      state == VpnConnectionState.lanOnly;
}

class VpnActionResult {
  final bool success;
  final String message;
  final String? authUrl;

  const VpnActionResult({
    required this.success,
    required this.message,
    this.authUrl,
  });
}

class VpnService {
  static const String _keyMode = 'vpn_mode';
  static const String _keyServerName = 'vpn_server_name';
  static const String _keyLanIp = 'vpn_lan_ip';
  static const String _keyTailscaleIp = 'vpn_tailscale_ip';
  static const String _keyPort = 'vpn_port';
  static const String _keySocksAddr = 'vpn_socks_addr';
  static const String _keyProxyAddr = 'vpn_proxy_addr';
  static const String _keyProxyUsername = 'vpn_proxy_username';
  static const String _keyNodeHostname = 'vpn_node_hostname';
  static const String _keyEnabled = 'vpn_enabled';
  static const String _secureAuthKey = 'inkveil_secure_tailscale_auth_key';
  static const String _secureProxyPassword = 'inkveil_secure_proxy_password';

  final FlutterSecureStorage _secureStorage;
  final VpnNativeBridge _nativeBridge;

  VpnService({
    FlutterSecureStorage? secureStorage,
    VpnNativeBridge? nativeBridge,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _nativeBridge = nativeBridge ?? VpnNativeBridge();

  bool get isEmbeddedCoreAvailable => _nativeBridge.isAvailable;

  bool get isDesktopCliSupported =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  Future<VpnConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    return VpnConfig(
      mode: VpnMode.fromStorage(prefs.getString(_keyMode)),
      serverName: prefs.getString(_keyServerName) ?? '',
      lanIp: prefs.getString(_keyLanIp) ?? '',
      tailscaleIp: prefs.getString(_keyTailscaleIp) ?? '',
      port: prefs.getInt(_keyPort) ?? 8080,
      socksAddr: prefs.getString(_keySocksAddr) ?? '127.0.0.1:10555',
      proxyAddr: prefs.getString(_keyProxyAddr) ?? '',
      proxyUsername: prefs.getString(_keyProxyUsername) ?? '',
      nodeHostname: prefs.getString(_keyNodeHostname) ?? 'inkveil-app',
      enabled: prefs.getBool(_keyEnabled) ?? false,
    );
  }

  Future<void> saveConfig(VpnConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyMode, config.mode.storageKey);
    await prefs.setString(_keyServerName, config.serverName.trim());
    await prefs.setString(_keyLanIp, config.lanIp.trim());
    await prefs.setString(_keyTailscaleIp, config.tailscaleIp.trim());
    await prefs.setInt(_keyPort, config.port);
    await prefs.setString(_keySocksAddr, config.socksAddr.trim());
    await prefs.setString(_keyProxyAddr, config.proxyAddr.trim());
    await prefs.setString(_keyProxyUsername, config.proxyUsername.trim());
    await prefs.setString(_keyNodeHostname, config.nodeHostname.trim());
    await prefs.setBool(_keyEnabled, config.enabled);
  }

  Future<void> saveProxyPassword(String password) async {
    final trimmed = password.trim();
    if (trimmed.isEmpty) {
      await _secureStorage.delete(key: _secureProxyPassword);
    } else {
      await _secureStorage.write(key: _secureProxyPassword, value: trimmed);
    }
  }

  Future<String?> getProxyPassword() async {
    return _secureStorage.read(key: _secureProxyPassword);
  }

  Future<void> saveAuthKey(String authKey) async {
    final trimmed = authKey.trim();
    if (trimmed.isEmpty) {
      await _secureStorage.delete(key: _secureAuthKey);
    } else {
      await _secureStorage.write(key: _secureAuthKey, value: trimmed);
    }
  }

  Future<String?> getAuthKey() async {
    return _secureStorage.read(key: _secureAuthKey);
  }

  Future<void> deleteAuthKey() async {
    await _secureStorage.delete(key: _secureAuthKey);
  }

  Future<VpnCliStatus> queryLocalTailscaleCli() async {
    if (!isDesktopCliSupported) return VpnCliStatus.unavailable();
    try {
      final result = await Process.run(
        'tailscale',
        ['status', '--json'],
      ).timeout(const Duration(seconds: 3));
      if (result.stdout is String && (result.stdout as String).trim().isNotEmpty) {
        return VpnCliStatus.parseStatusJson(result.stdout as String);
      }
      return const VpnCliStatus(
        cliAvailable: true,
        backendState: 'Stopped',
      );
    } catch (_) {
      return VpnCliStatus.unavailable();
    }
  }

  Future<int?> probeTcpPort(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final trimmed = host.trim();
    if (trimmed.isEmpty || port <= 0 || port > 65535) return null;
    final sw = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(trimmed, port, timeout: timeout);
      sw.stop();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }

  Future<({bool ok, int? latencyMs, String message})> probeSocks5Proxy({
    required String proxyAddr,
    required String targetHost,
    required int targetPort,
    String username = '',
    String password = '',
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final parsed = VpnConfig.parseHostPort(proxyAddr);
    if (parsed == null) {
      return (ok: false, latencyMs: null, message: 'Địa chỉ SOCKS5 proxy không hợp lệ.');
    }
    final sw = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(parsed.host, parsed.port, timeout: timeout);
      final useAuth = username.isNotEmpty;
      final greeting = useAuth ? [0x05, 0x02, 0x00, 0x02] : [0x05, 0x01, 0x00];
      socket.add(greeting);
      await socket.flush();

      final it = StreamIterator(socket);
      if (!await it.moveNext().timeout(timeout)) {
        return (ok: false, latencyMs: null, message: 'SOCKS5 proxy không phản hồi.');
      }
      final resp = it.current;
      if (resp.length < 2 || resp[0] != 0x05) {
        return (ok: false, latencyMs: null, message: 'Không phải giao thức SOCKS5.');
      }
      final method = resp[1];
      if (method == 0xFF) {
        return (ok: false, latencyMs: null, message: 'SOCKS5 từ chối phương thức xác thực.');
      }
      if (method == 0x02) {
        final uBytes = utf8.encode(username);
        final pBytes = utf8.encode(password);
        socket.add([0x01, uBytes.length, ...uBytes, pBytes.length, ...pBytes]);
        await socket.flush();
        if (!await it.moveNext().timeout(timeout) ||
            it.current.length < 2 ||
            it.current[1] != 0x00) {
          return (ok: false, latencyMs: null, message: 'Sai tài khoản/mật khẩu SOCKS5.');
        }
      }

      if (targetHost.trim().isNotEmpty && targetPort >= 1 && targetPort <= 65535) {
        final hBytes = utf8.encode(targetHost.trim());
        socket.add([
          0x05, 0x01, 0x00, 0x03,
          hBytes.length, ...hBytes,
          (targetPort >> 8) & 0xFF, targetPort & 0xFF,
        ]);
        await socket.flush();
        if (!await it.moveNext().timeout(timeout) ||
            it.current.length < 2 ||
            it.current[1] != 0x00) {
          return (
            ok: false,
            latencyMs: null,
            message: 'Proxy chạy nhưng không nối được $targetHost:$targetPort.',
          );
        }
      }

      sw.stop();
      return (
        ok: true,
        latencyMs: sw.elapsedMilliseconds,
        message: targetHost.trim().isNotEmpty
            ? 'Kết nối SOCKS5 tới $targetHost:$targetPort (${sw.elapsedMilliseconds} ms)'
            : 'SOCKS5 proxy hoạt động (${sw.elapsedMilliseconds} ms)',
      );
    } catch (e) {
      return (ok: false, latencyMs: null, message: 'Không chạm được SOCKS5 proxy: $e');
    } finally {
      socket?.destroy();
    }
  }

  Future<({bool ok, int? latencyMs, String message})> probeHttpProxy({
    required String proxyAddr,
    required String targetHost,
    required int targetPort,
    String username = '',
    String password = '',
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final parsed = VpnConfig.parseHostPort(proxyAddr);
    if (parsed == null) {
      return (ok: false, latencyMs: null, message: 'Địa chỉ HTTP proxy không hợp lệ.');
    }
    if (targetHost.trim().isEmpty) {
      final ms = await probeTcpPort(parsed.host, parsed.port, timeout: timeout);
      if (ms == null) {
        return (ok: false, latencyMs: null, message: 'Không chạm được HTTP proxy $proxyAddr.');
      }
      return (ok: true, latencyMs: ms, message: 'HTTP proxy đang mở ($ms ms)');
    }

    final sw = Stopwatch()..start();
    Socket? socket;
    try {
      socket = await Socket.connect(parsed.host, parsed.port, timeout: timeout);
      final target = '${targetHost.trim()}:$targetPort';
      final buf = StringBuffer()
        ..write('CONNECT $target HTTP/1.1\r\n')
        ..write('Host: $target\r\n');
      if (username.isNotEmpty) {
        final token = base64Encode(utf8.encode('$username:$password'));
        buf.write('Proxy-Authorization: Basic $token\r\n');
      }
      buf.write('\r\n');
      socket.write(buf.toString());
      await socket.flush();

      final chunk = await socket.first.timeout(timeout);
      sw.stop();
      final statusLine = utf8.decode(chunk, allowMalformed: true).split('\r\n').first;
      if (statusLine.contains(' 200 ')) {
        return (
          ok: true,
          latencyMs: sw.elapsedMilliseconds,
          message: 'Kết nối HTTP proxy tới $target (${sw.elapsedMilliseconds} ms)',
        );
      }
      if (statusLine.contains(' 407 ')) {
        return (ok: false, latencyMs: null, message: 'HTTP proxy yêu cầu xác thực (407).');
      }
      return (ok: false, latencyMs: null, message: 'HTTP proxy từ chối: $statusLine');
    } catch (e) {
      return (ok: false, latencyMs: null, message: 'Lỗi kiểm tra HTTP proxy: $e');
    } finally {
      socket?.destroy();
    }
  }

  Future<VpnStatus> checkStatus([VpnConfig? overrideConfig]) async {
    final config = overrideConfig ?? await loadConfig();
    final now = DateTime.now();

    if (config.mode == VpnMode.socks5) {
      if (config.proxyAddr.trim().isEmpty) {
        return VpnStatus(
          state: VpnConnectionState.unconfigured,
          mode: config.mode,
          message: 'Nhập địa chỉ SOCKS5 proxy (host:port).',
          checkedAt: now,
        );
      }
      final pw = (await getProxyPassword()) ?? '';
      final res = await probeSocks5Proxy(
        proxyAddr: config.proxyAddr,
        targetHost: config.tailscaleIp,
        targetPort: config.port,
        username: config.proxyUsername,
        password: pw,
      );
      return VpnStatus(
        state: res.ok ? VpnConnectionState.connected : VpnConnectionState.disconnected,
        mode: config.mode,
        message: res.message,
        reachableHost: res.ok ? config.proxyAddr.trim() : null,
        latencyMs: res.latencyMs,
        socksAddr: config.proxyAddr.trim(),
        checkedAt: now,
      );
    }

    if (config.mode == VpnMode.httpProxy) {
      if (config.proxyAddr.trim().isEmpty) {
        return VpnStatus(
          state: VpnConnectionState.unconfigured,
          mode: config.mode,
          message: 'Nhập địa chỉ HTTP proxy (host:port).',
          checkedAt: now,
        );
      }
      final pw = (await getProxyPassword()) ?? '';
      final res = await probeHttpProxy(
        proxyAddr: config.proxyAddr,
        targetHost: config.tailscaleIp,
        targetPort: config.port,
        username: config.proxyUsername,
        password: pw,
      );
      return VpnStatus(
        state: res.ok ? VpnConnectionState.connected : VpnConnectionState.disconnected,
        mode: config.mode,
        message: res.message,
        reachableHost: res.ok ? config.proxyAddr.trim() : null,
        latencyMs: res.latencyMs,
        checkedAt: now,
      );
    }

    if (config.mode == VpnMode.direct) {
      if (!config.hasTailscaleIp && config.lanIp.trim().isEmpty) {
        return VpnStatus(
          state: VpnConnectionState.unconfigured,
          mode: config.mode,
          message: 'Nhập địa chỉ server để kiểm tra kết nối.',
          checkedAt: now,
        );
      }
      if (config.hasTailscaleIp) {
        final ms = await probeTcpPort(config.tailscaleIp, config.port);
        if (ms != null) {
          return VpnStatus(
            state: VpnConnectionState.connected,
            mode: config.mode,
            message: 'Kết nối tới ${config.displayServerName} ($ms ms)',
            reachableHost: config.tailscaleIp.trim(),
            latencyMs: ms,
            checkedAt: now,
          );
        }
      }
      if (config.lanIp.trim().isNotEmpty) {
        final ms = await probeTcpPort(config.lanIp, config.port);
        if (ms != null) {
          return VpnStatus(
            state: VpnConnectionState.lanOnly,
            mode: config.mode,
            message: 'Kết nối LAN tới ${config.lanIp.trim()} ($ms ms)',
            reachableHost: config.lanIp.trim(),
            latencyMs: ms,
            checkedAt: now,
          );
        }
      }
      return VpnStatus(
        state: VpnConnectionState.disconnected,
        mode: config.mode,
        message: 'Không chạm được ${config.preferredHost}:${config.port}',
        checkedAt: now,
      );
    }

    // VpnMode.tailscale: Check embedded Go (tsnet) VPN core first
    final hasNativeCore = _nativeBridge.isAvailable;
    if (hasNativeCore) {
      final nativeSt = _nativeBridge.status();
      if (nativeSt.running) {
        if (nativeSt.backendState == 'NeedsLogin') {
          return VpnStatus(
            state: VpnConnectionState.needsLogin,
            message: 'Lõi Go tsnet cần xác thực thiết bị trên Tailscale.',
            selfTailscaleIp: nativeSt.selfIp,
            authUrl: nativeSt.authUrl,
            embeddedCoreAvailable: true,
            embeddedCoreRunning: true,
            socksAddr: nativeSt.socksAddr,
            checkedAt: now,
          );
        }

        if (nativeSt.backendState == 'Running' && config.hasTailscaleIp) {
          final ping = _nativeBridge.pingTcp(
            '${config.tailscaleIp.trim()}:${config.port}',
            timeoutMs: 3000,
          );
          if (ping.ok) {
            return VpnStatus(
              state: VpnConnectionState.connected,
              message:
                  'Đã kết nối qua lõi Go tsnet tới ${config.serverName} (${ping.latencyMs ?? 0} ms)',
              reachableHost: config.tailscaleIp.trim(),
              selfTailscaleIp: nativeSt.selfIp,
              latencyMs: ping.latencyMs,
              embeddedCoreAvailable: true,
              embeddedCoreRunning: true,
              socksAddr: nativeSt.socksAddr,
              checkedAt: now,
            );
          }
          return VpnStatus(
            state: VpnConnectionState.disconnected,
            message:
                'Lõi Go tsnet đang chạy nhưng chưa chạm được ${config.tailscaleIp}:${config.port}',
            selfTailscaleIp: nativeSt.selfIp,
            embeddedCoreAvailable: true,
            embeddedCoreRunning: true,
            socksAddr: nativeSt.socksAddr,
            checkedAt: now,
          );
        }

        return VpnStatus(
          state: VpnConnectionState.disconnected,
          message:
              'Lõi Go tsnet đang khởi tạo (${nativeSt.backendState ?? 'Starting'})...',
          selfTailscaleIp: nativeSt.selfIp,
          authUrl: nativeSt.authUrl,
          embeddedCoreAvailable: true,
          embeddedCoreRunning: true,
          socksAddr: nativeSt.socksAddr,
          checkedAt: now,
        );
      }
    }

    final cli = await queryLocalTailscaleCli();

    if (!config.hasTailscaleIp && config.lanIp.trim().isEmpty) {
      return VpnStatus(
        state: VpnConnectionState.unconfigured,
        message: 'Chưa cấu hình địa chỉ IP server.',
        selfTailscaleIp: cli.selfIp,
        authUrl: cli.authUrl,
        cliAvailable: cli.cliAvailable,
        embeddedCoreAvailable: hasNativeCore,
        checkedAt: now,
      );
    }

    if (cli.cliAvailable && cli.backendState == 'NeedsLogin') {
      return VpnStatus(
        state: VpnConnectionState.needsLogin,
        message: 'Thiết bị cần đăng nhập Tailscale để kết nối tunnel.',
        selfTailscaleIp: cli.selfIp,
        authUrl: cli.authUrl,
        cliAvailable: true,
        embeddedCoreAvailable: hasNativeCore,
        checkedAt: now,
      );
    }

    // 1. Prefer probing Tailscale tunnel IP first
    if (config.hasTailscaleIp) {
      final tsLatency = await probeTcpPort(config.tailscaleIp, config.port);
      if (tsLatency != null) {
        return VpnStatus(
          state: VpnConnectionState.connected,
          message:
              'Đã kết nối qua Tailscale tới ${config.serverName} ($tsLatency ms)',
          reachableHost: config.tailscaleIp.trim(),
          selfTailscaleIp: cli.selfIp,
          latencyMs: tsLatency,
          cliAvailable: cli.cliAvailable,
          embeddedCoreAvailable: hasNativeCore,
          checkedAt: now,
        );
      }
    }

    // 2. Fallback to LAN IP probe
    if (config.lanIp.trim().isNotEmpty) {
      final lanLatency = await probeTcpPort(config.lanIp, config.port);
      if (lanLatency != null) {
        return VpnStatus(
          state: VpnConnectionState.lanOnly,
          message: config.hasTailscaleIp
              ? 'Không thấy qua Tailscale; đang truy cập qua LAN ($lanLatency ms)'
              : 'Đã kết nối nội bộ LAN tới ${config.serverName} ($lanLatency ms)',
          reachableHost: config.lanIp.trim(),
          selfTailscaleIp: cli.selfIp,
          latencyMs: lanLatency,
          cliAvailable: cli.cliAvailable,
          embeddedCoreAvailable: hasNativeCore,
          checkedAt: now,
        );
      }
    }

    // 3. Tailscale running locally even if target port didn't answer
    if (cli.cliAvailable && cli.backendState == 'Running') {
      return VpnStatus(
        state: VpnConnectionState.disconnected,
        message:
            'Tailscale đã bật trên thiết bị nhưng không chạm được ${config.preferredHost}:${config.port}',
        selfTailscaleIp: cli.selfIp,
        cliAvailable: true,
        embeddedCoreAvailable: hasNativeCore,
        checkedAt: now,
      );
    }

    return VpnStatus(
      state: VpnConnectionState.disconnected,
      message: hasNativeCore
          ? 'Lõi Go tsnet sẵn sàng. Bấm "Kết nối" để bật VPN ngay trong app.'
          : 'Chưa kết nối tới ${config.serverName} (${config.preferredHost}:${config.port})',
      selfTailscaleIp: cli.selfIp,
      authUrl: cli.authUrl,
      cliAvailable: cli.cliAvailable,
      embeddedCoreAvailable: hasNativeCore,
      checkedAt: now,
    );
  }

  Future<VpnActionResult> connectLocalTailscale() async {
    // Prefer embedded Go tsnet core so user only needs 1 app!
    if (_nativeBridge.isAvailable) {
      final config = await loadConfig();
      final supportDir = await getApplicationSupportDirectory();
      final stateDir = '${supportDir.path}/inkveil_tsnet';
      final authKey = (await getAuthKey()) ?? '';
      final res = _nativeBridge.start(
        stateDir: stateDir,
        hostname: config.nodeHostname.trim().isNotEmpty
            ? config.nodeHostname.trim()
            : 'inkveil-app',
        authKey: authKey,
        socksAddr: config.socksAddr.trim().isNotEmpty
            ? config.socksAddr.trim()
            : '127.0.0.1:10555',
      );
      if (res.ok) {
        return VpnActionResult(
          success: true,
          message: res.message ?? 'Đã bật lõi Tailscale nhúng (Go tsnet).',
          authUrl: res.authUrl,
        );
      }
      return VpnActionResult(
        success: false,
        message: res.error ?? 'Không khởi động được lõi Tailscale nhúng.',
      );
    }

    if (!isDesktopCliSupported) {
      return const VpnActionResult(
        success: false,
        message:
            'Chưa tìm thấy lõi native Go tsnet. Build bằng native/vpn_core/build_android.sh hoặc dùng app Tailscale.',
      );
    }

    final cli = await queryLocalTailscaleCli();
    if (!cli.cliAvailable) {
      return const VpnActionResult(
        success: false,
        message: 'Máy này chưa cài Tailscale CLI (`tailscale`).',
      );
    }

    try {
      final result = await Process.run(
        'tailscale',
        ['up', '--timeout=5s'],
      ).timeout(const Duration(seconds: 8));

      final combined = '${result.stdout}\n${result.stderr}'.trim();
      final urlMatch = RegExp(r'https://login\.tailscale\.com/\S+')
          .firstMatch(combined);
      final authUrl = urlMatch?.group(0);

      if (result.exitCode == 0) {
        return const VpnActionResult(
          success: true,
          message: 'Đã bật kết nối Tailscale trên thiết bị.',
        );
      }
      if (authUrl != null) {
        return VpnActionResult(
          success: false,
          message: 'Cần xác thực Tailscale trên trình duyệt.',
          authUrl: authUrl,
        );
      }
      return VpnActionResult(
        success: false,
        message: combined.isNotEmpty
            ? combined
            : 'Không thể bật Tailscale (có thể cần quyền quản trị).',
      );
    } catch (e) {
      return VpnActionResult(
        success: false,
        message: 'Lỗi gọi Tailscale CLI: $e',
      );
    }
  }

  Future<VpnActionResult> disconnectLocalTailscale() async {
    if (_nativeBridge.isAvailable) {
      final res = _nativeBridge.stop();
      return VpnActionResult(
        success: res.ok,
        message: res.ok
            ? (res.message ?? 'Đã dừng lõi Tailscale nhúng.')
            : (res.error ?? 'Không dừng được lõi Tailscale nhúng.'),
      );
    }

    if (!isDesktopCliSupported) {
      return const VpnActionResult(
        success: false,
        message: 'Trên điện thoại, hãy tắt VPN trực tiếp trong app Tailscale.',
      );
    }

    try {
      final result = await Process.run(
        'tailscale',
        ['down'],
      ).timeout(const Duration(seconds: 5));
      if (result.exitCode == 0) {
        return const VpnActionResult(
          success: true,
          message: 'Đã ngắt kết nối Tailscale.',
        );
      }
      final err = '${result.stderr}'.trim();
      return VpnActionResult(
        success: false,
        message: err.isNotEmpty
            ? err
            : 'Không thể ngắt Tailscale (có thể cần quyền quản trị).',
      );
    } catch (e) {
      return VpnActionResult(
        success: false,
        message: 'Lỗi ngắt Tailscale: $e',
      );
    }
  }
}
