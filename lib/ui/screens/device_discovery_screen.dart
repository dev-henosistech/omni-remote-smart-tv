import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/connection_state.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../../state/app_controller.dart';
import '../widgets/device_card.dart';

/// 2. Device Discovery Screen: scans local Wi-Fi using SSDP/UPnP and mDNS/Bonjour,
/// supports manual IP probing, displays TV metadata, and connects/disconnects.
class DeviceDiscoveryScreen extends StatefulWidget {
  const DeviceDiscoveryScreen({
    super.key,
    required this.controller,
    required this.onOpenPairing,
    required this.onOpenSavedDevices,
    required this.onConnected,
  });

  final AppController controller;
  final void Function(TvDevice device) onOpenPairing;
  final VoidCallback onOpenSavedDevices;
  final VoidCallback onConnected;

  @override
  State<DeviceDiscoveryScreen> createState() => _DeviceDiscoveryScreenState();
}

class _DeviceDiscoveryScreenState extends State<DeviceDiscoveryScreen> {
  String? _connectingDeviceId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.controller.discoveredDevices.isEmpty &&
          !widget.controller.isScanning) {
        widget.controller.startDiscovery();
      }
    });
  }

  Future<void> _handleConnect(TvDevice device) async {
    setState(() => _connectingDeviceId = device.id);
    try {
      final connectedImmediately = await widget.controller.connectToDevice(
        device,
      );
      if (!mounted) return;
      if (connectedImmediately) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Connected to ${device.name}')),
        );
        widget.onConnected();
      } else {
        widget.onOpenPairing(device);
      }
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e.recoveryHint != null ? '${e.message}\n${e.recoveryHint}' : e.message,
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Connection failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _connectingDeviceId = null);
    }
  }

  Future<void> _showManualIpDialog() async {
    final ipController = TextEditingController();
    TvPlatform? selectedPlatform;
    bool probing = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: AppTheme.borderSubtle),
              ),
              title: const Text('Add TV by IP Address'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Enter your Smart TV\'s local Wi-Fi IPv4 address. OmniRemote will actively probe documented local TV ports to verify the device.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: ipController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'TV IP Address',
                        hintText: '192.168.1.42',
                        prefixIcon: Icon(Icons.lan_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<TvPlatform?>(
                      initialValue: selectedPlatform,
                      dropdownColor: AppTheme.surfaceElevated,
                      decoration: const InputDecoration(
                        labelText: 'TV Platform (Optional)',
                        prefixIcon: Icon(Icons.tv_rounded),
                      ),
                      items: [
                        const DropdownMenuItem<TvPlatform?>(
                          value: null,
                          child: Text('Auto-detect via local probe'),
                        ),
                        ...TvPlatform.values
                            .where((p) => p != TvPlatform.unknown)
                            .map(
                              (p) => DropdownMenuItem<TvPlatform?>(
                                value: p,
                                child: Text(p.displayName),
                              ),
                            ),
                      ],
                      onChanged: (val) =>
                          setDialogState(() => selectedPlatform = val),
                    ),
                    if (dialogError != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppTheme.danger.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          dialogError!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.danger,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: probing ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: probing
                      ? null
                      : () async {
                          setDialogState(() {
                            probing = true;
                            dialogError = null;
                          });
                          try {
                            final found = await widget.controller
                                .probeManualDevice(
                                  ipController.text,
                                  platformHint: selectedPlatform,
                                );
                            if (ctx.mounted) Navigator.of(ctx).pop();
                            if (mounted) {
                              await _handleConnect(found);
                            }
                          } catch (e) {
                            setDialogState(() {
                              probing = false;
                              if (e is TvException) {
                                dialogError = e.recoveryHint != null
                                    ? '${e.message}\n\n${e.recoveryHint}'
                                    : e.message;
                              } else {
                                dialogError = e.toString();
                              }
                            });
                          }
                        },
                  icon: probing
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.search_rounded, size: 18),
                  label: Text(probing ? 'Probing...' : 'Verify & Connect'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final net = ctrl.networkStatus;
        final activeId = ctrl.connection.device?.id;
        final isConnected = ctrl.connection.isConnected;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Discover Smart TVs'),
            actions: [
              IconButton(
                tooltip: 'Saved TVs',
                onPressed: widget.onOpenSavedDevices,
                icon: const Icon(Icons.bookmarks_outlined),
              ),
              IconButton(
                tooltip: 'Manual IP Entry',
                onPressed: _showManualIpDialog,
                icon: const Icon(Icons.add_link_rounded),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: ctrl.startDiscovery,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                _WifiStatusCard(
                  label: net.displayLabel,
                  isOnline: net.isWifiConnected || net.localIp != null,
                  isScanning: ctrl.isScanning || ctrl.isDeepScanning,
                  onScanToggle: (ctrl.isScanning || ctrl.isDeepScanning)
                      ? ctrl.stopDiscovery
                      : ctrl.startDiscovery,
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.troubleshoot_rounded,
                            size: 19,
                            color: AppTheme.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              (ctrl.isDeepScanning ||
                                      (ctrl.isScanning &&
                                          ctrl.deepScanProgress > 0))
                                  ? 'Scanning subnet ${net.subnetCidr ?? ''} (${(ctrl.deepScanProgress * 100).round()}%)'
                                  : 'TV not appearing? Deep Scan ${net.subnetCidr ?? 'LAN'}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed:
                                (ctrl.isDeepScanning ||
                                    (ctrl.isScanning &&
                                        ctrl.deepScanProgress > 0))
                                ? ctrl.stopDiscovery
                                : ctrl.startDeepLanScan,
                            child: Text(
                              (ctrl.isDeepScanning ||
                                      (ctrl.isScanning &&
                                          ctrl.deepScanProgress > 0))
                                  ? 'Stop'
                                  : 'Deep Scan',
                            ),
                          ),
                        ],
                      ),
                      if (ctrl.isDeepScanning ||
                          (ctrl.isScanning && ctrl.deepScanProgress > 0)) ...[
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: ctrl.deepScanProgress,
                            minHeight: 5,
                            backgroundColor: AppTheme.surfaceElevated,
                            color: AppTheme.accent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (ctrl.lastError != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.danger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppTheme.danger.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          color: AppTheme.danger,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            ctrl.lastError!,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: ctrl.clearError,
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'NEARBY TVS (${ctrl.discoveredDevices.length})',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _showManualIpDialog,
                      icon: const Icon(Icons.edit_location_alt_outlined, size: 16),
                      label: const Text('Manual IP'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (ctrl.discoveredDevices.isEmpty)
                  _EmptyDiscoveryState(
                    isScanning: ctrl.isScanning,
                    onManualIp: _showManualIpDialog,
                    onRescan: ctrl.startDiscovery,
                  )
                else
                  ...ctrl.discoveredDevices.map((device) {
                    final connectedThis = isConnected && activeId == device.id;
                    final connectingThis =
                        _connectingDeviceId == device.id ||
                        (ctrl.connection.status ==
                                TvConnectionStatus.connecting &&
                            activeId == device.id);
                    return DeviceCard(
                      device: device,
                      isConnected: connectedThis,
                      isConnecting: connectingThis,
                      onConnect: () => _handleConnect(device),
                      onDisconnect: ctrl.disconnectDevice,
                      onWakeOnLan: device.hasValidMac
                          ? () => ctrl.sendWakeOnLan(device)
                          : null,
                    );
                  }),
                if (ctrl.savedDevices.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'PREVIOUSLY CONNECTED',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      TextButton(
                        onPressed: widget.onOpenSavedDevices,
                        child: const Text('Manage'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...ctrl.savedDevices.take(3).map((saved) {
                    final connectedThis = isConnected && activeId == saved.id;
                    return DeviceCard(
                      device: saved,
                      isConnected: connectedThis,
                      isConnecting: _connectingDeviceId == saved.id,
                      onConnect: () => _handleConnect(saved),
                      onDisconnect: ctrl.disconnectDevice,
                      onWakeOnLan: saved.hasValidMac
                          ? () => ctrl.sendWakeOnLan(saved)
                          : null,
                    );
                  }),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _WifiStatusCard extends StatelessWidget {
  const _WifiStatusCard({
    required this.label,
    required this.isOnline,
    required this.isScanning,
    required this.onScanToggle,
  });

  final String label;
  final bool isOnline;
  final bool isScanning;
  final VoidCallback onScanToggle;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppTheme.surfaceElevated,
            AppTheme.surface,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: (isOnline ? AppTheme.accent : AppTheme.warning)
                  .withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded,
              color: isOnline ? AppTheme.accent : AppTheme.warning,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  isScanning
                      ? 'Scanning SSDP/UPnP & mDNS/Bonjour...'
                      : 'Local Wi-Fi discovery (no cloud required)',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: onScanToggle,
            style: FilledButton.styleFrom(
              backgroundColor:
                  isScanning ? AppTheme.surfaceButton : AppTheme.accent,
              foregroundColor:
                  isScanning ? AppTheme.textPrimary : const Color(0xFF031521),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(isScanning ? 'Stop' : 'Scan'),
          ),
        ],
      ),
    );
  }
}

class _EmptyDiscoveryState extends StatelessWidget {
  const _EmptyDiscoveryState({
    required this.isScanning,
    required this.onManualIp,
    required this.onRescan,
  });

  final bool isScanning;
  final VoidCallback onManualIp;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Column(
        children: [
          if (isScanning) ...[
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: AppTheme.accent,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Scanning Local Wi-Fi Network...',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Listening for Android TV, Samsung, LG, Roku, Sony, Panasonic, Vizio, Philips, and UPnP/DLNA Smart TVs via SSDP & mDNS.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
            ),
          ] else ...[
            const Icon(
              Icons.tv_off_rounded,
              size: 42,
              color: AppTheme.textMuted,
            ),
            const SizedBox(height: 14),
            const Text(
              'No Smart TVs Found Yet',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Check: (1) TV is powered ON on the same Wi-Fi, (2) iPhone Settings > Privacy & Security > Local Network > OmniRemote is ON, (3) On Panasonic Viera TVs enable Menu > Network > TV Remote App Settings > TV Remote: ON, (4) VPN & Guest Wi-Fi are OFF. Or tap Enter IP using the IP shown in your TV\'s Network Settings.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: onRescan,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Scan Again'),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: onManualIp,
                  icon: const Icon(Icons.add_link_rounded, size: 18),
                  label: const Text('Enter IP'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
