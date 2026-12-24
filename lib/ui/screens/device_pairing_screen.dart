import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../models/pairing_session.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../../state/app_controller.dart';

/// 3. Device Pairing Screen: handles real PIN-based pairing (Android TV 6-hex,
/// LG webOS 8-digit, Sony 4-digit), TV on-screen Allow approval (Samsung/LG),
/// and Pre-Shared Key authentication (Sony Bravia).
class DevicePairingScreen extends StatefulWidget {
  const DevicePairingScreen({
    super.key,
    required this.controller,
    required this.device,
    required this.onPairingComplete,
  });

  final AppController controller;
  final TvDevice device;
  final VoidCallback onPairingComplete;

  @override
  State<DevicePairingScreen> createState() => _DevicePairingScreenState();
}

class _DevicePairingScreenState extends State<DevicePairingScreen> {
  final TextEditingController _pinController = TextEditingController();
  bool _preferPin = true;

  @override
  void initState() {
    super.initState();
    _preferPin = widget.device.platform != TvPlatform.samsungTizen;
    WidgetsBinding.instance.addPostFrameCallback((_) => _beginPairing());
  }

  Future<void> _beginPairing() async {
    _pinController.clear();
    final result = await widget.controller.startPairing(
      widget.device,
      preferPin: _preferPin,
    );
    if (!mounted) return;
    if (result.stage == PairingStage.succeeded) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Paired with ${widget.device.name}!')),
      );
      widget.onPairingComplete();
    }
  }

  Future<void> _submitCredential() async {
    final code = _pinController.text.trim();
    if (code.isEmpty) return;
    final result = await widget.controller.submitPairingCredential(code);
    if (!mounted) return;
    if (result.stage == PairingStage.succeeded) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Paired and connected to ${widget.device.name}!')),
      );
      widget.onPairingComplete();
    }
  }

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final session = widget.controller.pairingSession;
        final stage = session?.stage ?? PairingStage.initiating;
        final method = session?.method ?? PairingMethod.pinEntry;
        final supportsAltMethod =
            widget.device.platform == TvPlatform.lgWebOs ||
            widget.device.platform == TvPlatform.sonyBravia;

        return PopScope(
          onPopInvokedWithResult: (didPop, _) {
            if (didPop && stage != PairingStage.succeeded) {
              widget.controller.cancelPairing();
            }
          },
          child: Scaffold(
            appBar: AppBar(
              title: const Text('Pair Smart TV'),
            ),
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.borderSubtle),
                    ),
                    child: Column(
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: AppTheme.accent.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            stage == PairingStage.succeeded
                                ? Icons.verified_rounded
                                : (stage == PairingStage.rejected ||
                                          stage == PairingStage.failed
                                      ? Icons.gpp_bad_rounded
                                      : Icons.phonelink_lock_rounded),
                            size: 32,
                            color: stage == PairingStage.succeeded
                                ? AppTheme.success
                                : (stage == PairingStage.rejected ||
                                          stage == PairingStage.failed
                                      ? AppTheme.danger
                                      : AppTheme.accent),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          widget.device.name,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${widget.device.platform.displayName} • ${widget.device.ip}',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          session?.instructions ??
                              'Initiating secure local pairing handshake...',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.45,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (supportsAltMethod) ...[
                    const SizedBox(height: 14),
                    SegmentedButton<bool>(
                      segments: [
                        const ButtonSegment<bool>(
                          value: true,
                          label: Text('TV PIN Code'),
                          icon: Icon(Icons.pin_outlined),
                        ),
                        ButtonSegment<bool>(
                          value: false,
                          label: Text(
                            widget.device.platform == TvPlatform.sonyBravia
                                ? 'Pre-Shared Key'
                                : 'TV Allow Prompt',
                          ),
                          icon: const Icon(Icons.tv_rounded),
                        ),
                      ],
                      selected: {_preferPin},
                      onSelectionChanged: (s) {
                        setState(() => _preferPin = s.first);
                        _beginPairing();
                      },
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (stage == PairingStage.initiating ||
                      stage == PairingStage.awaitingTvApproval ||
                      stage == PairingStage.verifying) ...[
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: AppTheme.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppTheme.borderSubtle),
                      ),
                      child: Column(
                        children: [
                          const CircularProgressIndicator(
                            color: AppTheme.accent,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            stage == PairingStage.awaitingTvApproval
                                ? 'Waiting for you to accept on the TV screen...'
                                : (stage == PairingStage.verifying
                                      ? 'Verifying credential with TV...'
                                      : 'Contacting TV over local Wi-Fi...'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (stage == PairingStage.awaitingUserInput) ...[
                    TextField(
                      controller: _pinController,
                      autofocus: true,
                      textAlign: TextAlign.center,
                      textCapitalization: TextCapitalization.characters,
                      keyboardType:
                          (session?.isHexPin == true ||
                              method == PairingMethod.preSharedKey)
                          ? TextInputType.text
                          : TextInputType.number,
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 6,
                        color: AppTheme.textPrimary,
                      ),
                      decoration: InputDecoration(
                        labelText: method == PairingMethod.preSharedKey
                            ? 'Pre-Shared Key'
                            : 'TV Pairing PIN (${session?.pinLength ?? 6} chars)',
                        hintText: session?.isHexPin == true ? 'A1B2C3' : '123456',
                      ),
                      onSubmitted: (_) => _submitCredential(),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _submitCredential,
                      icon: const Icon(Icons.verified_user_rounded),
                      label: const Text('Verify & Pair TV'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        backgroundColor: AppTheme.accent,
                        foregroundColor: const Color(0xFF031521),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ],
                  if (session?.errorMessage != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppTheme.danger.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppTheme.danger.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            color: AppTheme.danger,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              session!.errorMessage!,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTheme.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (stage == PairingStage.rejected ||
                      stage == PairingStage.failed) ...[
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _beginPairing,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Retry Pairing'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(50),
                        backgroundColor: AppTheme.accent,
                        foregroundColor: const Color(0xFF031521),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceElevated.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 18,
                          color: AppTheme.accent,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Pairing credentials and client certificates are stored encrypted in your device Keystore / Keychain so you can reconnect without re-entering a PIN.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
