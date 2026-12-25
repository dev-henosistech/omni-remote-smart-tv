import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/constants/app_constants.dart';
import '../../core/logging/app_logger.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';

/// Parsed mDNS / DNS-SD service record bundle.
class MdnsServiceRecord {
  MdnsServiceRecord({
    required this.serviceType,
    required this.instanceName,
    this.hostName,
    this.ip,
    this.port,
    Map<String, String>? txt,
  }) : txt = txt ?? <String, String>{};

  final String serviceType;
  final String instanceName;
  String? hostName;
  String? ip;
  int? port;
  final Map<String, String> txt;
}

/// Real mDNS / Bonjour (RFC 6762 / RFC 6763) local-network service discovery
/// over UDP multicast `224.0.0.251:5353` with full DNS label compression parsing.
class MdnsDiscovery {
  MdnsDiscovery({required this.logger});

  final AppLogger logger;

  static const List<String> serviceTypes = <String>[
    '_androidtvremote2._tcp.local',
    '_googlecast._tcp.local',
    '_samsungmsf._tcp.local',
    '_lg-smart-tv._tcp.local',
    '_viziocast._tcp.local',
    '_airplay._tcp.local',
  ];

  Stream<TvDevice> discover({
    Duration timeout = AppConstants.defaultDiscoveryTimeout,
    String multicastAddress = AppConstants.mdnsMulticastAddress,
    int multicastPort = AppConstants.mdnsPort,
  }) async* {
    final controller = StreamController<TvDevice>();
    final recordsByInstance = <String, MdnsServiceRecord>{};
    final hostToIp = <String, String>{};
    final emittedKeys = <String>{};
    RawDatagramSocket? socket;

    Future<void> run() async {
      try {
        try {
          socket = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            multicastPort,
            reuseAddress: true,
            reusePort: !Platform.isWindows,
          );
          socket!.joinMulticast(InternetAddress(multicastAddress));
        } catch (_) {
          // Fallback to ephemeral port with unicast-response (QU) flag set
          // when port 5353 cannot be bound exclusively.
          socket = await RawDatagramSocket.bind(
            InternetAddress.anyIPv4,
            0,
            reuseAddress: true,
          );
        }

        final targetAddr = InternetAddress(multicastAddress);

        final sub = socket!.listen((event) {
          if (event != RawSocketEvent.read) return;
          final datagram = socket!.receive();
          if (datagram == null) return;
          final parsed = parseDnsPacket(datagram.data);
          if (parsed == null) return;

          _absorbRecords(
            parsed,
            datagram.address.address,
            recordsByInstance,
            hostToIp,
          );

          for (final rec in recordsByInstance.values) {
            final resolvedIp =
                rec.ip ??
                (rec.hostName != null
                    ? hostToIp[rec.hostName!.toLowerCase()]
                    : null);
            if (resolvedIp == null || resolvedIp.isEmpty) continue;
            final device = recordToDevice(rec, resolvedIp);
            if (device == null) continue;
            final key = '${device.platform.name}:${device.ip}';
            if (emittedKeys.add(key) && !controller.isClosed) {
              controller.add(device);
            }
          }
        });

        for (var wave = 0; wave < 2; wave++) {
          for (final svc in serviceTypes) {
            final queryPacket = buildPtrQuery(svc, requestUnicast: true);
            socket!.send(queryPacket, targetAddr, multicastPort);
          }
          if (wave == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 900));
          }
        }

