import 'dart:async';
import 'dart:convert';

import 'package:xml/xml.dart';

import '../../core/constants/app_constants.dart';
import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';
import '../../core/utils/multicast_lock.dart';
import '../../core/utils/network_info.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../storage/device_storage_service.dart';
import 'mdns_discovery.dart';
import 'network_communication_service.dart';
import 'ssdp_discovery.dart';

/// Orchestrates local Wi-Fi Smart TV discovery via SSDP/UPnP, mDNS/Bonjour,
/// and direct multi-protocol fingerprinting for manual IP entry.
class DeviceDiscoveryService {
  DeviceDiscoveryService({
    required this.networkService,
    required this.storageService,
    required this.networkInfoProvider,
    required this.logger,
    MulticastLock? multicastLock,
    SsdpDiscovery? ssdpDiscovery,
    MdnsDiscovery? mdnsDiscovery,
  }) : _multicastLock = multicastLock ?? MulticastLock(),
       _ssdp =
           ssdpDiscovery ??
           SsdpDiscovery(networkService: networkService, logger: logger),
       _mdns = mdnsDiscovery ?? MdnsDiscovery(logger: logger);

  final NetworkCommunicationService networkService;
  final DeviceStorageService storageService;
  final LocalNetworkInfoProvider networkInfoProvider;
  final AppLogger logger;
  final MulticastLock _multicastLock;
  final SsdpDiscovery _ssdp;
  final MdnsDiscovery _mdns;

  /// Runs concurrent SSDP and mDNS discovery over the local Wi-Fi network,
  /// emitting deduplicated, enriched [TvDevice] records as they respond.
  Stream<List<TvDevice>> scanNetwork({
    Duration timeout = AppConstants.defaultDiscoveryTimeout,
  }) async* {
    final netStatus = await networkInfoProvider.getStatus();
    if (!netStatus.isWifiConnected && netStatus.localIp == null) {
      throw const NetworkUnavailableException(
        'No active Wi-Fi or local LAN connection detected.',
      );
    }

    logger.info(
      'Discovery',
      'Starting local network scan (${timeout.inSeconds}s) on ${netStatus.displayLabel}',
    );
    await _multicastLock.acquire();

    final discovered = <TvDevice>[];
    final controller = StreamController<List<TvDevice>>();

    Future<void> handleFound(TvDevice rawDevice) async {
      // Enrich Samsung/Roku metadata if helpful (e.g. WiFi MAC for WoL)
      final enriched = await _enrichDeviceMetadata(rawDevice);
      // Reconcile DHCP IP updates against saved devices
      final savedMatch = await storageService.updateDeviceIpIfMatched(enriched);
      final merged = savedMatch != null
          ? enriched.copyWith(
              id: savedMatch.id,
              isSaved: true,
              isPaired: savedMatch.isPaired,
              macAddress: enriched.macAddress ?? savedMatch.macAddress,
              lastConnected: savedMatch.lastConnected,
            )
          : enriched;

      final existingIndex = discovered.indexWhere(
        (d) => d.matchesPhysicalDevice(merged) || d.ip == merged.ip,
      );
      if (existingIndex >= 0) {
        final prev = discovered[existingIndex];
        // Prefer more specific platform over unknown, and keep richer fields.
        final bestPlatform = prev.platform != TvPlatform.unknown
            ? prev.platform
            : merged.platform;
        discovered[existingIndex] = prev.copyWith(
          platform: bestPlatform,
          port: bestPlatform.defaultPort,
          name: merged.name.length > prev.name.length ? merged.name : prev.name,
          macAddress: prev.macAddress ?? merged.macAddress,
          udn: prev.udn ?? merged.udn,
          modelName: prev.modelName.isNotEmpty
              ? prev.modelName
              : merged.modelName,
          isSaved: prev.isSaved || merged.isSaved,
          isPaired: prev.isPaired || merged.isPaired,
          lastSeen: DateTime.now(),
        );
      } else {
        discovered.add(merged);
      }
      if (!controller.isClosed) {
        controller.add(List<TvDevice>.unmodifiable(discovered));
      }
    }

    final ssdpSub = _ssdp
        .discover(timeout: timeout)
        .listen((d) => unawaited(handleFound(d)));
    final mdnsSub = _mdns
        .discover(timeout: timeout)
        .listen((d) => unawaited(handleFound(d)));

    Future<void> waitBoth() async {
      try {
        await Future.wait([ssdpSub.asFuture<void>(), mdnsSub.asFuture<void>()]);
      } finally {
        await ssdpSub.cancel();
        await mdnsSub.cancel();
        await _multicastLock.release();
        logger.info(
          'Discovery',
          'Scan complete. Found ${discovered.length} device(s).',
        );
        if (!controller.isClosed) {
          controller.add(List<TvDevice>.unmodifiable(discovered));
          await controller.close();
        }
      }
    }

    unawaited(waitBoth());
    yield* controller.stream;
  }

