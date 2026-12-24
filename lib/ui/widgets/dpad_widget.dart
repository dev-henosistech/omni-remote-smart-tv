import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';

/// Ergonomic circular D-Pad control ring with Up/Down/Left/Right and central OK.
class DpadWidget extends StatelessWidget {
  const DpadWidget({
    super.key,
    required this.onCommand,
    this.onLongPressCommand,
    this.enabled = true,
    this.diameter = 228,
  });

  final void Function(RemoteCommand command) onCommand;
  final void Function(RemoteCommand command)? onLongPressCommand;
  final bool enabled;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final centerSize = diameter * 0.38;

    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const RadialGradient(
          colors: [AppTheme.surfaceElevated, AppTheme.surface],
          radius: 0.85,
        ),
        border: Border.all(color: AppTheme.borderSubtle, width: 1.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            top: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_up_rounded,
              tooltip: 'Up',
              enabled: enabled,
              onTap: () => onCommand(RemoteCommand.dpadUp),
              onLongPress: onLongPressCommand != null
                  ? () => onLongPressCommand!(RemoteCommand.dpadUp)
                  : null,
            ),
          ),
          Positioned(
            bottom: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_down_rounded,
              tooltip: 'Down',
              enabled: enabled,
              onTap: () => onCommand(RemoteCommand.dpadDown),
              onLongPress: onLongPressCommand != null
                  ? () => onLongPressCommand!(RemoteCommand.dpadDown)
                  : null,
            ),
          ),
          Positioned(
            left: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_left_rounded,
              tooltip: 'Left',
              enabled: enabled,
              onTap: () => onCommand(RemoteCommand.dpadLeft),
              onLongPress: onLongPressCommand != null
                  ? () => onLongPressCommand!(RemoteCommand.dpadLeft)
                  : null,
            ),
          ),
          Positioned(
            right: 8,
            child: _DpadDirectionButton(
              icon: Icons.keyboard_arrow_right_rounded,
              tooltip: 'Right',
              enabled: enabled,
              onTap: () => onCommand(RemoteCommand.dpadRight),
              onLongPress: onLongPressCommand != null
                  ? () => onLongPressCommand!(RemoteCommand.dpadRight)
                  : null,
            ),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: enabled ? () => onCommand(RemoteCommand.select) : null,
              onLongPress: enabled && onLongPressCommand != null
                  ? () => onLongPressCommand!(RemoteCommand.select)
                  : null,
              child: Ink(
                width: centerSize,
                height: centerSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: enabled
                        ? [AppTheme.accent, AppTheme.accentDeep]
                        : [AppTheme.surfaceButton, AppTheme.surface],
                  ),
                  boxShadow: enabled
                      ? [
                          BoxShadow(
                            color: AppTheme.accent.withValues(alpha: 0.28),
                            blurRadius: 14,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                child: Center(
                  child: Text(
                    'OK',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: enabled
                          ? const Color(0xFF031521)
                          : AppTheme.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DpadDirectionButton extends StatelessWidget {
  const _DpadDirectionButton({
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
    this.onLongPress,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: enabled ? onTap : null,
        onLongPress: enabled ? onLongPress : null,
        radius: 34,
        child: SizedBox(
          width: 58,
          height: 58,
          child: Icon(
            icon,
            size: 34,
            color: enabled ? AppTheme.textPrimary : AppTheme.textMuted,
          ),
        ),
      ),
    );
  }
}
