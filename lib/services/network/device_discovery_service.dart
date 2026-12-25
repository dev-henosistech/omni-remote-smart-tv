import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import '../../core/constants/app_constants.dart';
import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';
import '../../core/utils/multicast_lock.dart';
import '../../core/utils/network_info.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../storage/device_storage_service.dart';
import 'ios_bonjour_discovery.dart';
import 'mdns_discovery.dart';
import 'network_communication_service.dart';
import 'ssdp_discovery.dart';

/// Orchestrates local Wi-Fi Smart TV discovery via native iOS Bonjour,
/// SSDP/UPnP, mDNS/Bonjour, automatic LAN subnet fallback, and manual IP probing.
class DeviceDiscoveryService {
  DeviceDiscoveryService({
    required this.networkService,
    required this.storageService,
    required this.networkInfoProvider,
    required this.logger,
    MulticastLock? multicastLock,
    SsdpDiscovery? ssdpDiscovery,
    MdnsDiscovery? mdnsDiscovery,
    IosBonjourDiscovery? iosBonjourDiscovery,
  }) : _multicastLock = multicastLock ?? MulticastLock(),
       _ssdp =
           ssdpDiscovery ??
           SsdpDiscovery(networkService: networkService, logger: logger),
       _mdns = mdnsDiscovery ?? MdnsDiscovery(logger: logger),
       _iosBonjour =
           iosBonjourDiscovery ?? IosBonjourDiscovery(logger: logger);

  final NetworkCommunicationService networkService;
  final DeviceStorageService storageService;
  final LocalNetworkInfoProvider networkInfoProvider;
  final AppLogger logger;
  final MulticastLock _multicastLock;
  final SsdpDiscovery _ssdp;
  final MdnsDiscovery _mdns;
  final IosBonjourDiscovery _iosBonjour;

