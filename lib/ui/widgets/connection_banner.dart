import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../models/connection_state.dart';

/// Compact live connection status banner shown across remote, touchpad,
/// keyboard, and app shortcut screens.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({
    super.key,
    required this.snapshot,
    this.onTapSwitchDevice,
    this.onDisconnect,
  });

  final TvConnectionSnapshot snapshot;
  final VoidCallback? onTapSwitchDevice;
  final VoidCallback? onDisconnect;

  @override
  Widget build(BuildContext context) {
    final device = snapshot.device;
    final connected = snapshot.isConnected;
    final statusColor = switch (snapshot.status) {
      TvConnectionStatus.connected => AppTheme.success,
      TvConnectionStatus.connecting ||
      TvConnectionStatus.reconnecting ||
      TvConnectionStatus.pairingInProgress => AppTheme.warning,
      TvConnectionStatus.pairingRequired => AppTheme.warning,
      TvConnectionStatus.error => AppTheme.danger,
      TvConnectionStatus.disconnected => AppTheme.textMuted,
    };

    return InkWell(
      onTap: onTapSwitchDevice,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: connected
                ? AppTheme.success.withValues(alpha: 0.35)
                : AppTheme.borderSubtle,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: statusColor,
                boxShadow: connected
                    ? [
                        BoxShadow(
                          color: statusColor.withValues(alpha: 0.55),
                          blurRadius: 8,
                        ),
                      ]
                    : null,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device?.name ?? 'No TV Connected',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    device != null
                        ? '${snapshot.status.label} • ${device.platform.shortName} • ${device.ip}'
                              '${snapshot.telemetry.latencyMs != null ? ' • ${snapshot.telemetry.latencyMs}ms' : ''}'
                        : 'Tap to discover Smart TVs on local Wi-Fi',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (connected && onDisconnect != null)
              IconButton(
                tooltip: 'Disconnect TV',
                onPressed: onDisconnect,
                icon: const Icon(
                  Icons.link_off_rounded,
                  size: 20,
                  color: AppTheme.textSecondary,
                ),
              )
            else
              const Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textSecondary,
              ),
          ],
        ),
      ),
    );
  }
}
