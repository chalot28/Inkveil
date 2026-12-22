import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/vpn_service.dart';
import 'package:note/widgets/vpn_status_badge.dart';

class _FakeVpnService extends VpnService {
  final VpnStatus statusToReturn;

  _FakeVpnService(this.statusToReturn);

  @override
  Future<VpnStatus> checkStatus([VpnConfig? overrideConfig]) async {
    return statusToReturn;
  }
}

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  testWidgets('shows green latency pill when connected via Tailscale', (tester) async {
    final service = _FakeVpnService(
      VpnStatus(
        state: VpnConnectionState.connected,
        message: 'Đã kết nối qua lõi Go tsnet tới my-server (24 ms)',
        latencyMs: 24,
        checkedAt: DateTime.now(),
      ),
    );

    await tester.pumpWidget(
      _wrap(VpnStatusBadge(vpnService: service, openSettingsOnTap: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('VPN • 24ms'), findsOneWidget);
  });

  testWidgets('shows LAN pill when reachable only on local network', (tester) async {
    final service = _FakeVpnService(
      VpnStatus(
        state: VpnConnectionState.lanOnly,
        message: 'Kết nối LAN nội bộ',
        latencyMs: 3,
        checkedAt: DateTime.now(),
      ),
    );

    await tester.pumpWidget(
      _wrap(VpnStatusBadge(vpnService: service, openSettingsOnTap: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('LAN'), findsOneWidget);
  });

  testWidgets('shows login pill when Tailscale needs auth', (tester) async {
    final service = _FakeVpnService(
      VpnStatus(
        state: VpnConnectionState.needsLogin,
        message: 'Cần đăng nhập Tailscale',
        checkedAt: DateTime.now(),
      ),
    );

    await tester.pumpWidget(
      _wrap(VpnStatusBadge(vpnService: service, openSettingsOnTap: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('VPN • Login'), findsOneWidget);
  });

  testWidgets('shows off pill when disconnected', (tester) async {
    final service = _FakeVpnService(
      VpnStatus(
        state: VpnConnectionState.disconnected,
        message: 'Chưa kết nối',
        checkedAt: DateTime.now(),
      ),
    );

    await tester.pumpWidget(
      _wrap(VpnStatusBadge(vpnService: service, openSettingsOnTap: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('VPN Tắt'), findsOneWidget);
  });
}