  /// Runs concurrent native iOS Bonjour, SSDP, and mDNS discovery over the local
  /// Wi-Fi network, emitting deduplicated, name-enriched [TvDevice] records.
  ///
  /// On iOS (where free Apple IDs cannot send raw SSDP multicast packets that
  /// Panasonic Viera, Roku, and Sony rely on), this ALSO runs the unicast `/24`
  /// LAN sweep concurrently so Panasonic and other SSDP-only TVs are discovered
  /// automatically in a single Scan tap.
  Stream<List<TvDevice>> scanNetwork({
    Duration timeout = AppConstants.defaultDiscoveryTimeout,
    void Function(double progress)? onProgress,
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
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
    };

    Future<void> handleFound(TvDevice rawDevice) async {
      if (cancelled) return;
      final enriched = await _enrichDeviceMetadata(rawDevice);
      if (cancelled) return;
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
        final bestPlatform = prev.platform != TvPlatform.unknown
            ? prev.platform
            : merged.platform;
        final bestName = _chooseBetterTvName(prev.name, merged.name);
        discovered[existingIndex] = prev.copyWith(
          platform: bestPlatform,
          port: bestPlatform.defaultPort,
          name: bestName,
          manufacturer: prev.manufacturer != 'Unknown'
              ? prev.manufacturer
              : merged.manufacturer,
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
    final bonjourSub = _iosBonjour
        .discover(timeout: timeout)
        .listen((d) => unawaited(handleFound(d)));

    Future<void>? iosLanSweep;
    if (Platform.isIOS && netStatus.localIp != null) {
      logger.info(
        'Discovery',
        'Running parallel unicast LAN sweep on ${netStatus.subnetCidr} for SSDP-only TVs (Panasonic, Roku, Sony, LG, Samsung)...',
      );
      iosLanSweep = () async {
        final seenLanIps = <String>{};
        try {
          await for (final step in deepScanSubnet()) {
            if (cancelled) break;
            onProgress?.call(step.progress);
            for (final d in step.devices) {
              if (seenLanIps.add(d.ip)) {
                await handleFound(d);
              }
            }
          }
        } catch (e) {
          logger.warn('Discovery', 'Parallel iOS LAN sweep ended with error', e);
        }
      }();
    }

    Future<void> waitAll() async {
      try {
        await Future.wait([
          ssdpSub.asFuture<void>(),
          mdnsSub.asFuture<void>(),
          bonjourSub.asFuture<void>(),
          ?iosLanSweep,
        ]);
      } finally {
        await ssdpSub.cancel();
        await mdnsSub.cancel();
        await bonjourSub.cancel();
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

    unawaited(waitAll());
    yield* controller.stream;
  }

  static String _chooseBetterTvName(String a, String b) {
    final aGeneric = _isGenericName(a);
    final bGeneric = _isGenericName(b);
    if (aGeneric && !bGeneric) return b;
    if (!aGeneric && bGeneric) return a;
    return b.length > a.length ? b : a;
  }

  static bool _isGenericName(String name) {
    final lower = name.toLowerCase();
    return lower.isEmpty ||
        lower.startsWith('android tv (') ||
        lower.startsWith('lg webos tv (') ||
        lower.startsWith('panasonic viera (') ||
        lower.startsWith('vizio smartcast (') ||
        lower.startsWith('fire tv / adb tv (') ||
        lower.startsWith('smart tv (');
  }

  /// Deep active LAN `/24` subnet scan for routers that block SSDP/mDNS multicast.
  ///
  /// Concurrently probes `.1`–`.254` on the device's active Wi-Fi subnet against
  /// real documented TV ports (`6466`, `8008`, `8001`, `8002`, `3001`, `3000`,
  /// `8060`, `55000`, `55001`, `7345`, `1925`, `5555`, `80`) and verifies every
  /// responding host.
  Stream<({List<TvDevice> devices, double progress})> deepScanSubnet() async* {
    final netStatus = await networkInfoProvider.getStatus();
    final localIp = netStatus.localIp;
    if (localIp == null || !LocalNetworkInfoProvider.isValidIpv4(localIp)) {
      throw const NetworkUnavailableException(
        'Cannot run Deep LAN Scan without a local Wi-Fi IPv4 address.',
      );
    }

    final parts = localIp.split('.');
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final selfHost = int.tryParse(parts[3]) ?? -1;

    logger.info('Discovery', 'Starting Deep LAN Scan on $prefix.1-254');

    final found = <TvDevice>[];
    final controller =
        StreamController<({List<TvDevice> devices, double progress})>();
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
    };

    Future<void> run() async {
      const batchSize = 8;
      const totalHosts = 254;
      var scanned = 0;

      try {
        for (var start = 1; start <= totalHosts; start += batchSize) {
          if (cancelled) break;
          final end = (start + batchSize - 1).clamp(1, totalHosts);
          final futures = <Future<void>>[];

          for (var host = start; host <= end; host++) {
            if (host == selfHost) {
              scanned++;
              continue;
            }
            final ip = '$prefix.$host';
            futures.add(
              _quickProbeHost(ip).then((device) async {
                scanned++;
                if (device != null && !cancelled) {
                  final saved = await storageService.updateDeviceIpIfMatched(
                    device,
                  );
                  final merged = saved != null
                      ? device.copyWith(
                          id: saved.id,
                          isSaved: true,
                          isPaired: saved.isPaired,
                          macAddress: device.macAddress ?? saved.macAddress,
                        )
                      : device;
                  if (!found.any((d) => d.ip == merged.ip)) {
                    found.add(merged);
                    logger.info(
                      'Discovery',
                      'Deep scan found ${merged.platform.shortName} at $ip (${merged.name})',
                    );
                  }
                }
              }),
            );
          }

          await Future.wait(futures);
          if (!controller.isClosed && !cancelled) {
            controller.add((
              devices: List<TvDevice>.unmodifiable(found),
              progress: (scanned / totalHosts).clamp(0.0, 1.0),
            ));
          }
        }
      } finally {
        logger.info(
          'Discovery',
          'Deep LAN Scan ${cancelled ? 'stopped' : 'complete'}. Found ${found.length} TV(s).',
        );
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }

    unawaited(run());
    yield* controller.stream;
  }

  /// Wi-Fi-friendly TCP pre-check on known TV control ports followed by real
  /// protocol & friendly-name verification.
  Future<TvDevice?> _quickProbeHost(String ip) async {
    const fastTimeout = Duration(milliseconds: 650);
    final portChecks = await Future.wait<int?>([
      networkService.probeTcpPort(ip, AppConstants.androidTvRemotePort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, 8008, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.samsungWsPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.samsungWssPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.lgWssPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.lgWsPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.rokuEcpPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.panasonicVieraPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, 55001, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.vizioSmartCastPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.philipsJointSpacePort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.fireTvAdbPort, timeout: fastTimeout),
      networkService.probeTcpPort(ip, AppConstants.sonyBraviaPort, timeout: fastTimeout),
    ]);

    if (portChecks[6] != null) return await _probeRoku(ip);
    if (portChecks[2] != null || portChecks[3] != null) return await _probeSamsung(ip);
    if (portChecks[4] != null || portChecks[5] != null) return await _probeLg(ip);
    if (portChecks[7] != null || portChecks[8] != null) {
      final pana = await _probePanasonic(ip);
      if (pana != null) return pana;
    }
    if (portChecks[0] != null || portChecks[1] != null) {
      final atv = await _probeAndroidTv(ip);
      if (atv != null) return atv;
    }
    if (portChecks[9] != null) return await _probeVizio(ip);
    if (portChecks[10] != null) return await _probePhilips(ip);
    if (portChecks[11] != null) return await _probeFireTv(ip);
    if (portChecks[12] != null) return await _probeSonyBravia(ip);
    return null;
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
      final hint = platformHint == TvPlatform.panasonicViera
          ? 'On Panasonic Viera / My Home Screen TVs, turn ON: Menu > Network > TV Remote App Settings > TV Remote (and Networked Standby). Newer Panasonic Android TV / Google TV models use "Android TV / Google TV" instead.'
          : 'Confirm the TV is powered on, network control is enabled in TV settings, and the IP matches.';
      throw TvConnectionException(
        'No ${platformHint.displayName} control service responded at $ip.',
        recoveryHint: hint,
      );
    }

    // Probe all supported platforms concurrently on the target IP.
    final results = await Future.wait<TvDevice?>([
      _probeRoku(ip),
      _probeSamsung(ip),
      _probeLg(ip),
      _probePanasonic(ip),
      _probeAndroidTv(ip),
      _probeSonyBravia(ip),
      _probeVizio(ip),
      _probePhilips(ip),
      _probeFireTv(ip),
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
          'Check: (1) TV is powered ON on the same Wi-Fi, (2) iPhone Settings > Privacy & Security > Local Network > OmniRemote is ON, (3) On Panasonic Viera enable Menu > Network > TV Remote App Settings > TV Remote: ON.',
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
      case TvPlatform.panasonicViera:
        return _probePanasonic(ip);
      case TvPlatform.vizioSmartCast:
        return _probeVizio(ip);
      case TvPlatform.philipsJointSpace:
        return _probePhilips(ip);
      case TvPlatform.fireTvAdb:
        return _probeFireTv(ip);
      case TvPlatform.dlnaUpnp:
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
    final uris = [
      Uri.http('$ip:${AppConstants.samsungWsPort}', '/api/v2/'),
      Uri.https('$ip:${AppConstants.samsungWssPort}', '/api/v2/'),
    ];
    for (final uri in uris) {
      try {
        final resp = await networkService.httpGet(
          uri,
          timeout: const Duration(seconds: 2),
        );
        if (resp.statusCode != 200) continue;
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        final dev = json['device'] as Map<String, dynamic>?;
        if (dev == null) continue;
        final tokenSupport =
            (dev['TokenAuthSupport']?.toString().toLowerCase() ?? 'true') ==
            'true';
        return TvDevice(
          id: (json['id'] as String?) ??
              (dev['id'] as String?) ??
              'samsung_$ip',
          name: (dev['name'] as String?) ??
              (json['name'] as String?) ??
              'Samsung TV',
          ip: ip,
          port: tokenSupport || uri.scheme == 'https'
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
      } catch (_) {}
    }
    return null;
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
    final checks = await Future.wait<int?>([
      networkService.probeTcpPort(
        ip,
        AppConstants.androidTvRemotePort,
        timeout: const Duration(milliseconds: 1400),
      ),
      networkService.probeTcpPort(
        ip,
        AppConstants.androidTvPairingPort,
        timeout: const Duration(milliseconds: 1400),
      ),
    ]);
    final hasRemotePort = checks[0] != null || checks[1] != null;

    var name = 'Android TV ($ip)';
    var manufacturer = 'Google / Android TV';
    var model = '';
    String? mac;
    String? udn;
    bool castResponded = false;

    // 1. Query Chromecast / Google TV / Android TV eureka_info on port 8008
    try {
      final resp = await networkService.httpGet(
        Uri.http('$ip:8008', '/setup/eureka_info'),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode == 200 && resp.body.trim().startsWith('{')) {
        castResponded = true;
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        final friendly = json['name']?.toString().trim() ?? '';
        if (friendly.isNotEmpty) name = friendly;
        final m = json['mac_address']?.toString().trim() ?? '';
        if (m.isNotEmpty) mac = m;
        final detail = json['detail'] as Map<String, dynamic>?;
        final mfg = detail?['manufacturer']?.toString().trim() ?? '';
        final mdl = detail?['model_name']?.toString().trim() ?? '';
        if (mfg.isNotEmpty) manufacturer = mfg;
        if (mdl.isNotEmpty) model = mdl;
        final ssdpUdn = json['ssdp_udn']?.toString().trim() ?? '';
        if (ssdpUdn.isNotEmpty) udn = ssdpUdn;
      }
    } catch (_) {}

    // 2. Fallback to DIAL / SSDP XML on port 8008 for friendlyName
    if (_isGenericName(name)) {
      try {
        final resp = await networkService.httpGet(
          Uri.http('$ip:8008', '/ssdp/device-desc.xml'),
          timeout: const Duration(seconds: 2),
        );
        if (resp.statusCode == 200 && resp.body.contains('<device>')) {
          castResponded = true;
          final doc = XmlDocument.parse(resp.body);
          String tag(String t) =>
              doc.findAllElements(t).firstOrNull?.innerText.trim() ?? '';
          final friendly = tag('friendlyName');
          final mfg = tag('manufacturer');
          final mdl = tag('modelName');
          final u = tag('UDN');
          if (friendly.isNotEmpty) name = friendly;
          if (mfg.isNotEmpty) manufacturer = mfg;
          if (mdl.isNotEmpty) model = mdl;
          if (u.isNotEmpty) udn = u;
        }
      } catch (_) {}
    }

    if (!hasRemotePort && !castResponded) return null;

    // Exclude audio-only speakers if eureka_info reports a Nest speaker
    final lowerModel = '$model $name'.toLowerCase();
    if (!hasRemotePort &&
        (lowerModel.contains('nest mini') ||
            lowerModel.contains('google home') ||
            lowerModel.contains('speaker'))) {
      return null;
    }

    return TvDevice(
      id: udn ?? 'androidtv_${mac ?? ip}',
      name: name,
      ip: ip,
      port: AppConstants.androidTvRemotePort,
      platform: TvPlatform.androidTv,
      manufacturer: manufacturer,
      modelName: model,
      deviceType: 'Android TV / Google TV',
      macAddress: mac,
      udn: udn,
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

  Future<TvDevice?> _probePanasonic(String ip) async {
    for (final port in const [AppConstants.panasonicVieraPort, 55001]) {
      for (final xmlPath in const ['/nrc/ddd.xml', '/dmr/ddd.xml', '/dms/ddd.xml']) {
        try {
          final resp = await networkService.httpGet(
            Uri.http('$ip:$port', xmlPath),
            timeout: const Duration(seconds: 2),
          );
          if (resp.statusCode == 200 && resp.body.contains('<device>')) {
            final doc = XmlDocument.parse(resp.body);
            String tag(String name) =>
                doc.findAllElements(name).firstOrNull?.innerText.trim() ?? '';
            final friendly = tag('friendlyName');
            final model = tag('modelName');
            final udn = tag('UDN');
            return TvDevice(
              id: udn.isNotEmpty ? udn : 'panasonic_$ip',
              name: friendly.isNotEmpty
                  ? friendly
                  : (model.isNotEmpty
                        ? 'Panasonic $model'
                        : 'Panasonic Viera ($ip)'),
              ip: ip,
              port: port,
              platform: TvPlatform.panasonicViera,
              manufacturer: 'Panasonic',
              modelName: model,
              deviceType: 'Panasonic Viera Smart TV',
              udn: udn.isNotEmpty ? udn : null,
              discoverySource: DiscoverySource.manual,
              lastSeen: DateTime.now(),
            );
          }
        } catch (_) {}
      }
    }

    for (final port in const [AppConstants.panasonicVieraPort, 55001]) {
      final tcp = await networkService.probeTcpPort(
        ip,
        port,
        timeout: const Duration(milliseconds: 1400),
      );
      if (tcp != null) {
        return TvDevice(
          id: 'panasonic_$ip',
          name: 'Panasonic Viera ($ip)',
          ip: ip,
          port: port,
          platform: TvPlatform.panasonicViera,
          manufacturer: 'Panasonic',
          deviceType: 'Panasonic Viera Smart TV',
          discoverySource: DiscoverySource.manual,
          lastSeen: DateTime.now(),
        );
      }
    }
    return null;
  }

  Future<TvDevice?> _probeVizio(String ip) async {
    for (final port in [AppConstants.vizioSmartCastPort, 9000]) {
      try {
        final resp = await networkService.httpGet(
          Uri.https('$ip:$port', '/state/device/power_mode'),
          timeout: const Duration(seconds: 2),
        );
        if (resp.statusCode == 200 || resp.statusCode == 401 || resp.statusCode == 403) {
          if (resp.body.contains('STATUS') || resp.body.contains('ITEMS')) {
            return TvDevice(
              id: 'vizio_$ip',
              name: 'Vizio SmartCast ($ip)',
              ip: ip,
              port: port,
              platform: TvPlatform.vizioSmartCast,
              manufacturer: 'Vizio',
              deviceType: 'Vizio SmartCast TV',
              discoverySource: DiscoverySource.manual,
              lastSeen: DateTime.now(),
            );
          }
        }
      } catch (_) {}
    }
    return null;
  }

  Future<TvDevice?> _probePhilips(String ip) async {
    // Try JointSpace v1 (HTTP :1925/1/system) and v6 (HTTPS :1926/6/system)
    final attempts = [
      (
        uri: Uri.http('$ip:${AppConstants.philipsJointSpacePort}', '/1/system'),
        port: AppConstants.philipsJointSpacePort,
        apiVersion: '1',
      ),
      (
        uri: Uri.https(
          '$ip:${AppConstants.philipsJointSpaceSecurePort}',
          '/6/system',
        ),
        port: AppConstants.philipsJointSpaceSecurePort,
        apiVersion: '6',
      ),
    ];
    for (final attempt in attempts) {
      try {
        final resp = await networkService.httpGet(
          attempt.uri,
          timeout: const Duration(seconds: 2),
        );
        if (resp.statusCode == 200 && resp.body.trim().startsWith('{')) {
          final json = jsonDecode(resp.body) as Map<String, dynamic>;
          final name = json['name']?.toString() ?? 'Philips Smart TV ($ip)';
          final model = json['model']?.toString() ?? '';
          return TvDevice(
            id: 'philips_${json['serialnumber'] ?? ip}',
            name: name,
            ip: ip,
            port: attempt.port,
            platform: TvPlatform.philipsJointSpace,
            manufacturer: 'Philips',
            modelName: model,
            deviceType: 'Philips Smart TV',
            discoverySource: DiscoverySource.manual,
            lastSeen: DateTime.now(),
            extraMetadata: {'apiVersion': attempt.apiVersion},
          );
        }
      } catch (_) {}
    }
    return null;
  }

  Future<TvDevice?> _probeFireTv(String ip) async {
    final latency = await networkService.probeTcpPort(
      ip,
      AppConstants.fireTvAdbPort,
      timeout: const Duration(milliseconds: 1200),
    );
    if (latency == null) return null;
    return TvDevice(
      id: 'firetv_$ip',
      name: 'Fire TV / ADB TV ($ip)',
      ip: ip,
      port: AppConstants.fireTvAdbPort,
      platform: TvPlatform.fireTvAdb,
      manufacturer: 'Amazon / Android ADB',
      deviceType: 'Fire TV / Android TV',
      discoverySource: DiscoverySource.manual,
      lastSeen: DateTime.now(),
    );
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
        (device.macAddress == null || _isGenericName(device.name))) {
      final probed = await _probeSamsung(device.ip);
      if (probed != null) {
        return probed.copyWith(
          discoverySource: device.discoverySource,
          udn: device.udn,
        );
      }
    } else if (device.platform == TvPlatform.androidTv &&
        (_isGenericName(device.name) || device.macAddress == null)) {
      final probed = await _probeAndroidTv(device.ip);
      if (probed != null) {
        return probed.copyWith(
          name: _chooseBetterTvName(device.name, probed.name),
          discoverySource: device.discoverySource,
          udn: device.udn ?? probed.udn,
        );
      }
    } else if (device.platform == TvPlatform.panasonicViera &&
        _isGenericName(device.name)) {
      final probed = await _probePanasonic(device.ip);
      if (probed != null) {
        return probed.copyWith(
          name: _chooseBetterTvName(device.name, probed.name),
          discoverySource: device.discoverySource,
          udn: device.udn ?? probed.udn,
        );
      }
    }
    return device;
  }
}
