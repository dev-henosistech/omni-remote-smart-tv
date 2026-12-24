/// Base exception for all Smart TV remote operations.
class TvException implements Exception {
  const TvException(
    this.message, {
    this.code = 'TV_ERROR',
    this.cause,
    this.recoveryHint,
  });

  final String message;
  final String code;
  final Object? cause;
  final String? recoveryHint;

  @override
  String toString() => 'TvException($code): $message';
}

/// Thrown when the local Wi-Fi network is unavailable or disconnected.
class NetworkUnavailableException extends TvException {
  const NetworkUnavailableException([
    super.message = 'Wi-Fi network is not connected.',
  ]) : super(
         code: 'NETWORK_UNAVAILABLE',
         recoveryHint:
             'Connect your phone and Smart TV to the same local Wi-Fi network.',
       );
}

/// Thrown when a TV cannot be reached or a socket/HTTP connection times out.
class TvConnectionException extends TvException {
  const TvConnectionException(
    super.message, {
    super.cause,
    super.recoveryHint =
        'Verify the TV is powered on, on the same Wi-Fi network, and its IP address has not changed.',
  }) : super(code: 'CONNECTION_FAILED');
}

/// Thrown when a TV requires pairing or authorization before accepting commands.
class PairingRequiredException extends TvException {
  const PairingRequiredException(
    super.message, {
    this.requiresPin = false,
    this.requiresPreSharedKey = false,
    super.recoveryHint,
  }) : super(code: 'PAIRING_REQUIRED');

  final bool requiresPin;
  final bool requiresPreSharedKey;
}

/// Thrown when the user rejects pairing on the TV or provides an invalid PIN/token.
class PairingRejectedException extends TvException {
  const PairingRejectedException(
    super.message, {
    super.cause,
    super.recoveryHint =
        'Retry pairing and confirm the PIN or on-screen Allow prompt on your TV.',
  }) : super(code: 'PAIRING_REJECTED');
}

/// Thrown when an operation is not supported by the connected TV platform.
class UnsupportedFeatureException extends TvException {
  const UnsupportedFeatureException(
    super.message, {
    required this.featureName,
    required this.platformName,
  }) : super(
         code: 'UNSUPPORTED_FEATURE',
         recoveryHint:
             '$platformName does not expose "$featureName" over its local network protocol.',
       );

  final String featureName;
  final String platformName;
}

/// Thrown when a command fails to execute on a connected TV.
class CommandExecutionException extends TvException {
  const CommandExecutionException(
    super.message, {
    super.cause,
    super.recoveryHint,
  }) : super(code: 'COMMAND_FAILED');
}
