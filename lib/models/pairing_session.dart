import 'tv_device.dart';

/// How a specific TV platform authorizes a mobile controller.
enum PairingMethod {
  /// User enters a PIN/hex code shown on the TV screen (Android TV v2, LG webOS PIN, Sony Bravia PIN).
  pinEntry,

  /// User selects "Allow" on an on-screen TV dialog (Samsung Tizen, LG webOS Prompt).
  tvOnScreenApproval,

  /// User enters a Pre-Shared Key configured in TV network settings (Sony Bravia PSK).
  preSharedKey,

  /// No pairing required (e.g., Roku ECP in Permissive mode).
  none,
}

enum PairingStage {
  idle,
  initiating,
  awaitingUserInput,
  awaitingTvApproval,
  verifying,
  succeeded,
  rejected,
  failed,
}

class PairingSession {
  const PairingSession({
    required this.device,
    required this.method,
    required this.stage,
    required this.instructions,
    this.pinLength = 6,
    this.isHexPin = false,
    this.errorMessage,
  });

  final TvDevice device;
  final PairingMethod method;
  final PairingStage stage;
  final String instructions;
  final int pinLength;
  final bool isHexPin;
  final String? errorMessage;

  PairingSession copyWith({
    PairingMethod? method,
    PairingStage? stage,
    String? instructions,
    int? pinLength,
    bool? isHexPin,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PairingSession(
      device: device,
      method: method ?? this.method,
      stage: stage ?? this.stage,
      instructions: instructions ?? this.instructions,
      pinLength: pinLength ?? this.pinLength,
      isHexPin: isHexPin ?? this.isHexPin,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
