import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/vpn_service.dart';

void main() {
  group('VpnConfig', () {
    test('defaults to empty server fields and generic local proxy', () {
      const config = VpnConfig();
      expect(config.serverName, isEmpty);
      expect(config.lanIp, isEmpty);
      expect(config.tailscaleIp, isEmpty);
      expect(config.port, 8080);
      expect(config.socksAddr, '127.0.0.1:10555');
      expect(config.nodeHostname, 'inkveil-app');
      expect(config.enabled, isFalse);
      expect(config.preferredHost, isEmpty);
    });

    test('prefers tailscaleIp when configured', () {
      const config = VpnConfig(tailscaleIp: '100.64.0.10');
      expect(config.hasTailscaleIp, isTrue);
      expect(config.preferredHost, '100.64.0.10');
    });

    test('validates hostnames, proxy addresses, and Tailscale CGNAT IPv4', () {
      expect(VpnConfig.isValidHost('192.0.2.10'), isTrue);
      expect(VpnConfig.isValidHost('my-server.ts.net'), isTrue);
      expect(VpnConfig.isValidHost('bad host!'), isFalse);
      expect(VpnConfig.isValidHost(''), isFalse);

      expect(VpnConfig.isValidHostPort('127.0.0.1:10555'), isTrue);
      expect(VpnConfig.isValidHostPort('localhost:8080'), isTrue);
      expect(VpnConfig.isValidHostPort('127.0.0.1:99999'), isFalse);
      expect(VpnConfig.isValidHostPort('127.0.0.1'), isFalse);

      expect(VpnConfig.isTailscaleIpv4('100.64.0.1'), isTrue);
      expect(VpnConfig.isTailscaleIpv4('100.127.255.254'), isTrue);
      expect(VpnConfig.isTailscaleIpv4('192.0.2.10'), isFalse);
      expect(VpnConfig.isTailscaleIpv4('100.128.0.1'), isFalse);
    });
  });

  group('VpnCliStatus.parseStatusJson', () {
    test('parses Running state and self Tailscale IP', () {
      final status = VpnCliStatus.parseStatusJson('''
        {
          "BackendState": "Running",
          "Self": {
            "TailscaleIPs": ["100.90.80.70", "fd7a:115c:a1e0::1"]
          }
        }
      ''');

      expect(status.cliAvailable, isTrue);
      expect(status.backendState, 'Running');
      expect(status.selfIp, '100.90.80.70');
      expect(status.authUrl, isNull);
    });

    test('parses NeedsLogin state and AuthURL', () {
      final status = VpnCliStatus.parseStatusJson('''
        {
          "BackendState": "NeedsLogin",
          "AuthURL": "https://login.tailscale.com/a/example"
        }
      ''');

      expect(status.cliAvailable, isTrue);
      expect(status.backendState, 'NeedsLogin');
      expect(status.authUrl, 'https://login.tailscale.com/a/example');
    });

    test('handles malformed json gracefully', () {
      final status = VpnCliStatus.parseStatusJson('not-json');
      expect(status.cliAvailable, isTrue);
      expect(status.backendState, 'Unknown');
    });
  });
}