  /// Probes a manually entered IP address against real documented TV control
  /// endpoints. Never assumes an IP is a valid TV unless a real protocol responds.
  Future<TvDevice> probeManualIp(
    String rawIp, {
    TvPlatform? platformHint,
  }) async {
    final ip = rawIp.trim();
    if (!LocalNetworkInfoProvider.isValidIpv4(ip)) {
      throw TvException(
        'Invalid IPv4 address: "$rawIp". Example: 192.168.1.42',
        code: 'INVALID_IP',
      );
    }

    logger.info(
      'Discovery',
      'Probing manual IP $ip (hint: ${platformHint?.shortName ?? 'auto'})',
    );

    if (platformHint != null && platformHint != TvPlatform.unknown) {
      final hinted = await _probeSinglePlatform(ip, platformHint);
      if (hinted != null) return hinted;
      throw TvConnectionException(
        'No ${platformHint.displayName} control service responded at $ip.',
        recoveryHint:
            'Confirm the TV is powered on, network control is enabled in TV settings, and the IP matches.',
      );
    }

    // Probe all supported platforms concurrently on the target IP.
    final results = await Future.wait<TvDevice?>([
      _probeRoku(ip),
      _probeSamsung(ip),
      _probeLg(ip),
      _probeAndroidTv(ip),
      _probeSonyBravia(ip),
    ]);

    for (final found in results) {
      if (found != null) {
        logger.info(
          'Discovery',
          'Manual probe identified ${found.platform.displayName} at $ip (${found.name})',
        );
        return found;
      }
    }

    throw TvConnectionException(
      'No supported Smart TV responded at $ip.',
      recoveryHint:
          'Verify the TV IP address, ensure both devices are on the same Wi-Fi network, and check that IP/Network remote control is enabled on the TV.',
    );
  }

  Future<TvDevice?> _probeSinglePlatform(String ip, TvPlatform platform) {
    switch (platform) {
      case TvPlatform.roku:
        return _probeRoku(ip);
      case TvPlatform.samsungTizen:
        return _probeSamsung(ip);
      case TvPlatform.lgWebOs:
        return _probeLg(ip);
      case TvPlatform.androidTv:
        return _probeAndroidTv(ip);
      case TvPlatform.sonyBravia:
        return _probeSonyBravia(ip);
      case TvPlatform.unknown:
        return Future<TvDevice?>.value(null);
    }
  }

