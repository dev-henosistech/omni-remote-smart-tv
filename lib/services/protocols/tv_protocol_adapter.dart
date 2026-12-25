import 'dart:async';

import '../../core/errors/tv_exceptions.dart';
import '../../models/connection_state.dart';
import '../../models/pairing_session.dart';
import '../../models/remote_command.dart';
import '../../models/tv_app.dart';
import '../../models/tv_capability.dart';
import '../../models/tv_device.dart';
import '../../models/tv_input_source.dart';

/// Result returned when an adapter initiates or completes a pairing step.
class PairingResult {
  const PairingResult({
    required this.completed,
    this.token,
    this.nextStage = PairingStage.awaitingUserInput,
    this.method = PairingMethod.pinEntry,
    this.instructions = '',
    this.pinLength = 6,
    this.isHexPin = false,
  });

  final bool completed;
  final String? token;
  final PairingStage nextStage;
  final PairingMethod method;
  final String instructions;
  final int pinLength;
  final bool isHexPin;
}

/// Abstract contract for every platform-specific Smart TV local control adapter.
///
/// Implementations MUST execute real local-network communication using the
/// platform's documented protocol and throw [UnsupportedFeatureException] for
/// any feature the platform does not expose.
abstract class TvProtocolAdapter {
  TvDevice get device;

  /// Explicit capabilities supported by this TV platform.
  Set<TvCapability> get capabilities;

  bool get isConnected;

  /// Stream of live TV telemetry updates (volume, power, active app, latency).
  Stream<TvLiveTelemetry> get telemetryStream;

  /// Emits when the underlying transport drops unexpectedly.
  Stream<String> get unexpectedDisconnectStream;

  /// Connects using an existing saved [authToken] when available.
  ///
  /// Throws [PairingRequiredException] if the TV requires pairing/approval.
  Future<void> connect({String? authToken, bool preferSecure = true});

  /// Begins the platform's real pairing handshake (e.g. displays PIN on TV or
  /// opens the TV's on-screen Allow prompt).
  Future<PairingResult> startPairing({bool preferPin = true});

  /// Completes pairing with a user-supplied PIN or Pre-Shared Key.
  Future<PairingResult> submitPairingCredential(String credential);

  /// Cancels any in-flight pairing socket/handshake cleanly.
  Future<void> cancelPairing();

  /// Closes active network sockets cleanly.
  Future<void> disconnect();

  /// Sends a canonical [RemoteCommand] over the TV's real local control protocol.
  Future<void> sendCommand(RemoteCommand command, {bool isLongPress = false});

  /// Sends keyboard text input through the TV's supported text/IME protocol.
  Future<void> sendText(String text, {bool submitAfter = false});

  /// Moves pointer/cursor by relative delta (dx, dy) on platforms with native pointer support.
  Future<void> sendPointerMove(double dx, double dy) {
    throw UnsupportedFeatureException(
      '${device.platform.displayName} does not support native pointer cursor movement.',
      featureName: 'Touchpad Pointer',
      platformName: device.platform.displayName,
    );
  }

  /// Sends a pointer click/tap action.
  Future<void> sendPointerClick() => sendCommand(RemoteCommand.select);

  /// Sends a two-finger scroll delta (dx, dy) where supported.
  Future<void> sendScroll(double dx, double dy) {
    throw UnsupportedFeatureException(
      '${device.platform.displayName} does not support native two-finger scrolling.',
      featureName: 'Two-Finger Scroll',
      platformName: device.platform.displayName,
    );
  }

  /// Sets absolute TV volume level (0..max) on platforms that expose direct volume control.
  Future<void> setVolume(int level) {
    throw UnsupportedFeatureException(
      '${device.platform.displayName} does not support setting an exact volume level over the local network.',
      featureName: 'Direct Volume Slider',
      platformName: device.platform.displayName,
    );
  }

  /// Fetches selectable HDMI / TV input sources where supported.
  Future<List<TvInputSource>> fetchInputSources() async =>
      const <TvInputSource>[];

  /// Switches the TV directly to a specific HDMI / input source ID.
  Future<void> selectInputSource(String inputId) {
    throw UnsupportedFeatureException(
      '${device.platform.displayName} does not expose direct input switching over the local network.',
      featureName: 'Direct HDMI / Input Picker',
      platformName: device.platform.displayName,
    );
  }

  /// Fetches installed applications from the TV where supported by the API.
  Future<List<TvApp>> fetchInstalledApps() async => const <TvApp>[];

  /// Launches a TV app by its platform-specific ID or deep link URI.
  Future<void> launchApp(String appId);

  /// Sends a lightweight local ping/probe and returns round-trip latency in ms.
  Future<int?> measureLatencyMs();

  /// Releases stream controllers and underlying resources.
  Future<void> dispose();
}
