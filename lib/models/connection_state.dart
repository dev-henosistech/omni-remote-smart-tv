import 'tv_device.dart';

enum TvConnectionStatus {
  disconnected('Disconnected'),
  connecting('Connecting'),
  pairingRequired('Pairing Required'),
  pairingInProgress('Pairing'),
  connected('Connected'),
  reconnecting('Reconnecting'),
  error('Connection Error');

  const TvConnectionStatus(this.label);

  final String label;
}

/// Live telemetry reported by the TV protocol adapter (when supported).
class TvLiveTelemetry {
  const TvLiveTelemetry({
    this.isPoweredOn,
    this.volumeLevel,
    this.maxVolume,
    this.isMuted,
    this.activeAppName,
    this.latencyMs,
    this.lastUpdated,
  });

  final bool? isPoweredOn;
  final int? volumeLevel;
  final int? maxVolume;
  final bool? isMuted;
  final String? activeAppName;
  final int? latencyMs;
  final DateTime? lastUpdated;

  TvLiveTelemetry copyWith({
    bool? isPoweredOn,
    int? volumeLevel,
    int? maxVolume,
    bool? isMuted,
    String? activeAppName,
    int? latencyMs,
    DateTime? lastUpdated,
  }) {
    return TvLiveTelemetry(
      isPoweredOn: isPoweredOn ?? this.isPoweredOn,
      volumeLevel: volumeLevel ?? this.volumeLevel,
      maxVolume: maxVolume ?? this.maxVolume,
      isMuted: isMuted ?? this.isMuted,
      activeAppName: activeAppName ?? this.activeAppName,
      latencyMs: latencyMs ?? this.latencyMs,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }
}

/// Immutable snapshot of the active TV connection state.
class TvConnectionSnapshot {
  const TvConnectionSnapshot({
    this.status = TvConnectionStatus.disconnected,
    this.device,
    this.errorMessage,
    this.recoveryHint,
    this.telemetry = const TvLiveTelemetry(),
  });

  final TvConnectionStatus status;
  final TvDevice? device;
  final String? errorMessage;
  final String? recoveryHint;
  final TvLiveTelemetry telemetry;

  bool get isConnected =>
      status == TvConnectionStatus.connected && device != null;

  TvConnectionSnapshot copyWith({
    TvConnectionStatus? status,
    TvDevice? device,
    bool clearDevice = false,
    String? errorMessage,
    bool clearError = false,
    String? recoveryHint,
    TvLiveTelemetry? telemetry,
  }) {
    return TvConnectionSnapshot(
      status: status ?? this.status,
      device: clearDevice ? null : (device ?? this.device),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      recoveryHint: clearError ? null : (recoveryHint ?? this.recoveryHint),
      telemetry: telemetry ?? this.telemetry,
    );
  }
}
