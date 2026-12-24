import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';

/// Tactile rounded remote control button with smooth press scale animation,
/// clear disabled/unsupported indicator, and optional long-press support.
class RemoteButton extends StatefulWidget {
  const RemoteButton({
    super.key,
    required this.icon,
    this.label,
    required this.onTap,
    this.onLongPress,
    this.supported = true,
    this.size = 62,
    this.width,
    this.height,
    this.borderRadius = 18,
    this.backgroundColor,
    this.iconColor,
    this.tooltip,
  });

  final IconData icon;
  final String? label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool supported;
  final double size;
  final double? width;
  final double? height;
  final double borderRadius;
  final Color? backgroundColor;
  final Color? iconColor;
  final String? tooltip;

  @override
  State<RemoteButton> createState() => _RemoteButtonState();
}

class _RemoteButtonState extends State<RemoteButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.supported && widget.onTap != null;
    final bg = widget.backgroundColor ?? AppTheme.surfaceButton;
    final fg = widget.iconColor ?? AppTheme.textPrimary;

    final button = GestureDetector(
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
      onTap: enabled ? widget.onTap : null,
      onLongPress: enabled ? widget.onLongPress : null,
      child: AnimatedScale(
        scale: _pressed ? 0.93 : 1.0,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          width: widget.width ?? widget.size,
          height: widget.height ?? widget.size,
          decoration: BoxDecoration(
            color: enabled
                ? (_pressed ? bg.withValues(alpha: 0.78) : bg)
                : AppTheme.surface.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border: Border.all(
              color: _pressed
                  ? AppTheme.accent.withValues(alpha: 0.8)
                  : (enabled
                        ? AppTheme.borderSubtle
                        : AppTheme.borderSubtle.withValues(alpha: 0.35)),
              width: 1.1,
            ),
            boxShadow: enabled && !_pressed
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
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                widget.icon,
                color: enabled ? fg : AppTheme.textMuted.withValues(alpha: 0.45),
                size: widget.label != null ? 21 : 24,
              ),
              if (widget.label != null) ...[
                const SizedBox(height: 3),
                Text(
                  widget.label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: enabled
                        ? AppTheme.textSecondary
                        : AppTheme.textMuted.withValues(alpha: 0.45),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      return Tooltip(
        message: widget.supported
            ? widget.tooltip!
            : '${widget.tooltip!} (Not supported on this TV)',
        child: button,
      );
    }
    return button;
  }
}
