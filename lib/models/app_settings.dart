/// User-configurable application preferences persisted locally.
class AppSettings {
  const AppSettings({
    this.hapticFeedback = true,
    this.autoReconnect = true,
    this.touchpadSensitivity = 1.2,
    this.discoveryTimeoutSeconds = 6,
    this.verboseLogging = true,
    this.keepScreenAwake = false,
    this.preferSecureConnections = true,
  });

  final bool hapticFeedback;
  final bool autoReconnect;
  final double touchpadSensitivity;
  final int discoveryTimeoutSeconds;
  final bool verboseLogging;
  final bool keepScreenAwake;
  final bool preferSecureConnections;

  AppSettings copyWith({
    bool? hapticFeedback,
    bool? autoReconnect,
    double? touchpadSensitivity,
    int? discoveryTimeoutSeconds,
    bool? verboseLogging,
    bool? keepScreenAwake,
    bool? preferSecureConnections,
  }) {
    return AppSettings(
      hapticFeedback: hapticFeedback ?? this.hapticFeedback,
      autoReconnect: autoReconnect ?? this.autoReconnect,
      touchpadSensitivity: touchpadSensitivity ?? this.touchpadSensitivity,
      discoveryTimeoutSeconds:
          discoveryTimeoutSeconds ?? this.discoveryTimeoutSeconds,
      verboseLogging: verboseLogging ?? this.verboseLogging,
      keepScreenAwake: keepScreenAwake ?? this.keepScreenAwake,
      preferSecureConnections:
          preferSecureConnections ?? this.preferSecureConnections,
    );
  }

  Map<String, dynamic> toJson() => {
    'hapticFeedback': hapticFeedback,
    'autoReconnect': autoReconnect,
    'touchpadSensitivity': touchpadSensitivity,
    'discoveryTimeoutSeconds': discoveryTimeoutSeconds,
    'verboseLogging': verboseLogging,
    'keepScreenAwake': keepScreenAwake,
    'preferSecureConnections': preferSecureConnections,
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
    hapticFeedback: json['hapticFeedback'] as bool? ?? true,
    autoReconnect: json['autoReconnect'] as bool? ?? true,
    touchpadSensitivity:
        (json['touchpadSensitivity'] as num?)?.toDouble() ?? 1.2,
    discoveryTimeoutSeconds: json['discoveryTimeoutSeconds'] as int? ?? 6,
    verboseLogging: json['verboseLogging'] as bool? ?? true,
    keepScreenAwake: json['keepScreenAwake'] as bool? ?? false,
    preferSecureConnections: json['preferSecureConnections'] as bool? ?? true,
  );
}
