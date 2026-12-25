/// Supported Smart TV local-network control platforms.
enum TvPlatform {
  androidTv(
    displayName: 'Android TV / Google TV',
    shortName: 'Android TV',
    protocolName: 'Android TV Remote Protocol v2 (TLS)',
    defaultPort: 6466,
  ),
  samsungTizen(
    displayName: 'Samsung Smart TV (Tizen)',
    shortName: 'Samsung Tizen',
    protocolName: 'Samsung SmartView WebSocket API',
    defaultPort: 8002,
  ),
  lgWebOs(
    displayName: 'LG Smart TV (webOS)',
    shortName: 'LG webOS',
    protocolName: 'LG SSAP WebSocket + Pointer Socket',
    defaultPort: 3001,
  ),
  roku(
    displayName: 'Roku TV / Streaming Player',
    shortName: 'Roku ECP',
    protocolName: 'Roku External Control Protocol (HTTP)',
    defaultPort: 8060,
  ),
  sonyBravia(
    displayName: 'Sony Bravia',
    shortName: 'Sony Bravia',
    protocolName: 'Sony JSON-RPC & IRCC-IP SOAP',
    defaultPort: 80,
  ),
  panasonicViera(
    displayName: 'Panasonic Viera Smart TV',
    shortName: 'Panasonic Viera',
    protocolName: 'Panasonic Viera NRC SOAP (Plain & AES Encrypted)',
    defaultPort: 55000,
  ),
  vizioSmartCast(
    displayName: 'Vizio SmartCast TV',
    shortName: 'Vizio SmartCast',
    protocolName: 'Vizio SmartCast REST API (HTTPS)',
    defaultPort: 7345,
  ),
  philipsJointSpace(
    displayName: 'Philips Smart TV (JointSpace)',
    shortName: 'Philips JointSpace',
    protocolName: 'Philips JointSpace REST API',
    defaultPort: 1925,
  ),
  fireTvAdb(
    displayName: 'Fire TV / Android ADB TV',
    shortName: 'Fire TV (ADB)',
    protocolName: 'ADB over Local TCP (:5555)',
    defaultPort: 5555,
  ),
  dlnaUpnp(
    displayName: 'Universal UPnP / DLNA TV',
    shortName: 'UPnP / DLNA',
    protocolName: 'UPnP RenderingControl & AVTransport SOAP',
    defaultPort: 80,
  ),
  unknown(
    displayName: 'Unsupported / Generic Device',
    shortName: 'Generic',
    protocolName: 'None',
    defaultPort: 0,
  );

  const TvPlatform({
    required this.displayName,
    required this.shortName,
    required this.protocolName,
    required this.defaultPort,
  });

  final String displayName;
  final String shortName;
  final String protocolName;
  final int defaultPort;

  static TvPlatform fromName(String? value) {
    if (value == null) return TvPlatform.unknown;
    return TvPlatform.values.firstWhere(
      (p) => p.name == value,
      orElse: () => TvPlatform.unknown,
    );
  }
}
