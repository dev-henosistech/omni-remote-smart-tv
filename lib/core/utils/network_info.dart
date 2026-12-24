import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';

class LocalNetworkStatus {
  const LocalNetworkStatus({
    required this.isWifiConnected,
    this.wifiName,
    this.localIp,
    this.subnetMask,
    this.broadcastAddress,
  });

  final bool isWifiConnected;
  final String? wifiName;
  final String? localIp;
  final String? subnetMask;
  final String? broadcastAddress;

  String get displayLabel {
    if (!isWifiConnected && localIp == null) {
      return 'Offline (No Local Network)';
    }
    if (wifiName != null && wifiName!.isNotEmpty) {
      return wifiName!.replaceAll('"', '');
    }
    if (localIp != null) {
      return 'Local Network ($localIp)';
    }
    return 'Wi-Fi Connected';
  }
}

/// Inspects local network interfaces and Wi-Fi state without cloud dependencies.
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
    } catch (_) {
      // Fallback to NetworkInterface inspection on platforms without connectivity plugin.
    }

    String? wifiName;
    String? ip;
    String? submask;
    String? broadcast;

    try {
      wifiName = await _networkInfo.getWifiName();
      ip = await _networkInfo.getWifiIP();
      submask = await _networkInfo.getWifiSubmask();
      broadcast = await _networkInfo.getWifiBroadcast();
    } catch (_) {
      // Fallback below using dart:io NetworkInterface.
    }

    if (ip == null || ip.isEmpty) {
      ip = await findPrivateIpv4Address();
    }
    if (ip != null && ip.isNotEmpty) {
      isWifiOrLan = true;
      broadcast ??= computeBroadcast(ip, submask ?? '255.255.255.0');
    }

    return LocalNetworkStatus(
      isWifiConnected: isWifiOrLan,
      wifiName: wifiName,
      localIp: ip,
      subnetMask: submask,
      broadcastAddress: broadcast ?? '255.255.255.255',
    );
  }

  /// Finds the primary non-loopback private IPv4 address using dart:io.
  Future<String?> findPrivateIpv4Address() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (isPrivateIpv4(addr.address)) {
            return addr.address;
          }
        }
      }
      for (final iface in interfaces) {
        if (iface.addresses.isNotEmpty) {
          return iface.addresses.first.address;
        }
      }
    } catch (_) {}
    return null;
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
