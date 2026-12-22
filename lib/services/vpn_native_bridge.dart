import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _StartNative = Pointer<Utf8> Function(
  Pointer<Utf8> stateDir,
  Pointer<Utf8> hostname,
  Pointer<Utf8> authKey,
  Pointer<Utf8> socksAddr,
);
typedef _StartDart = Pointer<Utf8> Function(
  Pointer<Utf8> stateDir,
  Pointer<Utf8> hostname,
  Pointer<Utf8> authKey,
  Pointer<Utf8> socksAddr,
);

typedef _ProxyStartNative = Pointer<Utf8> Function(
  Pointer<Utf8> mode,
  Pointer<Utf8> upstream,
  Pointer<Utf8> username,
  Pointer<Utf8> password,
  Pointer<Utf8> localAddr,
);
typedef _ProxyStartDart = Pointer<Utf8> Function(
  Pointer<Utf8> mode,
  Pointer<Utf8> upstream,
  Pointer<Utf8> username,
  Pointer<Utf8> password,
  Pointer<Utf8> localAddr,
);

typedef _NoArgNative = Pointer<Utf8> Function();
typedef _NoArgDart = Pointer<Utf8> Function();

typedef _PingNative = Pointer<Utf8> Function(
  Pointer<Utf8> target,
  Int32 timeoutMs,
);
typedef _PingDart = Pointer<Utf8> Function(
  Pointer<Utf8> target,
  int timeoutMs,
);

typedef _FreeNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeDart = void Function(Pointer<Utf8> ptr);

class NativeVpnResponse {
  final bool ok;
  final bool running;
  final String? backendState;
  final String? selfIp;
  final String? authUrl;
  final String? socksAddr;
  final String? target;
  final int? latencyMs;
  final String? message;
  final String? error;

  const NativeVpnResponse({
    required this.ok,
    this.running = false,
    this.backendState,
    this.selfIp,
    this.authUrl,
    this.socksAddr,
    this.target,
    this.latencyMs,
    this.message,
    this.error,
  });

  factory NativeVpnResponse.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return const NativeVpnResponse(ok: false, error: 'Phản hồi native không hợp lệ');
    }
    return NativeVpnResponse(
      ok: decoded['ok'] == true,
      running: decoded['running'] == true,
      backendState: decoded['backend_state'] as String?,
      selfIp: decoded['self_ip'] as String?,
      authUrl: decoded['auth_url'] as String?,
      socksAddr: decoded['socks_addr'] as String?,
      target: decoded['target'] as String?,
      latencyMs: (decoded['latency_ms'] as num?)?.toInt(),
      message: decoded['message'] as String?,
      error: decoded['error'] as String?,
    );
  }
}

/// FFI bridge to the embedded Go (`tailscale.com/tsnet`) VPN core library
/// (`libinkveil_vpn.so`). Gracefully reports `isAvailable == false` when the
/// native shared library has not been built for the current platform yet.
class VpnNativeBridge {
  DynamicLibrary? _lib;
  _StartDart? _start;
  _NoArgDart? _stop;
  _NoArgDart? _status;
  _PingDart? _pingTcp;
  _ProxyStartDart? _proxyStart;
  _NoArgDart? _proxyStop;
  _NoArgDart? _proxyStatus;
  _PingDart? _proxyPingTcp;
  _FreeDart? _free;
  bool _attemptedLoad = false;

  bool get isAvailable {
    _ensureLoaded();
    return _lib != null;
  }

  void _ensureLoaded() {
    if (_attemptedLoad) return;
    _attemptedLoad = true;

    final candidates = _libraryCandidates();
    for (final path in candidates) {
      try {
        final lib = DynamicLibrary.open(path);
        _start = lib.lookupFunction<_StartNative, _StartDart>('inkveil_vpn_start');
        _stop = lib.lookupFunction<_NoArgNative, _NoArgDart>('inkveil_vpn_stop');
        _status = lib.lookupFunction<_NoArgNative, _NoArgDart>('inkveil_vpn_status');
        _pingTcp = lib.lookupFunction<_PingNative, _PingDart>('inkveil_vpn_ping_tcp');
        _free = lib.lookupFunction<_FreeNative, _FreeDart>('inkveil_vpn_free');
        try {
          _proxyStart = lib.lookupFunction<_ProxyStartNative, _ProxyStartDart>('inkveil_proxy_start');
          _proxyStop = lib.lookupFunction<_NoArgNative, _NoArgDart>('inkveil_proxy_stop');
          _proxyStatus = lib.lookupFunction<_NoArgNative, _NoArgDart>('inkveil_proxy_status');
          _proxyPingTcp = lib.lookupFunction<_PingNative, _PingDart>('inkveil_proxy_ping_tcp');
        } catch (_) {
          // Optional exports in newer builds of libinkveil_vpn.so
        }
        _lib = lib;
        return;
      } catch (_) {
        // Try next candidate.
      }
    }
  }

