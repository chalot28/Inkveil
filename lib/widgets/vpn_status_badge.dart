import 'dart:async';
import 'package:flutter/material.dart';
import '../screens/vpn_settings_screen.dart';
import '../services/vpn_service.dart';

/// Compact live VPN status pill displayed on the Notes header.
/// Periodically checks tunnel status and opens [VpnSettingsScreen] on tap.
class VpnStatusBadge extends StatefulWidget {
  final VpnService? vpnService;
  final Duration pollInterval;
  final bool openSettingsOnTap;

  const VpnStatusBadge({
    super.key,
    this.vpnService,
    this.pollInterval = const Duration(seconds: 30),
    this.openSettingsOnTap = true,
  });

  @override
  State<VpnStatusBadge> createState() => _VpnStatusBadgeState();
}

class _VpnStatusBadgeState extends State<VpnStatusBadge> {
  late final VpnService _vpnService;
  Timer? _timer;
  VpnStatus? _status;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _vpnService = widget.vpnService ?? VpnService();
    _refresh();
    _timer = Timer.periodic(widget.pollInterval, (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_checking || !mounted) return;
    _checking = true;
    try {
      final status = await _vpnService.checkStatus();
      if (mounted) {
        setState(() => _status = status);
      }
    } catch (_) {
      // Keep previous state on unexpected probe error.
    } finally {
      _checking = false;
    }
  }

  Future<void> _handleTap() async {
    if (!widget.openSettingsOnTap) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const VpnSettingsScreen()),
    );
    await _refresh();
  }

  ({Color color, String label, String tooltip}) _styleFor(
    ThemeData theme,
    VpnStatus? status,
  ) {
    if (status == null) {
      return (
        color: theme.colorScheme.outline,
        label: 'VPN...',
        tooltip: 'Đang kiểm tra trạng thái VPN...',
      );
    }

    switch (status.state) {
      case VpnConnectionState.connected:
        final ms = status.latencyMs;
        final prefix = status.mode.badgePrefix;
        return (
          color: Colors.green.shade600,
          label: ms != null ? '$prefix • ${ms}ms' : '$prefix Bật',
          tooltip: status.message,
        );
      case VpnConnectionState.lanOnly:
        return (
          color: Colors.orange.shade700,
          label: 'LAN',
          tooltip: status.message,
        );
      case VpnConnectionState.needsLogin:
        return (
          color: Colors.amber.shade800,
          label: 'VPN • Login',
          tooltip: status.message,
        );
      case VpnConnectionState.disconnected:
      case VpnConnectionState.error:
        return (
          color: theme.colorScheme.error,
          label: 'VPN Tắt',
          tooltip: status.message,
        );
      case VpnConnectionState.unconfigured:
        return (
          color: theme.colorScheme.outline,
          label: 'VPN',
          tooltip: status.message,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = _styleFor(theme, _status);

    return Tooltip(
      message: info.tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _handleTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: info.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: info.color.withValues(alpha: 0.35),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: info.color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  info.label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: info.color,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
