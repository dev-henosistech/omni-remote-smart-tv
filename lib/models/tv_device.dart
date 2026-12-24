import 'tv_platform.dart';

/// How a TV device was discovered on the local network.
enum DiscoverySource {
  ssdp('SSDP / UPnP'),
  mdns('mDNS / Bonjour'),
  manual('Manual IP'),
  saved('Saved Device');

  const DiscoverySource(this.label);

  final String label;

  static DiscoverySource fromName(String? value) {
    return DiscoverySource.values.firstWhere(
      (s) => s.name == value,
      orElse: () => DiscoverySource.manual,
    );
  }
}

/// Represents a Smart TV discovered on the local Wi-Fi network or saved locally.
class TvDevice {
  const TvDevice({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.platform,
    required this.manufacturer,
    this.modelName = '',
    this.deviceType = 'Smart TV',
    this.macAddress,
    this.udn,
    this.osVersion,
    this.discoverySource = DiscoverySource.ssdp,
    this.isSaved = false,
    this.isPaired = false,
    this.lastSeen,
    this.lastConnected,
    this.extraMetadata = const <String, String>{},
  });

  /// Stable identifier (UDN / serial / platform+MAC / fallback platform+ip).
  final String id;
  final String name;
  final String ip;
  final int port;
  final TvPlatform platform;
  final String manufacturer;
  final String modelName;
  final String deviceType;
  final String? macAddress;
  final String? udn;
  final String? osVersion;
  final DiscoverySource discoverySource;
  final bool isSaved;
  final bool isPaired;
  final DateTime? lastSeen;
  final DateTime? lastConnected;
  final Map<String, String> extraMetadata;

  bool get isSupported => platform != TvPlatform.unknown;

  bool get hasValidMac =>
      macAddress != null &&
      RegExp(
        r'^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})$',
      ).hasMatch(macAddress!.trim());

  TvDevice copyWith({
    String? id,
    String? name,
    String? ip,
    int? port,
    TvPlatform? platform,
    String? manufacturer,
    String? modelName,
    String? deviceType,
    String? macAddress,
    String? udn,
    String? osVersion,
    DiscoverySource? discoverySource,
    bool? isSaved,
    bool? isPaired,
    DateTime? lastSeen,
    DateTime? lastConnected,
    Map<String, String>? extraMetadata,
  }) {
    return TvDevice(
      id: id ?? this.id,
      name: name ?? this.name,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      platform: platform ?? this.platform,
      manufacturer: manufacturer ?? this.manufacturer,
      modelName: modelName ?? this.modelName,
      deviceType: deviceType ?? this.deviceType,
      macAddress: macAddress ?? this.macAddress,
      udn: udn ?? this.udn,
      osVersion: osVersion ?? this.osVersion,
      discoverySource: discoverySource ?? this.discoverySource,
      isSaved: isSaved ?? this.isSaved,
      isPaired: isPaired ?? this.isPaired,
      lastSeen: lastSeen ?? this.lastSeen,
      lastConnected: lastConnected ?? this.lastConnected,
      extraMetadata: extraMetadata ?? this.extraMetadata,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'ip': ip,
    'port': port,
    'platform': platform.name,
    'manufacturer': manufacturer,
    'modelName': modelName,
    'deviceType': deviceType,
    'macAddress': macAddress,
    'udn': udn,
    'osVersion': osVersion,
    'discoverySource': discoverySource.name,
    'isSaved': isSaved,
    'isPaired': isPaired,
    'lastSeen': lastSeen?.toIso8601String(),
    'lastConnected': lastConnected?.toIso8601String(),
    'extraMetadata': extraMetadata,
  };

  factory TvDevice.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['extraMetadata'];
    final meta = <String, String>{};
    if (rawMeta is Map) {
      rawMeta.forEach((k, v) {
        if (k != null && v != null) meta[k.toString()] = v.toString();
      });
    }
    return TvDevice(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Smart TV',
      ip: json['ip'] as String? ?? '',
      port: json['port'] as int? ?? 0,
      platform: TvPlatform.fromName(json['platform'] as String?),
      manufacturer: json['manufacturer'] as String? ?? 'Unknown',
      modelName: json['modelName'] as String? ?? '',
      deviceType: json['deviceType'] as String? ?? 'Smart TV',
      macAddress: json['macAddress'] as String?,
      udn: json['udn'] as String?,
      osVersion: json['osVersion'] as String?,
      discoverySource: DiscoverySource.fromName(
        json['discoverySource'] as String?,
      ),
      isSaved: json['isSaved'] as bool? ?? false,
      isPaired: json['isPaired'] as bool? ?? false,
      lastSeen: json['lastSeen'] != null
          ? DateTime.tryParse(json['lastSeen'] as String)
          : null,
      lastConnected: json['lastConnected'] != null
          ? DateTime.tryParse(json['lastConnected'] as String)
          : null,
      extraMetadata: meta,
    );
  }

  /// Checks whether another discovered record refers to the same physical TV
  /// even if DHCP assigned a new IP address.
  bool matchesPhysicalDevice(TvDevice other) {
    if (udn != null && udn!.isNotEmpty && udn == other.udn) return true;
    if (macAddress != null &&
        macAddress!.isNotEmpty &&
        other.macAddress != null &&
        macAddress!.toLowerCase() == other.macAddress!.toLowerCase()) {
      return true;
    }
    if (id == other.id) return true;
    if (ip == other.ip && platform == other.platform) return true;
    return false;
  }
}
