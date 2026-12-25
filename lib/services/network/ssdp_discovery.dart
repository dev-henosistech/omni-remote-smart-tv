import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import '../../core/constants/app_constants.dart';
import '../../core/logging/app_logger.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import 'network_communication_service.dart';

/// Parsed headers from an SSDP `M-SEARCH` HTTP-over-UDP response.
class SsdpResponse {
  const SsdpResponse({
    required this.senderIp,
    required this.headers,
  });

  final String senderIp;
  final Map<String, String> headers;

  String? get location => headers['location'];
  String? get st => headers['st'];
  String? get usn => headers['usn'];
  String? get server => headers['server'];
}

/// Real SSDP / UPnP local-network discovery service using UDP multicast
/// `239.255.255.250:1900` and UPnP XML Device Description resolution.
class SsdpDiscovery {
  SsdpDiscovery({
    required this.networkService,
    required this.logger,
  });

  final NetworkCommunicationService networkService;
  final AppLogger logger;

  static const List<String> searchTargets = <String>[
    'roku:ecp',
    'urn:lge-com:service:webos-second-screen:1',
    'urn:samsung.com:device:RemoteControlReceiver:1',
    'urn:schemas-sony-com:service:ScalarWebAPI:1',
    'urn:panasonic-com:service:p00NetworkControl:1',
    'urn:dial-multiscreen-org:service:dial:1',
    'urn:schemas-upnp-org:device:MediaRenderer:1',
    'ssdp:all',
  ];

  /// Broadcasts SSDP M-SEARCH probes and yields discovered Smart TVs in real time.
  Stream<TvDevice> discover({
    Duration timeout = AppConstants.defaultDiscoveryTimeout,
    String multicastAddress = AppConstants.ssdpMulticastAddress,
    int multicastPort = AppConstants.ssdpPort,
  }) async* {
    final controller = StreamController<TvDevice>();
    final seenLocations = <String>{};
    final seenIpsWithoutLocation = <String>{};
    RawDatagramSocket? socket;

    Future<void> run() async {
      try {
        socket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          0,
          reuseAddress: true,
        );
        socket!.multicastHops = 4;

        final targetAddr = InternetAddress(multicastAddress);

        final pendingLookups = <Future<void>>[];

        final sub = socket!.listen((event) {
          if (event != RawSocketEvent.read) return;
          final datagram = socket!.receive();
          if (datagram == null) return;
          final raw = utf8.decode(datagram.data, allowMalformed: true);
          final parsed = parseResponse(raw, datagram.address.address);
          if (parsed == null) return;

          final location = parsed.location;
          if (location != null && location.isNotEmpty) {
            if (!seenLocations.add(location)) return;
            pendingLookups.add(
              _resolveLocation(parsed, location).then((device) {
                if (device != null && !controller.isClosed) {
                  controller.add(device);
                }
              }),
            );
          } else if (seenIpsWithoutLocation.add(parsed.senderIp)) {
            final fallback = _classifyFromHeadersOnly(parsed);
            if (fallback != null && !controller.isClosed) {
              controller.add(fallback);
            }
          }
        });

        // Send M-SEARCH packets in 2 waves to mitigate UDP packet loss over Wi-Fi.
        for (var wave = 0; wave < 2; wave++) {
          for (final st in searchTargets) {
            final query = buildMSearchPacket(
              searchTarget: st,
              multicastAddress: multicastAddress,
              port: multicastPort,
              mxSeconds: 3,
            );
            socket!.send(utf8.encode(query), targetAddr, multicastPort);
          }
          if (wave == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 900));
          }
        }

