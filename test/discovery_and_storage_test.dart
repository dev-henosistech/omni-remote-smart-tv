import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_tv_remote/core/utils/network_info.dart';
import 'package:smart_tv_remote/core/utils/x509_cert_generator.dart';
import 'package:smart_tv_remote/models/tv_platform.dart';
import 'package:smart_tv_remote/services/network/mdns_discovery.dart';
import 'package:smart_tv_remote/services/network/ssdp_discovery.dart';

void main() {
  group('SSDP / UPnP packet builder & XML parser', () {
    test('builds valid M-SEARCH packet and parses Samsung, Panasonic, and DLNA XML', () {
      final packet = SsdpDiscovery.buildMSearchPacket(
        searchTarget: 'urn:dial-multiscreen-org:service:dial:1',
      );
      expect(packet, contains('M-SEARCH * HTTP/1.1'));
      expect(packet, contains('HOST: 239.255.255.250:1900'));
      expect(packet, contains('MAN: "ssdp:discover"'));

      final samsungResp = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.50:9197/dmr\r\n'
        'ST: urn:samsung.com:device:RemoteControlReceiver:1\r\n'
        'USN: uuid:1111-2222::urn:samsung.com:device:RemoteControlReceiver:1\r\n\r\n',
        '192.168.1.50',
      )!;
      final samsung = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: '''
<root><device>
  <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
  <friendlyName>Living Room Samsung Frame</friendlyName>
  <manufacturer>Samsung Electronics</manufacturer>
  <modelName>QN65LS03B</modelName>
  <UDN>uuid:1111-2222</UDN>
</device></root>
''',
        ip: '192.168.1.50',
        ssdpResponse: samsungResp,
      );
      expect(samsung?.platform, TvPlatform.samsungTizen);
      expect(samsung?.port, 8002);

      final panasonicResp = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.60:55000/nrc/ddd.xml\r\n'
        'ST: urn:panasonic-com:service:p00NetworkControl:1\r\n\r\n',
        '192.168.1.60',
      )!;
      final panasonic = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: '''
<root><device>
  <friendlyName>VIERA 55</friendlyName>
  <manufacturer>Panasonic</manufacturer>
  <serviceList><service>
    <serviceType>urn:panasonic-com:service:p00NetworkControl:1</serviceType>
    <controlURL>/nrc/control_0</controlURL>
  </service></serviceList>
</device></root>
''',
        ip: '192.168.1.60',
        ssdpResponse: panasonicResp,
      );
      expect(panasonic?.platform, TvPlatform.panasonicViera);
      expect(panasonic?.port, 55000);

      final dlnaResp = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\r\n'
        'LOCATION: http://192.168.1.70:38400/description.xml\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',
        '192.168.1.70',
      )!;
      final dlna = SsdpDiscovery.parseUpnpDescriptionXml(
        xmlBody: '''
<root><device>
  <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
  <friendlyName>Hisense TV</friendlyName>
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
''',
        ip: '192.168.1.70',
        ssdpResponse: dlnaResp,
      );
      expect(dlna?.platform, TvPlatform.dlnaUpnp);
      expect(
        dlna?.extraMetadata['renderingControlUrl'],
        'http://192.168.1.70:38400/upnp/control/RenderingControl1',
      );
    });
  });

  group('mDNS DNS-SD packet codec & network helpers', () {
    test('encodes PTR query and parses raw DNS A record', () {
      final query = MdnsDiscovery.buildPtrQuery('_androidtvremote2._tcp.local');
      expect(query.length, greaterThan(20));
      expect(query[5], 1);

      final builder = BytesBuilder()
        ..add([0, 0, 0x84, 0x00, 0, 0, 0, 1, 0, 0, 0, 0])
        ..add([4, ...utf8.encode('tv01'), 5, ...utf8.encode('local'), 0])
        ..add([0, 1, 0, 1, 0, 0, 0, 120, 0, 4])
        ..add([192, 168, 1, 99]);

      final rrs = MdnsDiscovery.parseDnsPacket(builder.toBytes());
      expect(rrs, isNotNull);
      expect(rrs!.single.name, 'tv01.local');
      expect(rrs.single.rdata, [192, 168, 1, 99]);
    });

    test('validates IPv4, private ranges, broadcast, and X.509 RSA cert generation', () {
      expect(LocalNetworkInfoProvider.isValidIpv4('192.168.1.42'), isTrue);
      expect(LocalNetworkInfoProvider.isValidIpv4('999.1.1.1'), isFalse);
      expect(LocalNetworkInfoProvider.isPrivateIpv4('192.168.0.15'), isTrue);
      expect(LocalNetworkInfoProvider.isPrivateIpv4('8.8.8.8'), isFalse);
      expect(
        LocalNetworkInfoProvider.computeBroadcast('192.168.1.42', '255.255.255.0'),
        '192.168.1.255',
      );

      final cert = X509CertGenerator.generateSelfSigned(bitLength: 1024);
      expect(cert.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(cert.privateKeyPem, contains('BEGIN RSA PRIVATE KEY'));
      final pub = X509CertGenerator.extractRsaPublicKeyFromCertDer(
        cert.certificateDer,
      );
      expect(pub.modulusBytes.length, 128);
      expect(pub.exponentBytes, [0x01, 0x00, 0x01]);
    });
  });
}
