import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/theme/app_theme.dart';
import '../../models/tv_platform.dart';
import '../../state/app_controller.dart';

/// 9. Settings Screen: configures haptics, auto-reconnect, touchpad sensitivity,
/// discovery timeout, secure TLS preference, live protocol log viewer, and
/// supported Smart TV brand matrix.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  void _showLogsSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          maxChildSize: 0.92,
          builder: (_, scrollController) {
            return ListenableBuilder(
              listenable: controller.logger,
              builder: (_, _) {
                final logs = controller.logger.entries.reversed.toList();
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Local Network & Protocol Logs',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: controller.logger.clear,
                            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                            label: const Text('Clear'),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: AppTheme.borderSubtle),
                    Expanded(
                      child: logs.isEmpty
                          ? const Center(
                              child: Text(
                                'No logs recorded yet.',
                                style: TextStyle(color: AppTheme.textMuted),
                              ),
                            )
                          : ListView.builder(
                              controller: scrollController,
                              padding: const EdgeInsets.all(14),
                              itemCount: logs.length,
                              itemBuilder: (_, idx) {
                                final entry = logs[idx];
                                final color = switch (entry.level) {
                                  LogLevel.error => AppTheme.danger,
                                  LogLevel.warning => AppTheme.warning,
                                  LogLevel.info => AppTheme.accent,
                                  LogLevel.debug => AppTheme.textSecondary,
                                };
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Text(
                                    entry.format(),
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 11.5,
                                      color: color,
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.settings;
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              const _SectionLabel('REMOTE & INTERACTION'),
              _SettingsCard(
                children: [
                  SwitchListTile(
                    value: s.hapticFeedback,
                    onChanged: (v) =>
                        controller.updateSettings(s.copyWith(hapticFeedback: v)),
                    title: const Text('Haptic Feedback'),
                    subtitle: const Text(
                      'Tactile vibration when pressing remote buttons',
                    ),
                    secondary: const Icon(
                      Icons.vibration_rounded,
                      color: AppTheme.accent,
                    ),
                  ),
                  const Divider(height: 1, color: AppTheme.borderSubtle),
                  ListTile(
                    leading: const Icon(
                      Icons.touch_app_rounded,
                      color: AppTheme.accent,
                    ),
                    title: const Text('Touchpad Sensitivity'),
                    subtitle: Slider(
                      value: s.touchpadSensitivity,
                      min: 0.6,
                      max: 2.2,
                      divisions: 8,
                      label: '${s.touchpadSensitivity.toStringAsFixed(1)}x',
                      onChanged: (v) => controller.updateSettings(
                        s.copyWith(touchpadSensitivity: v),
                      ),
                    ),
                    trailing: Text(
                      '${s.touchpadSensitivity.toStringAsFixed(1)}x',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const _SectionLabel('LOCAL NETWORKING'),
              _SettingsCard(
                children: [
                  SwitchListTile(
                    value: s.autoReconnect,
                    onChanged: (v) =>
                        controller.updateSettings(s.copyWith(autoReconnect: v)),
                    title: const Text('Auto-Reconnect Last TV'),
                    subtitle: const Text(
                      'Reconnect to your last paired TV automatically on launch',
                    ),
                    secondary: const Icon(
                      Icons.sync_rounded,
                      color: AppTheme.accent,
                    ),
                  ),
                  const Divider(height: 1, color: AppTheme.borderSubtle),
                  SwitchListTile(
                    value: s.preferSecureConnections,
                    onChanged: (v) => controller.updateSettings(
                      s.copyWith(preferSecureConnections: v),
                    ),
                    title: const Text('Prefer Encrypted Local TLS/WSS'),
                    subtitle: const Text(
                      'Use WSS/TLS ports (8002, 3001, 6466) when supported by TV',
                    ),
                    secondary: const Icon(
                      Icons.enhanced_encryption_outlined,
                      color: AppTheme.accent,
                    ),
                  ),
                  const Divider(height: 1, color: AppTheme.borderSubtle),
                  ListTile(
                    leading: const Icon(
                      Icons.radar_rounded,
                      color: AppTheme.accent,
                    ),
                    title: const Text('Discovery Scan Duration'),
                    subtitle: Text('${s.discoveryTimeoutSeconds} seconds'),
                    trailing: DropdownButton<int>(
                      value: s.discoveryTimeoutSeconds,
                      dropdownColor: AppTheme.surfaceElevated,
                      underline: const SizedBox.shrink(),
                      items: const [4, 6, 10, 15]
                          .map(
                            (sec) => DropdownMenuItem<int>(
                              value: sec,
                              child: Text('${sec}s'),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) {
                          controller.updateSettings(
                            s.copyWith(discoveryTimeoutSeconds: v),
                          );
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const _SectionLabel('DIAGNOSTICS'),
              _SettingsCard(
                children: [
                  SwitchListTile(
                    value: s.verboseLogging,
                    onChanged: (v) =>
                        controller.updateSettings(s.copyWith(verboseLogging: v)),
                    title: const Text('Verbose Protocol Logging'),
                    subtitle: const Text(
                      'Record SSDP, mDNS, WebSocket, and TLS handshake events',
                    ),
                    secondary: const Icon(
                      Icons.bug_report_outlined,
                      color: AppTheme.accent,
                    ),
                  ),
                  const Divider(height: 1, color: AppTheme.borderSubtle),
                  ListTile(
                    leading: const Icon(
                      Icons.terminal_rounded,
                      color: AppTheme.accent,
                    ),
                    title: const Text('Inspect Protocol & Network Logs'),
                    subtitle: Text(
                      '${controller.logger.entries.length} log entries captured',
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => _showLogsSheet(context),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const _SectionLabel('SUPPORTED SMART TV PLATFORMS'),
              _SettingsCard(
                children: TvPlatform.values
                    .where((p) => p != TvPlatform.unknown)
                    .map(
                      (p) => ListTile(
                        leading: const Icon(
                          Icons.tv_rounded,
                          color: AppTheme.accent,
                        ),
                        title: Text(
                          p.displayName,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                        subtitle: Text(
                          '${p.protocolName} (Default port ${p.defaultPort})',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppTheme.borderSubtle),
      ),
      child: Column(children: children),
    );
  }
}