        await Future<void>.delayed(timeout);
        await sub.cancel();
        await Future.wait(pendingLookups).timeout(
          const Duration(seconds: 2),
          onTimeout: () => <void>[],
        );
      } catch (e) {
        logger.warn('SSDP', 'SSDP scan encountered an error', e);
      } finally {
        socket?.close();
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }

    unawaited(run());
    yield* controller.stream;
  }

  static String buildMSearchPacket({
    required String searchTarget,
    String multicastAddress = AppConstants.ssdpMulticastAddress,
    int port = AppConstants.ssdpPort,
    int mxSeconds = 3,
  }) {
    return 'M-SEARCH * HTTP/1.1\r\n'
        'HOST: $multicastAddress:$port\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: $mxSeconds\r\n'
        'ST: $searchTarget\r\n'
        'USER-AGENT: OmniRemote/1.0 UPnP/1.1\r\n'
        '\r\n';
  }

  /// Parses raw SSDP response bytes into normalized lowercase headers.
  static SsdpResponse? parseResponse(String raw, String senderIp) {
    final lines = raw.split(RegExp(r'\r?\n'));
    if (lines.isEmpty) return null;
    final firstLine = lines.first.trim().toUpperCase();
    if (!firstLine.startsWith('HTTP/1.') && !firstLine.startsWith('NOTIFY')) {
      return null;
    }

    final headers = <String, String>{};
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final key = line.substring(0, colon).trim().toLowerCase();
      final val = line.substring(colon + 1).trim();
      headers[key] = val;
    }
    return SsdpResponse(senderIp: senderIp, headers: headers);
  }

  Future<TvDevice?> _resolveLocation(
    SsdpResponse resp,
    String locationUrl,
  ) async {
    final uri = Uri.tryParse(locationUrl);
    if (uri == null || !uri.hasAuthority) {
      return _classifyFromHeadersOnly(resp);
    }

    try {
      final httpResp = await networkService.httpGet(
        uri,
        timeout: const Duration(seconds: 3),
      );
      if (httpResp.statusCode >= 200 && httpResp.statusCode < 300) {
        return parseUpnpDescriptionXml(
          xmlBody: httpResp.body,
          ip: uri.host.isNotEmpty ? uri.host : resp.senderIp,
          ssdpResponse: resp,
        );
      }
    } catch (e) {
      logger.debug('SSDP', 'Failed to fetch UPnP XML at $locationUrl: $e');
    }
    return _classifyFromHeadersOnly(resp);
  }

  /// Parses UPnP XML device description and maps known TV signatures to platforms.
  static TvDevice? parseUpnpDescriptionXml({
    required String xmlBody,
    required String ip,
    required SsdpResponse ssdpResponse,
  }) {
    try {
      final doc = XmlDocument.parse(xmlBody);
      final deviceNode = doc.findAllElements('device').firstOrNull;
      if (deviceNode == null) return null;

      String textOf(String tag) =>
          deviceNode.findElements(tag).firstOrNull?.innerText.trim() ?? '';

      final friendlyName = textOf('friendlyName');
      final manufacturer = textOf('manufacturer');
      final modelName = textOf('modelName');
      final modelDesc = textOf('modelDescription');
      final deviceType = textOf('deviceType');
      final udn = textOf('UDN');

      final combined =
          '$friendlyName $manufacturer $modelName $modelDesc $deviceType '
                  '${ssdpResponse.st ?? ''} ${ssdpResponse.server ?? ''} ${ssdpResponse.usn ?? ''}'
              .toLowerCase();

      // Extract UPnP RenderingControl / AVTransport control URLs for DLNA fallback
      String? renderingControlUrl;
      String? avTransportUrl;
      bool hasPanasonicNrcService = false;
      final locationUri = ssdpResponse.location != null
          ? Uri.tryParse(ssdpResponse.location!)
          : null;

      for (final svc in doc.findAllElements('service')) {
        final sType =
            svc.findElements('serviceType').firstOrNull?.innerText.trim() ?? '';
        final cUrl =
            svc.findElements('controlURL').firstOrNull?.innerText.trim() ?? '';
        if (sType.toLowerCase().contains('panasonic-com:service:p00networkcontrol')) {
          hasPanasonicNrcService = true;
        }
        if (cUrl.isEmpty) continue;
        final resolved = _resolveControlUrl(locationUri, ip, cUrl);
        if (sType.contains('RenderingControl')) {
          renderingControlUrl = resolved;
        } else if (sType.contains('AVTransport')) {
          avTransportUrl = resolved;
        }
      }

      var platform = hasPanasonicNrcService
          ? TvPlatform.panasonicViera
          : _detectPlatform(combined);

      if (platform == TvPlatform.unknown &&
          (renderingControlUrl != null || avTransportUrl != null)) {
        platform = TvPlatform.dlnaUpnp;
      }

      if (platform == TvPlatform.unknown && !_looksLikeTvOrMedia(combined)) {
        return null;
      }

      final displayName = friendlyName.isNotEmpty
          ? friendlyName
          : (modelName.isNotEmpty ? modelName : 'Smart TV ($ip)');

      final port = platform == TvPlatform.dlnaUpnp
          ? (locationUri?.port ?? 80)
          : platform.defaultPort;

      return TvDevice(
        id: udn.isNotEmpty ? udn : '${platform.name}_$ip',
        name: displayName,
        ip: ip,
        port: port,
        platform: platform,
        manufacturer: manufacturer.isNotEmpty
            ? manufacturer
            : _defaultManufacturer(platform),
        modelName: modelName,
        deviceType: _friendlyDeviceType(deviceType, platform),
        udn: udn.isNotEmpty ? udn : null,
        discoverySource: DiscoverySource.ssdp,
        lastSeen: DateTime.now(),
        extraMetadata: {
          if (ssdpResponse.location != null) 'location': ssdpResponse.location!,
          if (ssdpResponse.server != null) 'server': ssdpResponse.server!,
          'renderingControlUrl': ?renderingControlUrl,
          'avTransportUrl': ?avTransportUrl,
        },
      );
    } catch (_) {
      return null;
    }
  }

  static String _resolveControlUrl(
    Uri? locationUri,
    String ip,
    String controlUrl,
  ) {
    if (controlUrl.startsWith('http://') || controlUrl.startsWith('https://')) {
      return controlUrl;
    }
    if (locationUri != null && locationUri.hasAuthority) {
      return locationUri.resolve(controlUrl).toString();
    }
    final path = controlUrl.startsWith('/') ? controlUrl : '/$controlUrl';
    return 'http://$ip$path';
  }

  TvDevice? _classifyFromHeadersOnly(SsdpResponse resp) {
    final combined =
        '${resp.st ?? ''} ${resp.server ?? ''} ${resp.usn ?? ''} ${resp.location ?? ''}'
            .toLowerCase();
    final platform = _detectPlatform(combined);
    if (platform == TvPlatform.unknown) return null;

    return TvDevice(
      id: (resp.usn != null && resp.usn!.isNotEmpty)
          ? resp.usn!.split('::').first
          : '${platform.name}_${resp.senderIp}',
      name: '${platform.shortName} (${resp.senderIp})',
      ip: resp.senderIp,
      port: platform.defaultPort,
      platform: platform,
      manufacturer: _defaultManufacturer(platform),
      deviceType: 'Smart TV',
      discoverySource: DiscoverySource.ssdp,
      lastSeen: DateTime.now(),
    );
  }

  static TvPlatform _detectPlatform(String lowerCombined) {
    if (lowerCombined.contains('roku')) return TvPlatform.roku;
    if (lowerCombined.contains('webos') ||
        lowerCombined.contains('lge-com') ||
        lowerCombined.contains('lg electronics')) {
      return TvPlatform.lgWebOs;
    }
    if (lowerCombined.contains('samsung') ||
        lowerCombined.contains('tizen')) {
      return TvPlatform.samsungTizen;
    }
    if (lowerCombined.contains('panasonic') ||
        lowerCombined.contains('viera') ||
        lowerCombined.contains('p00networkcontrol')) {
      if (lowerCombined.contains('android tv') ||
          lowerCombined.contains('google tv')) {
        return TvPlatform.androidTv;
      }
      return TvPlatform.panasonicViera;
    }
    if (lowerCombined.contains('vizio') ||
        lowerCombined.contains('smartcast')) {
      return TvPlatform.vizioSmartCast;
    }
    if (lowerCombined.contains('philips') ||
        lowerCombined.contains('jointspace')) {
      if (lowerCombined.contains('android tv') ||
          lowerCombined.contains('google tv')) {
        return TvPlatform.androidTv;
      }
      return TvPlatform.philipsJointSpace;
    }
    if (lowerCombined.contains('sony') ||
        lowerCombined.contains('bravia') ||
        lowerCombined.contains('scalarwebapi')) {
      return TvPlatform.sonyBravia;
    }
    if (lowerCombined.contains('fire tv') ||
        lowerCombined.contains('firetv') ||
        lowerCombined.contains('aftb') ||
        lowerCombined.contains('aftm') ||
        lowerCombined.contains('amazon')) {
      return TvPlatform.fireTvAdb;
    }
    if (lowerCombined.contains('android tv') ||
        lowerCombined.contains('google tv') ||
        lowerCombined.contains('chromecast') ||
        lowerCombined.contains('nvidia shield') ||
        lowerCombined.contains('xiaomi') ||
        lowerCombined.contains('mi tv') ||
        lowerCombined.contains('oneplus tv')) {
      return TvPlatform.androidTv;
    }
    return TvPlatform.unknown;
  }

  static bool _looksLikeTvOrMedia(String lower) {
    return lower.contains('smart tv') ||
        lower.contains('television') ||
        lower.contains('mediarenderer') ||
        lower.contains('dial-multiscreen') ||
        lower.contains('set-top') ||
        lower.contains('hisense') ||
        lower.contains('tcl') ||
        lower.contains('toshiba') ||
        lower.contains('sharp');
  }

  static String _defaultManufacturer(TvPlatform platform) {
    switch (platform) {
      case TvPlatform.androidTv:
        return 'Google / Android TV';
      case TvPlatform.samsungTizen:
        return 'Samsung Electronics';
      case TvPlatform.lgWebOs:
        return 'LG Electronics';
      case TvPlatform.roku:
        return 'Roku';
      case TvPlatform.sonyBravia:
        return 'Sony';
      case TvPlatform.panasonicViera:
        return 'Panasonic';
      case TvPlatform.vizioSmartCast:
        return 'Vizio';
      case TvPlatform.philipsJointSpace:
        return 'Philips';
      case TvPlatform.fireTvAdb:
        return 'Amazon / Fire TV';
      case TvPlatform.dlnaUpnp:
        return 'UPnP / DLNA Device';
      case TvPlatform.unknown:
        return 'Unknown';
    }
  }

  static String _friendlyDeviceType(String upnpType, TvPlatform platform) {
    if (platform == TvPlatform.roku) return 'Roku TV / Player';
    if (platform == TvPlatform.panasonicViera) return 'Panasonic Viera Smart TV';
    if (platform == TvPlatform.vizioSmartCast) return 'Vizio SmartCast TV';
    if (platform == TvPlatform.philipsJointSpace) return 'Philips Smart TV';
    if (upnpType.toLowerCase().contains('mediarenderer')) {
      return 'Smart TV (UPnP / DLNA)';
    }
    if (upnpType.toLowerCase().contains('dial')) {
      return 'Smart TV (DIAL)';
    }
    return 'Smart TV';
  }
}
