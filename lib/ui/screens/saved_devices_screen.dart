import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/tv_device.dart';
import '../../state/app_controller.dart';
import '../widgets/device_card.dart';

/// 10. Saved Devices Screen: manages previously connected Smart TVs, stored
/// pairing credentials, MAC addresses for Wake-on-LAN, and 1-tap reconnection.
class SavedDevicesScreen extends StatefulWidget {
  const SavedDevicesScreen({
    super.key,
    required this.controller,
    required this.onOpenPairing,
    required this.onOpenDiscovery,
    required this.onConnected,
  });

  final AppController controller;
  final void Function(TvDevice device) onOpenPairing;
  final VoidCallback onOpenDiscovery;
  final VoidCallback onConnected;

  @override
  State<SavedDevicesScreen> createState() => _SavedDevicesScreenState();
}

class _SavedDevicesScreenState extends State<SavedDevicesScreen> {
  String? _connectingId;

  Future<void> _reconnect(TvDevice device) async {
    setState(() => _connectingId = device.id);
    try {
      final connected = await widget.controller.connectToDevice(device);
      if (!mounted) return;
      if (connected) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Reconnected to ${device.name}')),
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
        ),
      );
    } finally {
      if (mounted) setState(() => _connectingId = null);
    }
  }

  Future<void> _editMacAddress(TvDevice device) async {
    final macController = TextEditingController(text: device.macAddress ?? '');
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text('Wake-on-LAN MAC (${device.name})'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Enter your TV\'s Wi-Fi or Ethernet MAC address (e.g. AA:BB:CC:11:22:33) to enable Wake-on-LAN Power On.',
                style: TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: macController,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'MAC Address',
                  hintText: 'AA:BB:CC:11:22:33',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                await widget.controller.updateSavedDeviceMac(
                  device,
                  macController.text,
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Save MAC'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _confirmForget(TvDevice device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Forget Smart TV?'),
        content: Text(
          'This removes "${device.name}" and permanently deletes its stored pairing token from secure storage.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Forget TV'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.controller.removeSavedDevice(device.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final saved = widget.controller.savedDevices;
        final activeId = widget.controller.connection.device?.id;
        final isConnected = widget.controller.connection.isConnected;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Saved Smart TVs'),
            actions: [
              IconButton(
                tooltip: 'Discover New TV',
                onPressed: widget.onOpenDiscovery,
                icon: const Icon(Icons.add_rounded),
              ),
            ],
          ),
          body: saved.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.bookmarks_outlined,
                          size: 48,
                          color: AppTheme.textMuted,
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'No Saved Smart TVs Yet',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Once you pair and connect to a TV on your local Wi-Fi network, it appears here for instant reconnection.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: widget.onOpenDiscovery,
                          icon: const Icon(Icons.radar_rounded),
                          label: const Text('Discover Smart TVs'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                  itemCount: saved.length,
                  itemBuilder: (context, index) {
                    final tv = saved[index];
                    return DeviceCard(
                      device: tv,
                      isConnected: isConnected && activeId == tv.id,
                      isConnecting: _connectingId == tv.id,
                      onConnect: () => _reconnect(tv),
                      onDisconnect: widget.controller.disconnectDevice,
                      onEditMac: () => _editMacAddress(tv),
                      onWakeOnLan: tv.hasValidMac
                          ? () async {
                              try {
                                await widget.controller.sendWakeOnLan(tv);
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Sent Wake-on-LAN packet to ${tv.name}',
                                    ),
                                  ),
                                );
                              } on TvException catch (e) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(e.message)),
                                );
                              }
                            }
                          : null,
                      onDelete: () => _confirmForget(tv),
                    );
                  },
                ),
        );
      },
    );
  }
}