        await Future<void>.delayed(timeout);
        await sub.cancel();
      } catch (e) {
        logger.warn('mDNS', 'mDNS scan encountered an error', e);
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

  /// Encodes a standard mDNS PTR query packet (RFC 6762).
  static Uint8List buildPtrQuery(
    String serviceName, {
    bool requestUnicast = true,
  }) {
    final out = BytesBuilder(copy: false);
    // DNS Header: ID=0, Flags=0, QDCOUNT=1, ANCOUNT=0, NSCOUNT=0, ARCOUNT=0
    out.add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);

    for (final label in serviceName.split('.').where((l) => l.isNotEmpty)) {
      final bytes = utf8.encode(label);
      out.addByte(bytes.length);
      out.add(bytes);
    }
    out.addByte(0); // root terminator

    // QTYPE = PTR (12)
    out.add([0x00, 0x0C]);
    // QCLASS = IN (1) | optional QU unicast-response bit (0x8000)
    out.add([requestUnicast ? 0x80 : 0x00, 0x01]);
    return out.toBytes();
  }

  /// Parses a DNS/mDNS wire packet and returns all answer + additional RRs.
  static List<DnsResourceRecord>? parseDnsPacket(Uint8List data) {
    if (data.length < 12) return null;
    final view = ByteData.sublistView(data);
    final qdCount = view.getUint16(4);
    final anCount = view.getUint16(6);
    final nsCount = view.getUint16(8);
    final arCount = view.getUint16(10);

    var offset = 12;
    // Skip question section
    for (var i = 0; i < qdCount; i++) {
      final nameRes = _readName(data, offset);
      if (nameRes == null) return null;
      offset = nameRes.nextOffset + 4; // QTYPE + QCLASS
      if (offset > data.length) return null;
    }

    final totalRrs = anCount + nsCount + arCount;
    final records = <DnsResourceRecord>[];
    for (var i = 0; i < totalRrs && offset < data.length; i++) {
      final nameRes = _readName(data, offset);
      if (nameRes == null) break;
      offset = nameRes.nextOffset;
      if (offset + 10 > data.length) break;

      final type = view.getUint16(offset);
      final rrClass = view.getUint16(offset + 2) & 0x7FFF;
      final ttl = view.getUint32(offset + 4);
      final rdLength = view.getUint16(offset + 8);
      offset += 10;
      if (offset + rdLength > data.length) break;

      final rdataStart = offset;
      final rdata = Uint8List.sublistView(data, rdataStart, rdataStart + rdLength);
      offset += rdLength;

      records.add(
        DnsResourceRecord(
          name: nameRes.name,
          type: type,
          rrClass: rrClass,
          ttl: ttl,
          rdata: rdata,
          fullPacket: data,
          rdataOffset: rdataStart,
        ),
      );
    }
    return records;
  }

  static void _absorbRecords(
    List<DnsResourceRecord> rrs,
    String senderIp,
    Map<String, MdnsServiceRecord> instances,
    Map<String, String> hostToIp,
  ) {
    // First pass: capture A records (IPv4)
    for (final rr in rrs) {
      if (rr.type == 1 && rr.rdata.length == 4) {
        final ip = rr.rdata.join('.');
        hostToIp[rr.name.toLowerCase()] = ip;
      }
    }

    // Second pass: PTR records (type 12)
    for (final rr in rrs) {
      if (rr.type == 12) {
        final target = _readName(rr.fullPacket, rr.rdataOffset)?.name;
        if (target == null) continue;
        final lowerSvc = rr.name.toLowerCase();
        if (!serviceTypes.any((s) => lowerSvc.contains(s))) continue;
        instances.putIfAbsent(
          target.toLowerCase(),
          () => MdnsServiceRecord(
            serviceType: lowerSvc,
            instanceName: target,
            ip: senderIp,
          ),
        );
      }
    }

    // Third pass: SRV (type 33) and TXT (type 16)
    for (final rr in rrs) {
      final key = rr.name.toLowerCase();
      if (rr.type == 33 && rr.rdata.length >= 6) {
        final bd = ByteData.sublistView(rr.rdata);
        final port = bd.getUint16(4);
        final host = _readName(rr.fullPacket, rr.rdataOffset + 6)?.name;
        final rec = instances.putIfAbsent(
          key,
          () => MdnsServiceRecord(
            serviceType: _inferServiceTypeFromInstance(rr.name),
            instanceName: rr.name,
            ip: senderIp,
          ),
        );
        rec.port = port;
        rec.hostName = host;
        if (host != null && hostToIp.containsKey(host.toLowerCase())) {
          rec.ip = hostToIp[host.toLowerCase()];
        }
      } else if (rr.type == 16) {
        final rec = instances[key];
        if (rec == null) continue;
        var idx = 0;
        while (idx < rr.rdata.length) {
          final len = rr.rdata[idx++];
          if (len == 0 || idx + len > rr.rdata.length) break;
          final entry = utf8.decode(
            rr.rdata.sublist(idx, idx + len),
            allowMalformed: true,
          );
          idx += len;
          final eq = entry.indexOf('=');
          if (eq > 0) {
            rec.txt[entry.substring(0, eq)] = entry.substring(eq + 1);
          }
        }
      }
    }
  }

  static TvDevice? recordToDevice(MdnsServiceRecord rec, String ip) {
    final svc = rec.serviceType.toLowerCase();
    TvPlatform platform = TvPlatform.unknown;
    String manufacturer = 'Unknown';
    String deviceType = 'Smart TV';

    if (svc.contains('_androidtvremote2._tcp')) {
      platform = TvPlatform.androidTv;
      manufacturer = 'Google / Android TV';
      deviceType = 'Android TV / Google TV';
    } else if (svc.contains('_googlecast._tcp')) {
      final md = (rec.txt['md'] ?? '').toLowerCase();
      // Only treat Chromecast/Google TV/Android TV devices as controllable Android TVs
      // if they look like TVs or streaming boxes (not Nest Audio speakers).
      if (md.contains('speaker') || md.contains('nest mini') || md.contains('home')) {
        return null;
      }
      platform = TvPlatform.androidTv;
      manufacturer = 'Google / Android TV';
      deviceType = 'Google TV / Cast TV';
    } else if (svc.contains('_samsungmsf._tcp')) {
      platform = TvPlatform.samsungTizen;
      manufacturer = 'Samsung Electronics';
      deviceType = 'Samsung Smart TV';
    } else if (svc.contains('_lg-smart-tv._tcp')) {
      platform = TvPlatform.lgWebOs;
      manufacturer = 'LG Electronics';
      deviceType = 'LG webOS Smart TV';
    } else if (svc.contains('_roku._tcp')) {
      platform = TvPlatform.roku;
      manufacturer = 'Roku';
      deviceType = 'Roku Smart TV / Player';
    } else if (svc.contains('_viziocast._tcp')) {
      platform = TvPlatform.vizioSmartCast;
      manufacturer = 'Vizio';
      deviceType = 'Vizio SmartCast TV';
    } else if (svc.contains('_airplay._tcp')) {
      final combined =
          '${rec.instanceName} ${rec.txt['model'] ?? ''} ${rec.txt['manufacturer'] ?? ''} ${rec.txt['am'] ?? ''}'
              .toLowerCase();
      if (combined.contains('samsung') || combined.contains('tizen')) {
        platform = TvPlatform.samsungTizen;
        manufacturer = 'Samsung Electronics';
      } else if (combined.contains('lg') || combined.contains('webos')) {
        platform = TvPlatform.lgWebOs;
        manufacturer = 'LG Electronics';
      } else if (combined.contains('sony') || combined.contains('bravia')) {
        platform = TvPlatform.sonyBravia;
        manufacturer = 'Sony';
      } else if (combined.contains('roku')) {
        platform = TvPlatform.roku;
        manufacturer = 'Roku';
      } else if (combined.contains('vizio')) {
        platform = TvPlatform.vizioSmartCast;
        manufacturer = 'Vizio';
      } else if (combined.contains('panasonic') || combined.contains('viera')) {
        platform = TvPlatform.panasonicViera;
        manufacturer = 'Panasonic';
      } else if (combined.contains('philips')) {
        platform = TvPlatform.philipsJointSpace;
        manufacturer = 'Philips';
      } else if (combined.contains('tv') ||
          combined.contains('hisense') ||
          combined.contains('tcl') ||
          combined.contains('xiaomi') ||
          combined.contains('oneplus')) {
        platform = TvPlatform.androidTv;
        manufacturer = rec.txt['manufacturer'] ?? 'Smart TV';
      } else {
        return null;
      }
    } else {
      return null;
    }

    final friendlyName =
        rec.txt['fn'] ??
        rec.instanceName.split('.').first.replaceAll(r'\ ', ' ');
    final mac = rec.txt['bt'] ?? rec.txt['deviceid'] ?? rec.txt['mac'];
    final id = rec.txt['id'] ?? '${platform.name}_${mac ?? ip}';

    return TvDevice(
      id: id,
      name: friendlyName.isNotEmpty ? friendlyName : '${platform.shortName} ($ip)',
      ip: ip,
      port: rec.port ?? platform.defaultPort,
      platform: platform,
      manufacturer: manufacturer,
      modelName: rec.txt['md'] ?? rec.txt['model'] ?? '',
      deviceType: deviceType,
      macAddress: mac,
      discoverySource: DiscoverySource.mdns,
      lastSeen: DateTime.now(),
      extraMetadata: Map<String, String>.from(rec.txt),
    );
  }

  static String _inferServiceTypeFromInstance(String instanceName) {
    final lower = instanceName.toLowerCase();
    for (final svc in serviceTypes) {
      if (lower.contains(svc)) return svc;
    }
    return lower;
  }

  static _DnsNameResult? _readName(Uint8List data, int offset) {
    final labels = <String>[];
    var cursor = offset;
    var jumped = false;
    var nextOffset = offset;
    var safety = 0;

    while (cursor < data.length && safety++ < 64) {
      final len = data[cursor];
      if (len == 0) {
        if (!jumped) nextOffset = cursor + 1;
        break;
      }
      if ((len & 0xC0) == 0xC0) {
        if (cursor + 1 >= data.length) return null;
        final pointer = ((len & 0x3F) << 8) | data[cursor + 1];
        if (!jumped) nextOffset = cursor + 2;
        jumped = true;
        cursor = pointer;
      } else {
        cursor++;
        if (cursor + len > data.length) return null;
        labels.add(
          utf8.decode(data.sublist(cursor, cursor + len), allowMalformed: true),
        );
        cursor += len;
        if (!jumped) nextOffset = cursor;
      }
    }
    return _DnsNameResult(labels.join('.'), nextOffset);
  }
}

class DnsResourceRecord {
  const DnsResourceRecord({
    required this.name,
    required this.type,
    required this.rrClass,
    required this.ttl,
    required this.rdata,
    required this.fullPacket,
    required this.rdataOffset,
  });

  final String name;
  final int type;
  final int rrClass;
  final int ttl;
  final Uint8List rdata;
  final Uint8List fullPacket;
  final int rdataOffset;
}

class _DnsNameResult {
  const _DnsNameResult(this.name, this.nextOffset);

  final String name;
  final int nextOffset;
}
