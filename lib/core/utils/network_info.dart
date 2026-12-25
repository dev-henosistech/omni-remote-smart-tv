import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';

class LocalNetworkStatus {
  const LocalNetworkStatus({
    required this.isWifiConnected,
    this.wifiName,
    this.localIp,
    this.interfaceName,
    this.subnetMask,
    this.broadcastAddress,
  });

  final bool isWifiConnected;
  final String? wifiName;
  final String? localIp;
  final String? interfaceName;
  final String? subnetMask;
  final String? broadcastAddress;

  String? get subnetCidr {
    if (localIp == null) return null;
    final parts = localIp!.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}.0/24';
  }

  String get displayLabel {
    if (!isWifiConnected && localIp == null) {
      return 'Offline (No Local Wi-Fi)';
    }
    if (wifiName != null && wifiName!.isNotEmpty) {
      final clean = wifiName!.replaceAll('"', '');
      return localIp != null ? '$clean ($localIp)' : clean;
    }
    if (localIp != null) {
      final ifacePart = interfaceName != null ? ' [$interfaceName]' : '';
      return 'Wi-Fi LAN $localIp$ifacePart';
    }
    return 'Wi-Fi Connected';
  }
}

/// Inspects local Wi-Fi interfaces and connectivity strictly preferring
/// physical Wi-Fi interfaces (`en0` on iOS, `wlan0` on Android) and excluding
/// cellular (`pdp_ip*`, `rmnet*`) and VPN (`utun*`, `tun*`) interfaces.
class LocalNetworkInfoProvider {
  LocalNetworkInfoProvider({
    Connectivity? connectivity,
    NetworkInfo? networkInfo,
  }) : _connectivity = connectivity ?? Connectivity(),
       _networkInfo = networkInfo ?? NetworkInfo();

  final Connectivity _connectivity;
  final NetworkInfo _networkInfo;

  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _connectivity.onConnectivityChanged;

  Future<LocalNetworkStatus> getStatus() async {
    bool isWifiOrLan = false;
    try {
      final results = await _connectivity.checkConnectivity();
      isWifiOrLan =
          results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
    } catch (_) {}

    String? wifiName;
    String? ip;
    String? ifaceName;
    String? submask;
    String? broadcast;

    try {
      wifiName = await _networkInfo.getWifiName();
      ip = await _networkInfo.getWifiIP();
      submask = await _networkInfo.getWifiSubmask();
      broadcast = await _networkInfo.getWifiBroadcast();
    } catch (_) {}

    // Always inspect real OS interfaces to guarantee we pick Wi-Fi (en0/wlan0)
    // and never fall back to cellular carrier private IPs (pdp_ip0 10.x.x.x).
    final detected = await findWifiIpv4Interface();
    if (ip == null || ip.isEmpty || !isValidIpv4(ip)) {
      ip = detected?.ip;
      ifaceName = detected?.name;
    } else {
      ifaceName = detected?.name;
    }

    if (ip != null && ip.isNotEmpty) {
      isWifiOrLan = true;
      broadcast ??= computeBroadcast(ip, submask ?? '255.255.255.0');
    }

    return LocalNetworkStatus(
      isWifiConnected: isWifiOrLan,
      wifiName: wifiName,
      localIp: ip,
      interfaceName: ifaceName,
      subnetMask: submask,
      broadcastAddress: broadcast ?? '255.255.255.255',
    );
  }

  /// Finds the primary Wi-Fi / LAN IPv4 address using dart:io, explicitly
  /// prioritizing `en0`/`wlan0` and ignoring cellular & VPN tunnel interfaces.
  Future<({String name, String ip})?> findWifiIpv4Interface() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );

      final candidates = <({String name, String ip, int score})>[];
      for (final iface in interfaces) {
        final lower = iface.name.toLowerCase();
        // Skip cellular, VPN tunnels, awdl/llw Apple peer-to-peer, and bridge links
        if (lower.startsWith('pdp_ip') ||
            lower.startsWith('rmnet') ||
            lower.startsWith('ccmni') ||
            lower.startsWith('utun') ||
            lower.startsWith('tun') ||
            lower.startsWith('tap') ||
            lower.startsWith('ppp') ||
            lower.startsWith('ipsec') ||
            lower.startsWith('awdl') ||
            lower.startsWith('llw') ||
            lower.startsWith('docker') ||
            lower.startsWith('br-')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!isPrivateIpv4(ip)) continue;
          var score = 10;
          if (lower == 'en0' || lower == 'wlan0') {
            score = 100; // Primary Wi-Fi on iOS (en0) and Android (wlan0)
          } else if (lower.startsWith('en') ||
              lower.startsWith('wlan') ||
              lower.startsWith('wl') ||
              lower.startsWith('eth')) {
            score = 80;
          }
          if (ip.startsWith('192.168.')) score += 10;
          candidates.add((name: iface.name, ip: ip, score: score));
        }
      }

      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => b.score.compareTo(a.score));
      final best = candidates.first;
      return (name: best.name, ip: best.ip);
    } catch (_) {
      return null;
    }
  }

  Future<String?> findPrivateIpv4Address() async {
    final res = await findWifiIpv4Interface();
    return res?.ip;
  }

  static bool isPrivateIpv4(String ip) {
    final parts = ip.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null || p < 0 || p > 255)) {
      return false;
    }
    final a = parts[0]!;
    final b = parts[1]!;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  static bool isValidIpv4(String value) {
    final trimmed = value.trim();
    final parts = trimmed.split('.');
    if (parts.length != 4) return false;
    for (final part in parts) {
      final n = int.tryParse(part);
      if (n == null || n < 0 || n > 255) return false;
    }
    return true;
  }

  static String computeBroadcast(String ip, String mask) {
    final ipParts = ip.split('.').map(int.tryParse).toList();
    final maskParts = mask.split('.').map(int.tryParse).toList();
    if (ipParts.length != 4 ||
        maskParts.length != 4 ||
        ipParts.any((e) => e == null) ||
        maskParts.any((e) => e == null)) {
      return '255.255.255.255';
    }
    final b = List<int>.generate(
      4,
      (i) => (ipParts[i]! & maskParts[i]!) | (~maskParts[i]! & 0xFF),
    );
    return b.join('.');
  }
}
