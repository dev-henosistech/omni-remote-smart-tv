import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/remote_command.dart';
import '../../models/tv_app.dart';
import '../../models/tv_capability.dart';
import '../../state/app_controller.dart';
import '../widgets/connection_banner.dart';

/// 7. Keyboard Screen: mobile keyboard for typing text on the TV, searching
/// YouTube & TV apps, and securely entering Wi-Fi passwords where supported.
class KeyboardScreen extends StatefulWidget {
  const KeyboardScreen({
    super.key,
    required this.controller,
    required this.onOpenDiscovery,
  });

  final AppController controller;
  final VoidCallback onOpenDiscovery;

  @override
  State<KeyboardScreen> createState() => _KeyboardScreenState();
}

class _KeyboardScreenState extends State<KeyboardScreen> {
  final TextEditingController _textController = TextEditingController();
  bool _passwordMode = false;
  bool _liveTypingMode = false;
  bool _sending = false;
  String _previousLiveText = '';
  final List<String> _recentQueries = <String>[];

  Future<void> _sendText({bool submitAfter = false}) async {
    final text = _textController.text;
    if (text.isEmpty) return;
    setState(() => _sending = true);
    try {
      await widget.controller.sendText(text, submitAfter: submitAfter);
      if (!_passwordMode && !_recentQueries.contains(text)) {
        _recentQueries.insert(0, text);
        if (_recentQueries.length > 6) _recentQueries.removeLast();
      }
      _textController.clear();
      _previousLiveText = '';
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _passwordMode
                ? 'Sent protected input to TV.'
                : 'Sent "${text.length > 28 ? '${text.substring(0, 28)}...' : text}" to TV.',
          ),
        ),
      );
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _handleLiveChange(String value) async {
    if (!_liveTypingMode || !widget.controller.connection.isConnected) return;
    if (value.length > _previousLiveText.length &&
        value.startsWith(_previousLiveText)) {
      final added = value.substring(_previousLiveText.length);
      _previousLiveText = value;
      try {
        await widget.controller.sendText(added);
      } catch (_) {}
    } else if (value.length < _previousLiveText.length) {
      final diff = _previousLiveText.length - value.length;
      _previousLiveText = value;
      for (var i = 0; i < diff; i++) {
        try {
          await widget.controller.sendCommand(RemoteCommand.backspace);
        } catch (_) {}
      }
    } else {
      _previousLiveText = value;
    }
  }

  Future<void> _sendKey(RemoteCommand cmd) async {
    try {
      await widget.controller.sendCommand(cmd);
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  Future<void> _openYoutubeForSearch() async {
    final dev = widget.controller.connection.device;
    if (dev == null) return;
    final shortcuts = TvApp.platformQuickShortcuts(dev.platform);
    final yt = shortcuts.where((a) => a.name == 'YouTube').firstOrNull;
    if (yt == null) return;
    try {
      await widget.controller.launchApp(yt);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Launching YouTube — focus Search on TV, then type here.'),
        ),
      );
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final snap = widget.controller.connection;
        final connected = snap.isConnected;
        final supportsText = widget.controller.supports(TvCapability.textInput);

        return Scaffold(
          appBar: AppBar(
            title: const Text('TV Keyboard'),
            actions: [
              if (connected)
                TextButton.icon(
                  onPressed: _openYoutubeForSearch,
                  icon: const Icon(
                    Icons.play_circle_outline_rounded,
                    color: Color(0xFFFF4D4D),
                    size: 18,
                  ),
                  label: const Text('YouTube'),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: [
              ConnectionBanner(
                snapshot: snap,
                onTapSwitchDevice: widget.onOpenDiscovery,
                onDisconnect: widget.controller.disconnectDevice,
              ),
              const SizedBox(height: 16),
              if (connected && !supportsText)
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: AppTheme.warning.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppTheme.warning.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    '${snap.device!.platform.displayName} does not support direct local text injection.',
                    style: const TextStyle(color: AppTheme.textPrimary),
                  ),
                ),

              // Input box
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppTheme.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _textController,
                      enabled: connected && supportsText,
                      obscureText: _passwordMode,
                      autocorrect: !_passwordMode,
                      enableSuggestions: !_passwordMode,
                      onChanged: _handleLiveChange,
                      onSubmitted: (_) => _sendText(submitAfter: true),
                      decoration: InputDecoration(
                        labelText: _passwordMode
                            ? 'Wi-Fi Password / Secure Text'
                            : 'Type text for TV input field',
                        hintText: _passwordMode
                            ? 'Not saved in history'
                            : 'Search movies, YouTube, login email...',
                        prefixIcon: Icon(
                          _passwordMode
                              ? Icons.password_rounded
                              : Icons.keyboard_alt_outlined,
                        ),
                        suffixIcon: IconButton(
                          tooltip: 'Clear text',
                          onPressed: () {
                            _textController.clear();
                            _previousLiveText = '';
                          },
                          icon: const Icon(Icons.clear_rounded),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: (!connected || !supportsText || _sending)
                                ? null
                                : () => _sendText(submitAfter: false),
                            icon: const Icon(Icons.send_rounded, size: 18),
                            label: const Text('Send Text'),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.accent,
                              foregroundColor: const Color(0xFF031521),
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: (!connected || !supportsText || _sending)
                                ? null
                                : () => _sendText(submitAfter: true),
                            icon: const Icon(Icons.search_rounded, size: 18),
                            label: const Text('Send + Enter'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: connected
                                ? () => _sendKey(RemoteCommand.backspace)
                                : null,
                            icon: const Icon(Icons.backspace_outlined, size: 18),
                            label: const Text('Backspace'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: connected
                                ? () => _sendKey(RemoteCommand.enter)
                                : null,
                            icon: const Icon(
                              Icons.keyboard_return_rounded,
                              size: 18,
                            ),
                            label: const Text('TV Enter'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Mode switches
              Material(
                color: AppTheme.surface,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: const BorderSide(color: AppTheme.borderSubtle),
                ),
                child: Column(
                  children: [
                    SwitchListTile(
                      value: _passwordMode,
                      onChanged: (v) => setState(() => _passwordMode = v),
                      title: const Text('Password / Wi-Fi Entry Mode'),
                      subtitle: const Text(
                        'Masks characters and skips local recent history',
                      ),
                      secondary: const Icon(
                        Icons.lock_outline_rounded,
                        color: AppTheme.accent,
                      ),
                    ),
                    const Divider(height: 1, color: AppTheme.borderSubtle),
                    SwitchListTile(
                      value: _liveTypingMode,
                      onChanged: (v) {
                        setState(() {
                          _liveTypingMode = v;
                          _previousLiveText = _textController.text;
                        });
                      },
                      title: const Text('Live Keystroke Streaming'),
                      subtitle: const Text(
                        'Sends each character immediately as you type',
                      ),
                      secondary: const Icon(
                        Icons.flash_on_rounded,
                        color: AppTheme.accent,
                      ),
                    ),
                  ],
                ),
              ),

              if (_recentQueries.isNotEmpty) ...[
                const SizedBox(height: 18),
                const Text(
                  'RECENT INPUTS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _recentQueries.map((q) {
                    return ActionChip(
                      label: Text(q),
                      backgroundColor: AppTheme.surfaceElevated,
                      side: const BorderSide(color: AppTheme.borderSubtle),
                      onPressed: connected
                          ? () {
                              _textController.text = q;
                              _sendText(submitAfter: true);
                            }
                          : null,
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
