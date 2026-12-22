import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/vpn_native_bridge.dart';

void main() {
  test('VpnNativeBridge drives Go core end-to-end via dart:ffi', () async {
    final bridge = VpnNativeBridge();
    if (!bridge.isAvailable || !bridge.isProxyCoreAvailable) {
      // Skip cleanly in environments where the native .so hasn't been built.
      return;
    }

    final echoServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(echoServer.close);
    echoServer.listen((client) {
      client.listen((data) {
        client.add(data);
        client.close();
      });
    });

    final startRes = bridge.startProxy(
      mode: 'direct',
      localAddr: '127.0.0.1:10581',
    );
    expect(startRes.ok, isTrue, reason: startRes.error);
    expect(startRes.running, isTrue);

    try {
      final st = bridge.proxyStatus();
      expect(st.ok, isTrue);
      expect(st.running, isTrue);

      final ping = bridge.pingProxyTcp('127.0.0.1:${echoServer.port}', timeoutMs: 2000);
      expect(ping.ok, isTrue, reason: ping.error);
    } finally {
      final stopRes = bridge.stopProxy();
      expect(stopRes.ok, isTrue);
      expect(stopRes.running, isFalse);
    }
  });
}
