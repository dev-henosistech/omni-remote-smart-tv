import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';
import '../../models/tv_capability.dart';
import '../../models/tv_device.dart';
import '../../models/tv_input_source.dart';
import '../../state/app_controller.dart';
import '../widgets/connection_banner.dart';
import '../widgets/dpad_widget.dart';
import '../widgets/remote_button.dart';

/// 5. Remote Control Screen: complete tactile physical-remote layout with
/// Power, Volume (rocker + live slider), Channels, D-Pad, Navigation, Media,
/// 0-9 Number Pad + Color Keys, Direct HDMI Input Picker, and Multi-Room TV Switcher.
class RemoteControlScreen extends StatefulWidget {
  const RemoteControlScreen({
    super.key,
    required this.controller,
    required this.onOpenDiscovery,
  });

  final AppController controller;
  final VoidCallback onOpenDiscovery;

  @override
  State<RemoteControlScreen> createState() => _RemoteControlScreenState();
}

class _RemoteControlScreenState extends State<RemoteControlScreen> {
  double? _draggingVolume;

  Future<void> _dispatch(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    try {
      await widget.controller.sendCommand(command, isLongPress: isLongPress);
    } on UnsupportedFeatureException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${e.message} ${e.recoveryHint ?? ''}'.trim())),
      );
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  Future<void> _handleSourceTap() async {
    if (!widget.controller.supports(TvCapability.inputSourceList)) {
      await _dispatch(RemoteCommand.inputSource);
      return;
    }

    List<TvInputSource> inputs = const <TvInputSource>[];
    try {
      inputs = await widget.controller.fetchInputSources();
    } catch (_) {}

    if (!mounted) return;
    if (inputs.isEmpty) {
      await _dispatch(RemoteCommand.inputSource);
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.input_rounded, color: AppTheme.accent),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Select HDMI / TV Input',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _dispatch(RemoteCommand.inputSource);
                      },
                      child: const Text('Cycle Input'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ...inputs.map(
                  (src) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: AppTheme.surfaceElevated,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: src.isActive
                              ? AppTheme.accent
                              : AppTheme.borderSubtle,
                        ),
                      ),
                      child: ListTile(
                        leading: Icon(
                          src.label.toLowerCase().contains('hdmi')
                              ? Icons.settings_input_hdmi_rounded
                              : Icons.live_tv_rounded,
                          color: src.isActive
                              ? AppTheme.accent
                              : AppTheme.textSecondary,
                        ),
                        title: Text(
                          src.label,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        trailing: src.isActive
                            ? const Icon(
                                Icons.check_circle_rounded,
                                color: AppTheme.success,
                                size: 20,
                              )
                            : const Icon(Icons.chevron_right_rounded),
                        onTap: () async {
                          Navigator.of(ctx).pop();
                          try {
                            await widget.controller.selectInputSource(src.id);
                          } on TvException catch (e) {
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(e.message)),
                            );
                          }
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openKeypadSheet() async {
    final supportsDigits = widget.controller.supports(
      TvCapability.numericKeypad,
    );
    final supportsColors = widget.controller.supports(TvCapability.colorKeys);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (ctx) {
        Widget digitBtn(String label, RemoteCommand cmd) {
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: SizedBox(
                height: 54,
                child: FilledButton.tonal(
                  onPressed: supportsDigits ? () => _dispatch(cmd) : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.surfaceButton,
                    foregroundColor: AppTheme.textPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: const BorderSide(color: AppTheme.borderSubtle),
                    ),
                  ),
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        Widget colorBtn(Color color, String label, RemoteCommand cmd) {
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: InkWell(
                onTap: supportsColors ? () => _dispatch(cmd) : null,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  height: 40,
                  decoration: BoxDecoration(
                    color: supportsColors
                        ? color.withValues(alpha: 0.22)
                        : AppTheme.surfaceElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: supportsColors ? color : AppTheme.borderSubtle,
                    ),
                  ),
                  child: Center(
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: supportsColors ? color : AppTheme.textMuted,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Number Pad & Color Keys',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    digitBtn('1', RemoteCommand.digit1),
                    digitBtn('2', RemoteCommand.digit2),
                    digitBtn('3', RemoteCommand.digit3),
                  ],
                ),
                Row(
                  children: [
                    digitBtn('4', RemoteCommand.digit4),
                    digitBtn('5', RemoteCommand.digit5),
                    digitBtn('6', RemoteCommand.digit6),
                  ],
                ),
                Row(
                  children: [
                    digitBtn('7', RemoteCommand.digit7),
                    digitBtn('8', RemoteCommand.digit8),
                    digitBtn('9', RemoteCommand.digit9),
                  ],
                ),
                Row(
                  children: [
                    digitBtn('←', RemoteCommand.back),
                    digitBtn('0', RemoteCommand.digit0),
                    digitBtn('OK', RemoteCommand.enter),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    colorBtn(
                      const Color(0xFFEF4444),
                      'Red',
                      RemoteCommand.colorRed,
                    ),
                    colorBtn(
                      const Color(0xFF22C55E),
                      'Green',
                      RemoteCommand.colorGreen,
                    ),
                    colorBtn(
                      const Color(0xFFEAB308),
                      'Yellow',
                      RemoteCommand.colorYellow,
                    ),
                    colorBtn(
                      const Color(0xFF3B82F6),
                      'Blue',
                      RemoteCommand.colorBlue,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _switchSavedTv(TvDevice tv) async {
    try {
      final ok = await widget.controller.connectToDevice(tv);
      if (!mounted) return;
      if (!ok) {
        widget.onOpenDiscovery();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Switched to ${tv.name}')),
        );
      }
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final snap = ctrl.connection;
        final connected = snap.isConnected;
        final canPowerOn = connected || (snap.device?.hasValidMac ?? false);
        final saved = ctrl.savedDevices;
        final supportsAbsVol =
            connected && ctrl.supports(TvCapability.volumeAbsolute);
        final maxVol = (snap.telemetry.maxVolume ?? 100).toDouble();
        final currentVol =
            (_draggingVolume ?? (snap.telemetry.volumeLevel ?? 20).toDouble())
                .clamp(0.0, maxVol);

        return Scaffold(
          appBar: AppBar(
            title: const Text('Remote Control'),
            actions: [
              if (saved.length > 1)
                PopupMenuButton<TvDevice>(
                  tooltip: 'Quick Switch Saved TV',
                  icon: const Icon(Icons.swap_horiz_rounded),
                  color: AppTheme.surfaceElevated,
                  onSelected: _switchSavedTv,
                  itemBuilder: (_) => saved
                      .map(
                        (tv) => PopupMenuItem<TvDevice>(
                          value: tv,
                          child: Row(
                            children: [
                              Icon(
                                snap.device?.id == tv.id && connected
                                    ? Icons.check_circle_rounded
                                    : Icons.tv_rounded,
                                size: 18,
                                color: snap.device?.id == tv.id && connected
                                    ? AppTheme.success
                                    : AppTheme.textSecondary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  tv.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
              IconButton(
                tooltip: 'Number Pad & Color Keys',
                onPressed: connected ? _openKeypadSheet : null,
                icon: const Icon(Icons.dialpad_rounded),
              ),
              IconButton(
                tooltip: 'Switch / Discover TV',
                onPressed: widget.onOpenDiscovery,
                icon: const Icon(Icons.cast_rounded),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
            children: [
              ConnectionBanner(
                snapshot: snap,
                onTapSwitchDevice: widget.onOpenDiscovery,
                onDisconnect: ctrl.disconnectDevice,
              ),
              const SizedBox(height: 16),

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
                    supported: connected && ctrl.supports(TvCapability.powerOff),
                    onTap: () => _dispatch(RemoteCommand.powerToggle),
                    onLongPress: () => _dispatch(RemoteCommand.powerOff),
                  ),
                  RemoteButton(
                    icon: Icons.bolt_rounded,
                    label: 'Wake TV',
                    tooltip: 'Power On (Network / Wake-on-LAN)',
                    width: 76,
                    height: 60,
                    iconColor: AppTheme.success,
                    supported: canPowerOn,
                    onTap: () => _dispatch(RemoteCommand.powerOn),
                  ),
                  RemoteButton(
                    icon: Icons.input_rounded,
                    label: 'Source',
                    tooltip: ctrl.supports(TvCapability.inputSourceList)
                        ? 'Direct HDMI / Input Picker'
                        : 'Input / Source Selection',
                    width: 76,
                    height: 60,
                    supported:
                        connected && ctrl.supports(TvCapability.inputSource),
                    onTap: _handleSourceTap,
                  ),
                  RemoteButton(
                    icon: Icons.mic_none_rounded,
                    label: 'Voice',
                    tooltip: 'Voice Search / Assistant',
                    width: 76,
                    height: 60,
                    iconColor: AppTheme.accent,
                    supported:
                        connected && ctrl.supports(TvCapability.voiceSearch),
                    onTap: () => _dispatch(RemoteCommand.voiceSearch),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Live Direct Volume Slider (shown when TV supports absolute volume)
              if (supportsAbsVol) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.volume_down_rounded,
                        size: 20,
                        color: AppTheme.textSecondary,
                      ),
                      Expanded(
                        child: Slider(
                          value: currentVol,
                          min: 0,
                          max: maxVol,
                          label: '${currentVol.round()}',
                          onChanged: (v) =>
                              setState(() => _draggingVolume = v),
                          onChangeEnd: (v) async {
                            setState(() => _draggingVolume = null);
                            try {
                              await ctrl.setVolume(v.round());
                            } on TvException catch (e) {
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(e.message)),
                              );
                            }
                          },
                        ),
                      ),
                      SizedBox(
                        width: 34,
                        child: Text(
                          '${currentVol.round()}',
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],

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
                        connected && ctrl.supports(TvCapability.volumeControl),
                    onTop: () => _dispatch(RemoteCommand.volumeUp),
                    onBottom: () => _dispatch(RemoteCommand.volumeDown),
                  ),
                  Column(
                    children: [
                      RemoteButton(
                        icon: snap.telemetry.isMuted == true
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        label: snap.telemetry.isMuted == true
                            ? 'Unmute'
                            : 'Mute',
                        tooltip: 'Mute / Unmute',
                        width: 84,
                        height: 60,
                        supported:
                            connected &&
                            ctrl.supports(TvCapability.volumeControl),
                        onTap: () => _dispatch(RemoteCommand.muteToggle),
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
                        onTap: () => _dispatch(RemoteCommand.home),
                      ),
                    ],
                  ),
                  _VerticalRocker(
                    title: 'CH',
                    topIcon: Icons.keyboard_arrow_up_rounded,
                    bottomIcon: Icons.keyboard_arrow_down_rounded,
                    enabled:
                        connected && ctrl.supports(TvCapability.channelControl),
                    onTop: () => _dispatch(RemoteCommand.channelUp),
                    onBottom: () => _dispatch(RemoteCommand.channelDown),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Precision Circular D-Pad
              Center(
                child: DpadWidget(
                  enabled:
                      connected && ctrl.supports(TvCapability.dpadNavigation),
                  onCommand: (cmd) => _dispatch(cmd),
                  onLongPressCommand: (cmd) =>
                      _dispatch(cmd, isLongPress: true),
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
                    onTap: () => _dispatch(RemoteCommand.back),
                  ),
                  RemoteButton(
                    icon: Icons.menu_rounded,
                    label: 'Menu',
                    tooltip: 'Menu',
                    width: 76,
                    height: 58,
                    supported: connected,
                    onTap: () => _dispatch(RemoteCommand.menu),
                  ),
                  RemoteButton(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    tooltip: 'TV Settings',
                    width: 76,
                    height: 58,
                    supported: connected,
                    onTap: () => _dispatch(RemoteCommand.settings),
                  ),
                  RemoteButton(
                    icon: Icons.info_outline_rounded,
                    label: 'Info',
                    tooltip: 'Information',
                    width: 76,
                    height: 58,
                    supported:
                        connected && ctrl.supports(TvCapability.infoButton),
                    onTap: () => _dispatch(RemoteCommand.info),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Additional TV Controls: TV Guide, Subtitles, 0-9 Keypad
              Row(
                children: [
                  Expanded(
                    child: RemoteButton(
                      icon: Icons.dvr_rounded,
                      label: 'TV Guide',
                      tooltip: 'Electronic Program Guide',
                      height: 54,
                      supported:
                          connected && ctrl.supports(TvCapability.tvGuide),
                      onTap: () => _dispatch(RemoteCommand.tvGuide),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: RemoteButton(
                      icon: Icons.subtitles_outlined,
                      label: 'Subtitles',
                      tooltip: 'Closed Captions / Subtitles',
                      height: 54,
                      supported:
                          connected && ctrl.supports(TvCapability.subtitles),
                      onTap: () => _dispatch(RemoteCommand.subtitles),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: RemoteButton(
                      icon: Icons.dialpad_rounded,
                      label: '123 / Colors',
                      tooltip: '0-9 Number Pad & Color Keys',
                      height: 54,
                      supported:
                          connected &&
                          (ctrl.supports(TvCapability.numericKeypad) ||
                              ctrl.supports(TvCapability.colorKeys)),
                      onTap: _openKeypadSheet,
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
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.previous),
                        ),
                        RemoteButton(
                          icon: Icons.fast_rewind_rounded,
                          tooltip: 'Rewind',
                          size: 54,
                          supported:
                              connected &&
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.rewind),
                        ),
                        RemoteButton(
                          icon: Icons.play_arrow_rounded,
                          tooltip: 'Play',
                          size: 58,
                          iconColor: AppTheme.accent,
                          supported:
                              connected &&
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.play),
                        ),
                        RemoteButton(
                          icon: Icons.pause_rounded,
                          tooltip: 'Pause',
                          size: 54,
                          supported:
                              connected &&
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.pause),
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
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.stop),
                        ),
                        RemoteButton(
                          icon: Icons.fast_forward_rounded,
                          tooltip: 'Fast Forward',
                          width: 96,
                          height: 48,
                          supported:
                              connected &&
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.fastForward),
                        ),
                        RemoteButton(
                          icon: Icons.skip_next_rounded,
                          tooltip: 'Next',
                          width: 96,
                          height: 48,
                          supported:
                              connected &&
                              ctrl.supports(TvCapability.mediaControls),
                          onTap: () => _dispatch(RemoteCommand.next),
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
