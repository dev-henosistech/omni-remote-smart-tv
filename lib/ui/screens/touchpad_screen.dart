import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';
import '../../models/tv_capability.dart';
import '../../state/app_controller.dart';
import '../widgets/connection_banner.dart';
import '../widgets/remote_button.dart';

enum _TouchpadMode { swipe, pointer }

/// 6. Touchpad Screen: swipe navigation (Up/Down/Left/Right), tap to select,
/// native pointer cursor (LG webOS), two-finger scroll, and long-press actions.
class TouchpadScreen extends StatefulWidget {
  const TouchpadScreen({
    super.key,
    required this.controller,
    required this.onOpenDiscovery,
  });

  final AppController controller;
  final VoidCallback onOpenDiscovery;

  @override
  State<TouchpadScreen> createState() => _TouchpadScreenState();
}

class _TouchpadScreenState extends State<TouchpadScreen> {
  _TouchpadMode _mode = _TouchpadMode.swipe;
  String _gestureFeedback = 'Swipe to navigate • Tap to select • 2 fingers to scroll';
  Offset _swipeAccum = Offset.zero;
  int _activePointers = 0;
  DateTime _lastPointerMove = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastScrollSent = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _send(RemoteCommand command, {bool isLongPress = false}) async {
    try {
      await widget.controller.sendCommand(command, isLongPress: isLongPress);
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  void _setFeedback(String text) {
    setState(() => _gestureFeedback = text);
  }

  Future<void> _handleScaleUpdate(ScaleUpdateDetails details) async {
    if (!widget.controller.connection.isConnected) return;
    final delta = details.focalPointDelta;

    // Two-finger scroll gesture
    if (_activePointers >= 2 || details.pointerCount >= 2) {
      final now = DateTime.now();
      if (now.difference(_lastScrollSent).inMilliseconds < 90) return;
      if (delta.distance < 3.5) return;
      _lastScrollSent = now;
      _setFeedback(
        delta.dy < 0 ? 'Two-finger scroll down' : 'Two-finger scroll up',
      );
      try {
        await widget.controller.sendScroll(delta.dx * 2, delta.dy * 2);
      } catch (_) {}
      return;
    }

    // Native Pointer Mode (LG webOS pointer socket)
    if (_mode == _TouchpadMode.pointer &&
        widget.controller.supports(TvCapability.touchpadPointer)) {
      final now = DateTime.now();
      if (now.difference(_lastPointerMove).inMilliseconds < 24) return;
      if (delta.distance < 0.8) return;
      _lastPointerMove = now;
      try {
        await widget.controller.sendPointerMove(delta.dx * 1.8, delta.dy * 1.8);
      } catch (_) {}
      return;
    }

    // Universal 1-finger swipe navigation -> D-Pad Up/Down/Left/Right
    _swipeAccum += delta;
    const threshold = 42.0;
    if (_swipeAccum.dx.abs() >= threshold || _swipeAccum.dy.abs() >= threshold) {
      if (_swipeAccum.dx.abs() > _swipeAccum.dy.abs()) {
        final cmd = _swipeAccum.dx > 0
            ? RemoteCommand.dpadRight
            : RemoteCommand.dpadLeft;
        _setFeedback(cmd == RemoteCommand.dpadRight ? 'Swipe Right' : 'Swipe Left');
        _swipeAccum = Offset.zero;
        await _send(cmd);
      } else {
        final cmd = _swipeAccum.dy > 0
            ? RemoteCommand.dpadDown
            : RemoteCommand.dpadUp;
        _setFeedback(cmd == RemoteCommand.dpadDown ? 'Swipe Down' : 'Swipe Up');
        _swipeAccum = Offset.zero;
        await _send(cmd);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final snap = widget.controller.connection;
        final connected = snap.isConnected;
        final hasNativePointer =
            widget.controller.supports(TvCapability.touchpadPointer);
        final effectiveMode =
            (_mode == _TouchpadMode.pointer && !hasNativePointer)
            ? _TouchpadMode.swipe
            : _mode;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Touchpad'),
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              children: [
                ConnectionBanner(
                  snapshot: snap,
                  onTapSwitchDevice: widget.onOpenDiscovery,
                  onDisconnect: widget.controller.disconnectDevice,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<_TouchpadMode>(
                        segments: [
                          const ButtonSegment(
                            value: _TouchpadMode.swipe,
                            label: Text('Swipe D-Pad'),
                            icon: Icon(Icons.swipe_rounded, size: 17),
                          ),
                          ButtonSegment(
                            value: _TouchpadMode.pointer,
                            enabled: hasNativePointer,
                            label: const Text('Cursor'),
                            icon: const Icon(Icons.mouse_outlined, size: 17),
                          ),
                        ],
                        selected: {effectiveMode},
                        onSelectionChanged: (s) =>
                            setState(() => _mode = s.first),
                      ),
                    ),
                  ],
                ),
                if (!hasNativePointer && connected) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Native cursor pointer is supported on LG webOS; using directional Swipe mode for ${snap.device!.platform.shortName}.',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Expanded(
                  child: Listener(
                    onPointerDown: (_) => _activePointers++,
                    onPointerUp: (_) =>
                        _activePointers = (_activePointers - 1).clamp(0, 10),
                    onPointerCancel: (_) =>
                        _activePointers = (_activePointers - 1).clamp(0, 10),
                    child: GestureDetector(
                      onTap: connected
                          ? () async {
                              _setFeedback('Tap -> Select / Click');
                              try {
                                if (effectiveMode == _TouchpadMode.pointer) {
                                  await widget.controller.sendPointerClick();
                                } else {
                                  await _send(RemoteCommand.select);
                                }
                              } catch (_) {}
                            }
                          : null,
                      onLongPress: connected
                          ? () async {
                              _setFeedback('Long Press -> Context / Menu');
                              await _send(
                                RemoteCommand.select,
                                isLongPress: true,
                              );
                            }
                          : null,
                      onScaleStart: (_) => _swipeAccum = Offset.zero,
                      onScaleUpdate: _handleScaleUpdate,
                      onScaleEnd: (_) => _swipeAccum = Offset.zero,
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [AppTheme.surfaceElevated, AppTheme.surface],
                          ),
                          borderRadius: BorderRadius.circular(28),
                          border: Border.all(
                            color: connected
                                ? AppTheme.accent.withValues(alpha: 0.35)
                                : AppTheme.borderSubtle,
                            width: 1.4,
                          ),
                        ),
                        child: Stack(
                          children: [
                            Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    effectiveMode == _TouchpadMode.pointer
                                        ? Icons.near_me_rounded
                                        : Icons.touch_app_rounded,
                                    size: 46,
                                    color: connected
                                        ? AppTheme.accent.withValues(alpha: 0.45)
                                        : AppTheme.textMuted.withValues(
                                            alpha: 0.35,
                                          ),
                                  ),
                                  const SizedBox(height: 12),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 24,
                                    ),
                                    child: Text(
                                      connected
                                          ? _gestureFeedback
                                          : 'Connect a Smart TV to use Touchpad gestures',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Positioned(
                              bottom: 14,
                              left: 0,
                              right: 0,
                              child: Text(
                                '1-finger swipe • Tap to OK • 2-finger scroll • Long press for options',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppTheme.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    RemoteButton(
                      icon: Icons.arrow_back_rounded,
                      label: 'Back',
                      width: 78,
                      height: 56,
                      supported: connected,
                      onTap: () => _send(RemoteCommand.back),
                    ),
                    RemoteButton(
                      icon: Icons.home_rounded,
                      label: 'Home',
                      width: 78,
                      height: 56,
                      iconColor: AppTheme.accent,
                      supported: connected,
                      onTap: () => _send(RemoteCommand.home),
                    ),
                    RemoteButton(
                      icon: Icons.menu_rounded,
                      label: 'Menu',
                      width: 78,
                      height: 56,
                      supported: connected,
                      onTap: () => _send(RemoteCommand.menu),
                    ),
                    RemoteButton(
                      icon: Icons.play_arrow_rounded,
                      label: 'Play',
                      width: 78,
                      height: 56,
                      supported:
                          connected &&
                          widget.controller.supports(TvCapability.mediaControls),
                      onTap: () => _send(RemoteCommand.playPause),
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
}
