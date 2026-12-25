import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_tv_remote/core/utils/network_info.dart';
import 'package:smart_tv_remote/models/app_settings.dart';
import 'package:smart_tv_remote/models/tv_device.dart';
import 'package:smart_tv_remote/models/tv_platform.dart';
import 'package:smart_tv_remote/services/network/mdns_discovery.dart';
import 'package:smart_tv_remote/services/network/ssdp_discovery.dart';
import 'package:smart_tv_remote/services/storage/device_storage_service.dart';
import 'package:smart_tv_remote/services/storage/secure_token_storage.dart';

void main() {
  group('SSDP / UPnP discovery parser', () {
    test('builds valid M-SEARCH packet and parses UPnP Samsung XML', () {
      final packet = SsdpDiscovery.buildMSearchPacket(
        searchTarget: 'urn:dial-multiscreen-org:service:dial:1',
      );
      expect(packet, contains('M-SEARCH * HTTP/1.1'));
      expect(packet, contains('HOST: 239.255.255.250:1900'));
      expect(packet, contains('MAN: "ssdp:discover"'));

      const rawResponse = 'HTTP/1.1 200 OK\r\n'
          'LOCATION: http://192.168.1.50:9197/dmr\r\n'
          'ST: urn:samsung.com:device:RemoteControlReceiver:1\r\n'
          'USN: uuid:1111-2222::urn:samsung.com:device:RemoteControlReceiver:1\r\n'
          '\r\n';
      final parsed = SsdpDiscovery.parseResponse(rawResponse, '192.168.1.50');
      expect(parsed, isNotNull);
      expect(parsed!.location, 'http://192.168.1.50:9197/dmr');

      const xml = '''
<root>
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>Living Room Samsung Frame</friendlyName>
    <manufacturer>Samsung Electronics</manufacturer>
    <modelName>QN65LS03B</modelName>
    <UDN>uuid:1111-2222</UDN>
  </device>
</root>
''';
      final device = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: xml,
        ip: '192.168.1.50',
        ssdpResponse: parsed,
      );
      expect(device, isNotNull);
      expect(device!.platform, TvPlatform.samsungTizen);
      expect(device.name, 'Living Room Samsung Frame');
      expect(device.udn, 'uuid:1111-2222');
      expect(device.port, 8002);
    });

    test('parses Panasonic Viera NRC XML and generic DLNA RenderingControl XML', () {
      final panasonicResp = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.60:55000/nrc/ddd.xml\r\n'
        'ST: urn:panasonic-com:service:p00NetworkControl:1\r\n\r\n',
        '192.168.1.60',
      )!;
      const panasonicXml = '''
<root><device>
  <friendlyName>VIERA 55</friendlyName>
  <manufacturer>Panasonic</manufacturer>
  <modelName>TH-55GX</modelName>
  <serviceList><service>
    <serviceType>urn:panasonic-com:service:p00NetworkControl:1</serviceType>
    <controlURL>/nrc/control_0</controlURL>
  </service></serviceList>
</device></root>
''';
      final pana = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: panasonicXml,
        ip: '192.168.1.60',
        ssdpResponse: panasonicResp,
      );
      expect(pana, isNotNull);
      expect(pana!.platform, TvPlatform.panasonicViera);
      expect(pana.port, 55000);

      final dlnaResp = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.70:38400/description.xml\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',
        '192.168.1.70',
      )!;
      const dlnaXml = '''
<root><device>
  <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
  <friendlyName>Hisense Bedroom TV</friendlyName>
  <manufacturer>Hisense</manufacturer>
  <serviceList>
    <service>
      <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
      <controlURL>/upnp/control/RenderingControl1</controlURL>
    </service>
    <service>
      <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
      <controlURL>/upnp/control/AVTransport1</controlURL>
    </service>
  </serviceList>
</device></root>
''';
      final dlna = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: dlnaXml,
        ip: '192.168.1.70',
        ssdpResponse: dlnaResp,
      );
      expect(dlna, isNotNull);
      expect(dlna!.platform, TvPlatform.dlnaUpnp);
      expect(
        dlna.extraMetadata['renderingControlUrl'],
        'http://192.168.1.70:38400/upnp/control/RenderingControl1',
      );
      expect(
        dlna.extraMetadata['avTransportUrl'],
        'http://192.168.1.70:38400/upnp/control/AVTransport1',
      );
    });
  });

  group('mDNS / Bonjour wire packet codec', () {
    test('encodes PTR query and converts Android TV mDNS record to TvDevice', () {
      final query = MdnsDiscovery.buildPtrQuery('_androidtvremote2._tcp.local');
      expect(query.length, greaterThan(20));
      // QDCOUNT = 1
      expect(query[5], 1);

      final rec = MdnsServiceRecord(
        serviceType: '_androidtvremote2._tcp.local',
        instanceName: 'Bedroom Shield._androidtvremote2._tcp.local',
        port: 6466,
        txt: {'bt': '11:22:33:44:55:66', 'md': 'SHIELD Android TV'},
      );
      final tv = MdnsDiscovery.recordToDevice(rec, '192.168.1.88');
      expect(tv, isNotNull);
      expect(tv!.platform, TvPlatform.androidTv);
      expect(tv.name, 'Bedroom Shield');
      expect(tv.ip, '192.168.1.88');
      expect(tv.macAddress, '11:22:33:44:55:66');
      expect(tv.hasValidMac, isTrue);
    });

    test('parses raw DNS A record response packet', () {
      final builder = BytesBuilder()
        ..add([0, 0, 0x84, 0x00, 0, 0, 0, 1, 0, 0, 0, 0]) // 1 answer
        ..add([4, ...utf8.encode('tv01'), 5, ...utf8.encode('local'), 0])
        ..add([0, 1, 0, 1, 0, 0, 0, 120, 0, 4]) // A, IN, TTL=120, RDLEN=4
        ..add([192, 168, 1, 99]);

      final rrs = MdnsDiscovery.parseDnsPacket(builder.toBytes());
      expect(rrs, isNotNull);
      expect(rrs!.single.name, 'tv01.local');
      expect(rrs.single.type, 1);
      expect(rrs.single.rdata, [192, 168, 1, 99]);
    });
  });

  group('Network helpers & DeviceStorageService DHCP IP reconciliation', () {
    test('validates private IPv4 and computes broadcast address', () {
      expect(LocalNetworkInfoProvider.isValidIpv4('192.168.1.42'), isTrue);
      expect(LocalNetworkInfoProvider.isValidIpv4('999.1.1.1'), isFalse);
      expect(LocalNetworkInfoProvider.isPrivateIpv4('192.168.0.15'), isTrue);
      expect(LocalNetworkInfoProvider.isPrivateIpv4('8.8.8.8'), isFalse);
      expect(
        LocalNetworkInfoProvider.computeBroadcast('192.168.1.42', '255.255.255.0'),
        '192.168.1.255',
      );
    });

    test('saves TV, updates IP when DHCP changes, persists favorites & settings', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final secure = SecureTokenStorage(store: InMemorySecureKeyValueStore());
      final storage = DeviceStorageService(
        secureStorage: secure,
        preferences: prefs,
      );

      final tv = TvDevice(
        id: 'uuid:tv-001',
        name: 'Living Room LG',
        ip: '192.168.1.10',
        port: 3001,
        platform: TvPlatform.lgWebOs,
        manufacturer: 'LG Electronics',
        macAddress: 'AA:BB:CC:11:22:33',
        udn: 'uuid:tv-001',
        isPaired: true,
      );

      await storage.saveDevice(tv);
      await storage.setLastConnectedDeviceId(tv.id);
      await secure.saveAuthToken(tv.id, 'secret-client-key');

      // Simulate DHCP lease changing TV IP to 192.168.1.77
      final relocated = await storage.updateDeviceIpIfMatched(
        tv.copyWith(ip: '192.168.1.77'),
      );
      expect(relocated, isNotNull);
      expect(relocated!.ip, '192.168.1.77');

      final last = await storage.getLastConnectedDevice();
      expect(last!.ip, '192.168.1.77');

      await storage.toggleFavoriteApp(tv.id, 'netflix');
      expect(await storage.getFavoriteAppIds(tv.id), contains('netflix'));

      await storage.saveSettings(
        const AppSettings(hapticFeedback: false, discoveryTimeoutSeconds: 10),
      );
      final loadedSettings = await storage.loadSettings();
      expect(loadedSettings.hapticFeedback, isFalse);
      expect(loadedSettings.discoveryTimeoutSeconds, 10);

      await storage.removeSavedDevice(tv.id);
      expect(await storage.getSavedDevices(), isEmpty);
      expect(await secure.getAuthToken(tv.id), isNull);
    });
  });
}
