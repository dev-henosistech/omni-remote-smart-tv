import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';
import '../../models/tv_capability.dart';
import '../../state/app_controller.dart';

/// 4. Connected Device Dashboard: displays TV hardware/network telemetry,
/// signal latency, quick controls, supported capability summary, and navigation hub.
class ConnectedDashboardScreen extends StatelessWidget {
  const ConnectedDashboardScreen({
    super.key,
    required this.controller,
    required this.onNavigateTab,
    required this.onOpenDiscovery,
    required this.onOpenSavedDevices,
    required this.onOpenSettings,
  });

  final AppController controller;
  final void Function(int tabIndex) onNavigateTab;
  final VoidCallback onOpenDiscovery;
  final VoidCallback onOpenSavedDevices;
  final VoidCallback onOpenSettings;

  Future<void> _sendQuickCommand(
    BuildContext context,
    RemoteCommand command,
  ) async {
    try {
      await controller.sendCommand(command);
    } on TvException catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final snap = controller.connection;
        final device = snap.device;
        final telemetry = snap.telemetry;
        final caps = controller.activeCapabilities;

        return Scaffold(
          appBar: AppBar(
            title: const Text('OmniRemote'),
            actions: [
              IconButton(
                tooltip: 'Saved TVs',
                onPressed: onOpenSavedDevices,
                icon: const Icon(Icons.bookmarks_outlined),
              ),
              IconButton(
                tooltip: 'Settings',
                onPressed: onOpenSettings,
                icon: const Icon(Icons.tune_rounded),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              // Hero connected TV card
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: snap.isConnected
                        ? [
                            const Color(0xFF12263A),
                            AppTheme.surface,
                          ]
                        : [AppTheme.surfaceElevated, AppTheme.surface],
                  ),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: snap.isConnected
                        ? AppTheme.accent.withValues(alpha: 0.45)
                        : AppTheme.borderSubtle,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: (snap.isConnected
                                    ? AppTheme.success
                                    : AppTheme.accent)
                                .withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(
                            snap.isConnected
                                ? Icons.connected_tv_rounded
                                : Icons.tv_rounded,
                            color: snap.isConnected
                                ? AppTheme.success
                                : AppTheme.accent,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                device?.name ?? 'No Smart TV Connected',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: AppTheme.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                device != null
                                    ? '${device.manufacturer} • ${device.platform.shortName}'
                                    : 'Scan your local Wi-Fi to connect a TV',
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
                    const SizedBox(height: 16),
                    // Connection metrics bar
                    Row(
                      children: [
                        _MetricTile(
                          label: 'Status',
                          value: snap.status.label,
                          valueColor: snap.isConnected
                              ? AppTheme.success
                              : AppTheme.warning,
                        ),
                        const SizedBox(width: 10),
                        _MetricTile(
                          label: 'Latency',
                          value: telemetry.latencyMs != null
                              ? '${telemetry.latencyMs} ms'
                              : '--',
                        ),
                        const SizedBox(width: 10),
                        _MetricTile(
                          label: 'Volume',
                          value: telemetry.volumeLevel != null
                              ? (telemetry.isMuted == true
                                    ? 'Muted'
                                    : '${telemetry.volumeLevel}%')
                              : '--',
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: onOpenDiscovery,
                            icon: const Icon(Icons.radar_rounded, size: 18),
                            label: Text(
                              snap.isConnected ? 'Switch TV' : 'Discover TVs',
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
                        if (snap.isConnected) ...[
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: controller.disconnectDevice,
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
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // Quick Control Row
              if (snap.isConnected) ...[
                const Text(
                  'QUICK ACTIONS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _QuickActionPill(
                      icon: Icons.power_settings_new_rounded,
                      label: 'Power',
                      color: AppTheme.danger,
                      onTap: () =>
                          _sendQuickCommand(context, RemoteCommand.powerToggle),
                    ),
                    const SizedBox(width: 10),
                    _QuickActionPill(
                      icon: Icons.volume_off_rounded,
                      label: 'Mute',
                      onTap: () =>
                          _sendQuickCommand(context, RemoteCommand.muteToggle),
                    ),
                    const SizedBox(width: 10),
                    _QuickActionPill(
                      icon: Icons.home_rounded,
                      label: 'Home',
                      onTap: () =>
                          _sendQuickCommand(context, RemoteCommand.home),
                    ),
                    const SizedBox(width: 10),
                    _QuickActionPill(
                      icon: Icons.play_arrow_rounded,
                      label: 'Play/Pause',
                      onTap: () =>
                          _sendQuickCommand(context, RemoteCommand.playPause),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],

              // Control Modes Grid
              const Text(
                'CONTROL MODES',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 1.55,
                children: [
                  _HubTile(
                    icon: Icons.settings_remote_rounded,
                    title: 'Remote Control',
                    subtitle: 'D-Pad, Volume, Media',
                    color: AppTheme.accent,
                    onTap: () => onNavigateTab(1),
                  ),
                  _HubTile(
                    icon: Icons.touch_app_rounded,
                    title: 'Touchpad',
                    subtitle: 'Swipe, Tap & Scroll',
                    color: const Color(0xFF818CF8),
                    onTap: () => onNavigateTab(2),
                  ),
                  _HubTile(
                    icon: Icons.keyboard_rounded,
                    title: 'Keyboard',
                    subtitle: 'Search & Passwords',
                    color: const Color(0xFF34D399),
                    onTap: () => onNavigateTab(3),
                  ),
                  _HubTile(
                    icon: Icons.apps_rounded,
                    title: 'TV Apps',
                    subtitle: 'YouTube, Netflix & More',
                    color: const Color(0xFFF472B6),
                    onTap: () => onNavigateTab(4),
                  ),
                ],
              ),

              if (device != null) ...[
                const SizedBox(height: 22),
                const Text(
                  'TV INFORMATION & PROTOCOL',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Column(
                    children: [
                      _InfoRow('IP Address', '${device.ip}:${device.port}'),
                      _InfoRow('Protocol', device.platform.protocolName),
                      _InfoRow(
                        'Model',
                        device.modelName.isNotEmpty
                            ? device.modelName
                            : device.deviceType,
                      ),
                      _InfoRow(
                        'MAC (WoL)',
                        device.macAddress ?? 'Not reported',
                      ),
                      _InfoRow(
                        'Active App',
                        telemetry.activeAppName ?? 'Not reported by TV',
                      ),
                      _InfoRow(
                        'Wi-Fi Network',
                        controller.networkStatus.displayLabel,
                        isLast: true,
                      ),
                    ],
                  ),
                ),
              ],

              if (snap.isConnected && caps.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Text(
                  'PLATFORM CAPABILITIES',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: TvCapability.values.map((cap) {
                    final supported = caps.contains(cap);
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: supported
                            ? AppTheme.success.withValues(alpha: 0.12)
                            : AppTheme.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: supported
                              ? AppTheme.success.withValues(alpha: 0.35)
                              : AppTheme.borderSubtle,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            supported
                                ? Icons.check_circle_outline_rounded
                                : Icons.remove_circle_outline_rounded,
                            size: 13,
                            color: supported
                                ? AppTheme.success
                                : AppTheme.textMuted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            cap.label,
                            style: TextStyle(
                              fontSize: 11,
                              color: supported
                                  ? AppTheme.textPrimary
                                  : AppTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    this.valueColor = AppTheme.textPrimary,
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.bgDark.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 10.5, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: valueColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActionPill extends StatelessWidget {
  const _QuickActionPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = AppTheme.textPrimary,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: AppTheme.surfaceButton,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.borderSubtle),
          ),
          child: Column(
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HubTile extends StatelessWidget {
  const _HubTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, color: color, size: 21),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: AppTheme.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.label, this.value, {this.isLast = false});

  final String label;
  final String value;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 10),
      child: Row(
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