  List<String> _libraryCandidates() {
    if (Platform.isAndroid) {
      return const ['libinkveil_vpn.so'];
    }
    if (Platform.isLinux) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      return [
        '$exeDir/lib/libinkveil_vpn.so',
        '$exeDir/libinkveil_vpn.so',
        'native/vpn_core/dist/linux/libinkveil_vpn.so',
        'libinkveil_vpn.so',
      ];
    }
    if (Platform.isMacOS) {
      return const ['libinkveil_vpn.dylib', 'native/vpn_core/dist/macos/libinkveil_vpn.dylib'];
    }
    if (Platform.isWindows) {
      return const ['inkveil_vpn.dll', 'native/vpn_core/dist/windows/inkveil_vpn.dll'];
    }
    return const [];
  }

  String _consume(Pointer<Utf8> ptr) {
    try {
      return ptr.toDartString();
    } finally {
      _free?.call(ptr);
    }
  }

  NativeVpnResponse start({
    required String stateDir,
    String hostname = 'inkveil-app',
    String authKey = '',
    String socksAddr = '127.0.0.1:10555',
  }) {
    _ensureLoaded();
    if (_start == null) {
      return const NativeVpnResponse(
        ok: false,
        error: 'Chưa tìm thấy lõi native libinkveil_vpn.so',
      );
    }

    final stateDirPtr = stateDir.toNativeUtf8();
    final hostnamePtr = hostname.toNativeUtf8();
    final authKeyPtr = authKey.toNativeUtf8();
    final socksAddrPtr = socksAddr.toNativeUtf8();
    try {
      final raw = _consume(_start!(stateDirPtr, hostnamePtr, authKeyPtr, socksAddrPtr));
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi native start: $e');
    } finally {
      calloc.free(stateDirPtr);
      calloc.free(hostnamePtr);
      calloc.free(authKeyPtr);
      calloc.free(socksAddrPtr);
    }
  }

  NativeVpnResponse stop() {
    _ensureLoaded();
    if (_stop == null) {
      return const NativeVpnResponse(
        ok: false,
        error: 'Chưa tìm thấy lõi native libinkveil_vpn.so',
      );
    }
    try {
      final raw = _consume(_stop!());
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi native stop: $e');
    }
  }

  NativeVpnResponse status() {
    _ensureLoaded();
    if (_status == null) {
      return const NativeVpnResponse(
        ok: false,
        error: 'Chưa tìm thấy lõi native libinkveil_vpn.so',
      );
    }
    try {
      final raw = _consume(_status!());
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi native status: $e');
    }
  }

  NativeVpnResponse pingTcp(String hostPort, {int timeoutMs = 3000}) {
    _ensureLoaded();
    if (_pingTcp == null) {
      return const NativeVpnResponse(
        ok: false,
        error: 'Chưa tìm thấy lõi native libinkveil_vpn.so',
      );
    }
    final targetPtr = hostPort.toNativeUtf8();
    try {
      final raw = _consume(_pingTcp!(targetPtr, timeoutMs));
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi ping qua tunnel: $e');
    } finally {
      calloc.free(targetPtr);
    }
  }

  bool get isProxyCoreAvailable {
    _ensureLoaded();
    return _proxyStart != null;
  }

  NativeVpnResponse startProxy({
    required String mode,
    String upstreamAddr = '',
    String username = '',
    String password = '',
    String localAddr = '127.0.0.1:10556',
  }) {
    _ensureLoaded();
    if (_proxyStart == null) {
      return const NativeVpnResponse(
        ok: false,
        error: 'Lõi Go proxy chưa có trong libinkveil_vpn.so hiện tại',
      );
    }
    final modePtr = mode.toNativeUtf8();
    final upstreamPtr = upstreamAddr.toNativeUtf8();
    final userPtr = username.toNativeUtf8();
    final passPtr = password.toNativeUtf8();
    final localPtr = localAddr.toNativeUtf8();
    try {
      final raw = _consume(
        _proxyStart!(modePtr, upstreamPtr, userPtr, passPtr, localPtr),
      );
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi proxy start: $e');
    } finally {
      calloc.free(modePtr);
      calloc.free(upstreamPtr);
      calloc.free(userPtr);
      calloc.free(passPtr);
      calloc.free(localPtr);
    }
  }

  NativeVpnResponse stopProxy() {
    _ensureLoaded();
    if (_proxyStop == null) {
      return const NativeVpnResponse(ok: false, error: 'Lõi Go proxy chưa sẵn sàng');
    }
    try {
      return NativeVpnResponse.fromJsonString(_consume(_proxyStop!()));
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi proxy stop: $e');
    }
  }

  NativeVpnResponse proxyStatus() {
    _ensureLoaded();
    if (_proxyStatus == null) {
      return const NativeVpnResponse(ok: false, error: 'Lõi Go proxy chưa sẵn sàng');
    }
    try {
      return NativeVpnResponse.fromJsonString(_consume(_proxyStatus!()));
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi gọi proxy status: $e');
    }
  }

  NativeVpnResponse pingProxyTcp(String hostPort, {int timeoutMs = 3000}) {
    _ensureLoaded();
    if (_proxyPingTcp == null) {
      return const NativeVpnResponse(ok: false, error: 'Lõi Go proxy chưa sẵn sàng');
    }
    final targetPtr = hostPort.toNativeUtf8();
    try {
      final raw = _consume(_proxyPingTcp!(targetPtr, timeoutMs));
      return NativeVpnResponse.fromJsonString(raw);
    } catch (e) {
      return NativeVpnResponse(ok: false, error: 'Lỗi ping qua Go proxy: $e');
    } finally {
      calloc.free(targetPtr);
    }
  }
}
