import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';
import '../../models/tv_capability.dart';
import '../../state/app_controller.dart';
import '../widgets/connection_banner.dart';
import '../widgets/dpad_widget.dart';
import '../widgets/remote_button.dart';

/// 5. Remote Control Screen: complete tactile physical-remote layout with
/// Power, Volume, Channels, D-Pad, Navigation, Media, and Additional Controls.
class RemoteControlScreen extends StatelessWidget {
  const RemoteControlScreen({
    super.key,
    required this.controller,
    required this.onOpenDiscovery,
  });

  final AppController controller;
  final VoidCallback onOpenDiscovery;

  Future<void> _dispatch(
    BuildContext context,
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    try {
      await controller.sendCommand(command, isLongPress: isLongPress);
    } on UnsupportedFeatureException catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${e.message} ${e.recoveryHint ?? ''}'.trim())),
      );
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
        final connected = snap.isConnected;
        final canPowerOn =
            connected || (snap.device?.hasValidMac ?? false);

        return Scaffold(
          appBar: AppBar(
            title: const Text('Remote Control'),
            actions: [
              IconButton(
                tooltip: 'Switch / Discover TV',
                onPressed: onOpenDiscovery,
                icon: const Icon(Icons.cast_rounded),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
            children: [
              ConnectionBanner(
                snapshot: snap,
                onTapSwitchDevice: onOpenDiscovery,
                onDisconnect: controller.disconnectDevice,
              ),
              const SizedBox(height: 18),

              // Top Row: Power Off/Toggle, Power On (WoL/Net), Input, Voice Search
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  RemoteButton(
                    icon: Icons.power_settings_new_rounded,
                    label: 'Power',
                    tooltip: 'Power Toggle / Off',
                    width: 76,
                    height: 60,
                    backgroundColor: AppTheme.danger.withValues(alpha: 0.18),
                    iconColor: AppTheme.danger,
                    supported: connected && controller.supports(TvCapability.powerOff),
                    onTap: () => _dispatch(context, RemoteCommand.powerToggle),
                    onLongPress: () => _dispatch(context, RemoteCommand.powerOff),
                  ),
                  RemoteButton(
                    icon: Icons.bolt_rounded,
                    label: 'Wake TV',
                    tooltip: 'Power On (Network / Wake-on-LAN)',
                    width: 76,
                    height: 60,
                    iconColor: AppTheme.success,
                    supported: canPowerOn,
                    onTap: () => _dispatch(context, RemoteCommand.powerOn),
                  ),
                  RemoteButton(
                    icon: Icons.input_rounded,
                    label: 'Source',
                    tooltip: 'Input / Source Selection',
                    width: 76,
                    height: 60,
                    supported:
                        connected && controller.supports(TvCapability.inputSource),
                    onTap: () => _dispatch(context, RemoteCommand.inputSource),
                  ),
                  RemoteButton(
                    icon: Icons.mic_none_rounded,
                    label: 'Voice',
                    tooltip: 'Voice Search / Assistant',
                    width: 76,
                    height: 60,
                    iconColor: AppTheme.accent,
                    supported:
                        connected && controller.supports(TvCapability.voiceSearch),
                    onTap: () => _dispatch(context, RemoteCommand.voiceSearch),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Volume Rocker | Center Utility Column | Channel Rocker
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _VerticalRocker(
                    title: 'VOL',
                    topIcon: Icons.add_rounded,
                    bottomIcon: Icons.remove_rounded,
                    enabled:
                        connected && controller.supports(TvCapability.volumeControl),
                    onTop: () => _dispatch(context, RemoteCommand.volumeUp),
                    onBottom: () => _dispatch(context, RemoteCommand.volumeDown),
                  ),
                  Column(
                    children: [
                      RemoteButton(
                        icon: snap.telemetry.isMuted == true
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        label: snap.telemetry.isMuted == true ? 'Unmute' : 'Mute',
                        tooltip: 'Mute / Unmute',
                        width: 84,
                        height: 60,
                        supported:
                            connected &&
                            controller.supports(TvCapability.volumeControl),
                        onTap: () =>
                            _dispatch(context, RemoteCommand.muteToggle),
                      ),
                      const SizedBox(height: 12),
                      RemoteButton(
                        icon: Icons.home_rounded,
                        label: 'Home',
                        tooltip: 'Home',
                        width: 84,
                        height: 60,
                        iconColor: AppTheme.accent,
                        supported: connected,
                        onTap: () => _dispatch(context, RemoteCommand.home),
                      ),
                    ],
                  ),
                  _VerticalRocker(
                    title: 'CH',
                    topIcon: Icons.keyboard_arrow_up_rounded,
                    bottomIcon: Icons.keyboard_arrow_down_rounded,
                    enabled:
                        connected &&
                        controller.supports(TvCapability.channelControl),
                    onTop: () => _dispatch(context, RemoteCommand.channelUp),
                    onBottom: () =>
                        _dispatch(context, RemoteCommand.channelDown),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Precision Circular D-Pad
              Center(
                child: DpadWidget(
                  enabled:
                      connected &&
                      controller.supports(TvCapability.dpadNavigation),
                  onCommand: (cmd) => _dispatch(context, cmd),
                  onLongPressCommand: (cmd) =>
                      _dispatch(context, cmd, isLongPress: true),
                ),
              ),
              const SizedBox(height: 18),

              // Navigation Row: Back, Menu, Settings, Info
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  RemoteButton(
                    icon: Icons.arrow_back_rounded,
                    label: 'Back',
                    tooltip: 'Back',
                    width: 76,
                    height: 58,
                    supported: connected,
                    onTap: () => _dispatch(context, RemoteCommand.back),
                  ),
                  RemoteButton(
                    icon: Icons.menu_rounded,
                    label: 'Menu',
                    tooltip: 'Menu',
                    width: 76,
                    height: 58,
                    supported: connected,
                    onTap: () => _dispatch(context, RemoteCommand.menu),
                  ),
                  RemoteButton(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    tooltip: 'TV Settings',
                    width: 76,
                    height: 58,
                    supported: connected,
                    onTap: () => _dispatch(context, RemoteCommand.settings),
                  ),
                  RemoteButton(
                    icon: Icons.info_outline_rounded,
                    label: 'Info',
                    tooltip: 'Information',
                    width: 76,
                    height: 58,
                    supported:
                        connected && controller.supports(TvCapability.infoButton),
                    onTap: () => _dispatch(context, RemoteCommand.info),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Additional TV Controls: TV Guide, Subtitles
              Row(
                children: [
                  Expanded(
                    child: RemoteButton(
                      icon: Icons.dvr_rounded,
                      label: 'TV Guide',
                      tooltip: 'Electronic Program Guide',
                      height: 54,
                      supported:
                          connected && controller.supports(TvCapability.tvGuide),
                      onTap: () => _dispatch(context, RemoteCommand.tvGuide),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: RemoteButton(
                      icon: Icons.subtitles_outlined,
                      label: 'Subtitles',
                      tooltip: 'Closed Captions / Subtitles',
                      height: 54,
                      supported:
                          connected && controller.supports(TvCapability.subtitles),
                      onTap: () => _dispatch(context, RemoteCommand.subtitles),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Media Playback Cluster
              const Text(
                'MEDIA PLAYBACK',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppTheme.borderSubtle),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        RemoteButton(
                          icon: Icons.skip_previous_rounded,
                          tooltip: 'Previous',
                          size: 54,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () =>
                              _dispatch(context, RemoteCommand.previous),
                        ),
                        RemoteButton(
                          icon: Icons.fast_rewind_rounded,
                          tooltip: 'Rewind',
                          size: 54,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(context, RemoteCommand.rewind),
                        ),
                        RemoteButton(
                          icon: Icons.play_arrow_rounded,
                          tooltip: 'Play',
                          size: 58,
                          iconColor: AppTheme.accent,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(context, RemoteCommand.play),
                        ),
                        RemoteButton(
                          icon: Icons.pause_rounded,
                          tooltip: 'Pause',
                          size: 54,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(context, RemoteCommand.pause),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        RemoteButton(
                          icon: Icons.stop_rounded,
                          tooltip: 'Stop',
                          width: 96,
                          height: 48,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(context, RemoteCommand.stop),
                        ),
                        RemoteButton(
                          icon: Icons.fast_forward_rounded,
                          tooltip: 'Fast Forward',
                          width: 96,
                          height: 48,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () =>
                              _dispatch(context, RemoteCommand.fastForward),
                        ),
                        RemoteButton(
                          icon: Icons.skip_next_rounded,
                          tooltip: 'Next',
                          width: 96,
                          height: 48,
                          supported:
                              connected &&
                              controller.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(context, RemoteCommand.next),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _VerticalRocker extends StatelessWidget {
  const _VerticalRocker({
    required this.title,
    required this.topIcon,
    required this.bottomIcon,
    required this.enabled,
    required this.onTop,
    required this.onBottom,
  });

  final String title;
  final IconData topIcon;
  final IconData bottomIcon;
  final bool enabled;
  final VoidCallback onTop;
  final VoidCallback onBottom;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 78,
      height: 142,
      decoration: BoxDecoration(
        color: enabled
            ? AppTheme.surfaceButton
            : AppTheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppTheme.borderSubtle),
        boxShadow: enabled
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          InkWell(
            onTap: enabled ? onTop : null,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            child: SizedBox(
              width: 78,
              height: 52,
              child: Icon(
                topIcon,
                size: 28,
                color: enabled ? AppTheme.textPrimary : AppTheme.textMuted,
              ),
            ),
          ),
          Text(
            title,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.0,
              color: AppTheme.textSecondary,
            ),
          ),
          InkWell(
            onTap: enabled ? onBottom : null,
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(24),
            ),
            child: SizedBox(
              width: 78,
              height: 52,
              child: Icon(
                bottomIcon,
                size: 28,
                color: enabled ? AppTheme.textPrimary : AppTheme.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
