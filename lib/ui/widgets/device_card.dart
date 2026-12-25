import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';

/// Card representing a discovered or saved Smart TV with manufacturer, IP,
/// protocol badge, pairing status, and direct Connect / Disconnect / WoL controls.
class DeviceCard extends StatelessWidget {
  const DeviceCard({
    super.key,
    required this.device,
    this.isConnected = false,
    this.isConnecting = false,
    this.onConnect,
    this.onDisconnect,
    this.onWakeOnLan,
    this.onDelete,
    this.onEditMac,
  });

  final TvDevice device;
  final bool isConnected;
  final bool isConnecting;
  final VoidCallback? onConnect;
  final VoidCallback? onDisconnect;
  final VoidCallback? onWakeOnLan;
  final VoidCallback? onDelete;
  final VoidCallback? onEditMac;

  @override
  Widget build(BuildContext context) {
    final badgeColor = _platformColor(device.platform);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isConnected
              ? AppTheme.success.withValues(alpha: 0.6)
              : AppTheme.borderSubtle,
          width: isConnected ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(_platformIcon(device.platform), color: badgeColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                        if (isConnected)
                          _StatusChip(label: 'Connected', color: AppTheme.success)
                        else if (device.isPaired)
                          _StatusChip(label: 'Paired', color: AppTheme.accent),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${device.manufacturer} • ${device.deviceType}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _MetaPill(icon: Icons.lan_outlined, text: device.ip),
              _MetaPill(
                icon: Icons.hub_outlined,
                text: device.platform.shortName,
                color: badgeColor,
              ),
              _MetaPill(
                icon: Icons.radar_rounded,
                text: device.discoverySource.label,
              ),
              if (device.modelName.isNotEmpty)
                _MetaPill(icon: Icons.tv_rounded, text: device.modelName),
              if (device.hasValidMac)
                _MetaPill(icon: Icons.power_settings_new, text: 'WoL Ready'),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (isConnected)
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onDisconnect,
                    icon: const Icon(Icons.link_off_rounded, size: 18),
                    label: const Text('Disconnect'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.danger,
                      side: const BorderSide(color: AppTheme.danger),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (!device.isSupported || isConnecting)
                        ? null
                        : onConnect,
                    icon: isConnecting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cast_connected_rounded, size: 18),
                    label: Text(
                      !device.isSupported
                          ? 'Unsupported Protocol'
                          : (isConnecting ? 'Connecting...' : 'Connect'),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent,
                      foregroundColor: const Color(0xFF031521),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              if (onWakeOnLan != null && device.hasValidMac) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Send Wake-on-LAN Power On',
                  onPressed: onWakeOnLan,
                  icon: const Icon(Icons.power_settings_new_rounded, size: 20),
                ),
              ],
              if (onEditMac != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Configure MAC for Wake-on-LAN',
                  onPressed: onEditMac,
                  icon: const Icon(
                    Icons.settings_ethernet_rounded,
                    size: 20,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
              if (onDelete != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Forget TV',
                  onPressed: onDelete,
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Color _platformColor(TvPlatform platform) {
    switch (platform) {
      case TvPlatform.androidTv:
        return const Color(0xFF34D399);
      case TvPlatform.samsungTizen:
        return const Color(0xFF60A5FA);
      case TvPlatform.lgWebOs:
        return const Color(0xFFF472B6);
      case TvPlatform.roku:
        return const Color(0xFFA78BFA);
      case TvPlatform.sonyBravia:
        return const Color(0xFFFBBF24);
      case TvPlatform.panasonicViera:
        return const Color(0xFF38BDF8);
      case TvPlatform.vizioSmartCast:
        return const Color(0xFFFB923C);
      case TvPlatform.philipsJointSpace:
        return const Color(0xFF2DD4BF);
      case TvPlatform.fireTvAdb:
        return const Color(0xFFF97316);
      case TvPlatform.dlnaUpnp:
        return const Color(0xFFC084FC);
      case TvPlatform.unknown:
        return AppTheme.textMuted;
    }
  }

  IconData _platformIcon(TvPlatform platform) {
    switch (platform) {
      case TvPlatform.androidTv:
        return Icons.android_rounded;
      case TvPlatform.roku:
        return Icons.connected_tv_rounded;
      case TvPlatform.unknown:
        return Icons.devices_other_rounded;
      default:
        return Icons.tv_rounded;
    }
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.icon,
    required this.text,
    this.color = AppTheme.textSecondary,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