  Future<TvDevice?> _probeRoku(String ip) async {
    try {
      final resp = await networkService.httpGet(
        Uri.http('$ip:${AppConstants.rokuEcpPort}', '/query/device-info'),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode != 200 || !resp.body.contains('<device-info>')) {
        return null;
      }
      final doc = XmlDocument.parse(resp.body);
      String tag(String name) =>
          doc.findAllElements(name).firstOrNull?.innerText.trim() ?? '';
      final name = tag('user-device-name').isNotEmpty
          ? tag('user-device-name')
          : (tag('friendly-device-name').isNotEmpty
                ? tag('friendly-device-name')
                : 'Roku TV ($ip)');
      final serial = tag('serial-number');
      final mac = tag('wifi-mac').isNotEmpty
          ? tag('wifi-mac')
          : tag('ethernet-mac');
      return TvDevice(
        id: serial.isNotEmpty ? 'roku_$serial' : 'roku_$ip',
        name: name,
        ip: ip,
        port: AppConstants.rokuEcpPort,
        platform: TvPlatform.roku,
        manufacturer: tag('vendor-name').isNotEmpty
            ? tag('vendor-name')
            : 'Roku',
        modelName: tag('model-name'),
        deviceType: tag('is-tv') == 'true' ? 'Roku Smart TV' : 'Roku Player',
        macAddress: mac.isNotEmpty ? mac : null,
        osVersion: tag('software-version'),
        discoverySource: DiscoverySource.manual,
        lastSeen: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<TvDevice?> _probeSamsung(String ip) async {
    try {
      final resp = await networkService.httpGet(
        Uri.http('$ip:${AppConstants.samsungWsPort}', '/api/v2/'),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final dev = json['device'] as Map<String, dynamic>?;
      if (dev == null) return null;
      final tokenSupport =
          (dev['TokenAuthSupport']?.toString().toLowerCase() ?? '') == 'true';
      return TvDevice(
        id: (json['id'] as String?) ?? (dev['id'] as String?) ?? 'samsung_$ip',
        name: (dev['name'] as String?) ?? (json['name'] as String?) ?? 'Samsung TV',
        ip: ip,
        port: tokenSupport
            ? AppConstants.samsungWssPort
            : AppConstants.samsungWsPort,
        platform: TvPlatform.samsungTizen,
        manufacturer: 'Samsung Electronics',
        modelName: (dev['modelName'] as String?) ?? '',
        deviceType: 'Samsung Smart TV',
        macAddress: dev['wifiMac'] as String?,
        osVersion: dev['OS'] as String?,
        discoverySource: DiscoverySource.manual,
        lastSeen: DateTime.now(),
        extraMetadata: {'tokenAuthSupport': tokenSupport.toString()},
      );
    } catch (_) {
      return null;
    }
  }

  Future<TvDevice?> _probeLg(String ip) async {
    final wssLatency = await networkService.probeTcpPort(
      ip,
      AppConstants.lgWssPort,
      timeout: const Duration(milliseconds: 1400),
    );
    final wsLatency = wssLatency == null
        ? await networkService.probeTcpPort(
            ip,
            AppConstants.lgWsPort,
            timeout: const Duration(milliseconds: 1400),
          )
        : null;
    if (wssLatency == null && wsLatency == null) return null;

    return TvDevice(
      id: 'lg_$ip',
      name: 'LG webOS TV ($ip)',
      ip: ip,
      port: wssLatency != null ? AppConstants.lgWssPort : AppConstants.lgWsPort,
      platform: TvPlatform.lgWebOs,
      manufacturer: 'LG Electronics',
      deviceType: 'LG webOS Smart TV',
      discoverySource: DiscoverySource.manual,
      lastSeen: DateTime.now(),
    );
  }

  Future<TvDevice?> _probeAndroidTv(String ip) async {
    final latency = await networkService.probeTcpPort(
      ip,
      AppConstants.androidTvRemotePort,
      timeout: const Duration(milliseconds: 1400),
    );
    if (latency == null) return null;
    return TvDevice(
      id: 'androidtv_$ip',
      name: 'Android TV ($ip)',
      ip: ip,
      port: AppConstants.androidTvRemotePort,
      platform: TvPlatform.androidTv,
      manufacturer: 'Google / Android TV',
      deviceType: 'Android TV / Google TV',
      discoverySource: DiscoverySource.manual,
      lastSeen: DateTime.now(),
    );
  }

  Future<TvDevice?> _probeSonyBravia(String ip) async {
    try {
      final resp = await networkService.httpPost(
        Uri.http(ip, '/sony/system'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'method': 'getInterfaceInformation',
          'id': 1,
          'params': <dynamic>[],
          'version': '1.0',
        }),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final resultList = json['result'] as List<dynamic>?;
      if (resultList == null || resultList.isEmpty) return null;
      final info = resultList.first as Map<String, dynamic>;
      final model = info['modelName'] as String? ?? 'Bravia';
      return TvDevice(
        id: 'sony_${info['serverName'] ?? ip}',
        name: 'Sony $model',
        ip: ip,
        port: AppConstants.sonyBraviaPort,
        platform: TvPlatform.sonyBravia,
        manufacturer: 'Sony',
        modelName: model,
        deviceType: 'Sony Bravia TV',
        discoverySource: DiscoverySource.manual,
        lastSeen: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<TvDevice> _enrichDeviceMetadata(TvDevice device) async {
    if (device.platform == TvPlatform.roku && device.macAddress == null) {
      final probed = await _probeRoku(device.ip);
      if (probed != null) {
        return probed.copyWith(
          discoverySource: device.discoverySource,
          udn: device.udn,
        );
      }
    } else if (device.platform == TvPlatform.samsungTizen &&
        device.macAddress == null) {
      final probed = await _probeSamsung(device.ip);
      if (probed != null) {
        return probed.copyWith(
          discoverySource: device.discoverySource,
          udn: device.udn,
        );
      }
    }
    return device;
  }
}
