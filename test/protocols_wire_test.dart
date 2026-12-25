import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_tv_remote/core/errors/tv_exceptions.dart';
import 'package:smart_tv_remote/core/logging/app_logger.dart';
import 'package:smart_tv_remote/core/utils/x509_cert_generator.dart';
import 'package:smart_tv_remote/models/remote_command.dart';
import 'package:smart_tv_remote/models/tv_device.dart';
import 'package:smart_tv_remote/models/tv_platform.dart';
import 'package:smart_tv_remote/services/network/network_communication_service.dart';
import 'package:smart_tv_remote/services/protocols/android_tv_remote_v2_adapter.dart';
import 'package:smart_tv_remote/services/protocols/dlna_upnp_adapter.dart';
import 'package:smart_tv_remote/services/protocols/lg_webos_adapter.dart';
import 'package:smart_tv_remote/services/protocols/panasonic_viera_adapter.dart';
import 'package:smart_tv_remote/services/protocols/philips_jointspace_adapter.dart';
import 'package:smart_tv_remote/services/protocols/roku_ecp_adapter.dart';
import 'package:smart_tv_remote/services/protocols/samsung_tizen_adapter.dart';
import 'package:smart_tv_remote/services/protocols/sony_bravia_adapter.dart';
import 'package:smart_tv_remote/services/protocols/vizio_smartcast_adapter.dart';
import 'package:smart_tv_remote/services/storage/secure_token_storage.dart';

void main() {
  late AppLogger logger;
  late NetworkCommunicationService net;

  setUp(() {
    logger = AppLogger();
    net = NetworkCommunicationService(logger: logger);
  });

  group('Roku ECP real HTTP wire protocol', () {
    test('connects, fetches apps, sends keys, text, and launches apps', () async {
      final receivedPaths = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((req) async {
        receivedPaths.add('${req.method} ${req.uri.path}');
        if (req.uri.path == '/query/device-info') {
          req.response
            ..statusCode = 200
            ..write('''
<device-info>
  <friendly-device-name>Living Room Roku</friendly-device-name>
  <model-name>TCL 65R635</model-name>
  <vendor-name>TCL</vendor-name>
  <wifi-mac>AA:BB:CC:DD:EE:FF</wifi-mac>
  <power-mode>PowerOn</power-mode>
  <software-version>12.5.0</software-version>
</device-info>
''');
        } else if (req.uri.path == '/query/active-app') {
          req.response
            ..statusCode = 200
            ..write('<active-app><app id="837">YouTube</app></active-app>');
        } else if (req.uri.path == '/query/apps') {
          req.response
            ..statusCode = 200
            ..write('''
<apps>
  <app id="837" type="appl" version="2.22">YouTube</app>
  <app id="12" type="appl" version="5.1">Netflix</app>
</apps>
''');
        } else {
          req.response.statusCode = 200;
        }
        await req.response.close();
      });

      final adapter = RokuEcpAdapter(
        device: TvDevice(
          id: 'roku_test',
          name: 'Roku',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.roku,
          manufacturer: 'Roku',
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      await adapter.connect();
      expect(adapter.isConnected, isTrue);
      expect(adapter.device.name, 'Living Room Roku');
      expect(adapter.device.macAddress, 'AA:BB:CC:DD:EE:FF');

      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.sendText('Hi!', submitAfter: true);
      final apps = await adapter.fetchInstalledApps();
      expect(apps.length, 2);
      expect(apps.first.name, 'YouTube');
      expect(apps.first.isRunning, isTrue);

      await adapter.launchApp('12');
      expect(receivedPaths, contains('POST /keypress/VolumeUp'));
      expect(receivedPaths, contains('POST /keypress/Lit_H'));
      expect(receivedPaths, contains('POST /keypress/Lit_i'));
      expect(receivedPaths, contains('POST /keypress/Lit_!'));
      expect(receivedPaths, contains('POST /keypress/Enter'));
      expect(receivedPaths, contains('POST /launch/12'));

      // Unsupported command throws UnsupportedFeatureException
      await expectLater(
        () => adapter.sendCommand(RemoteCommand.tvGuide),
        throwsA(isA<UnsupportedFeatureException>()),
      );
    });
  });

  group('Samsung Tizen real WebSocket wire protocol', () {
    test('pairs with TV Allow token, sends remote key and base64 text', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final receivedMessages = <Map<String, dynamic>>[];

      server.listen((req) async {
        if (WebSocketTransformer.isUpgradeRequest(req)) {
          final ws = await WebSocketTransformer.upgrade(req);
          ws.add(
            jsonEncode({
              'event': 'ms.channel.connect',
              'data': {'token': '99887766', 'id': 'client-1'},
            }),
          );
          ws.listen((dynamic raw) {
            final msg = jsonDecode(raw as String) as Map<String, dynamic>;
            receivedMessages.add(msg);
            if (msg['method'] == 'ms.channel.emit' &&
                (msg['params'] as Map)['event'] == 'ed.installedApp.get') {
              ws.add(
                jsonEncode({
                  'event': 'ed.installedApp.get',
                  'data': {
                    'data': [
                      {'appId': '111299001912', 'name': 'YouTube'},
                    ],
                  },
                }),
              );
            }
          });
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });

      final adapter = SamsungTizenAdapter(
        device: TvDevice(
          id: 'samsung_test',
          name: 'Samsung QLED',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.samsungTizen,
          manufacturer: 'Samsung',
        ),
        networkService: net,
        logger: logger,
        wsPortOverride: server.port,
        restPortOverride: server.port,
      );
      addTearDown(adapter.dispose);

      final pairing = await adapter.startPairing();
      expect(pairing.completed, isTrue);
      expect(pairing.token, '99887766');
      expect(adapter.isConnected, isTrue);

      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.sendText('matrix', submitAfter: true);
      final apps = await adapter.fetchInstalledApps();
      expect(apps.single.name, 'YouTube');
      await adapter.launchApp('111299001912');

      await Future<void>.delayed(const Duration(milliseconds: 100));
      final encoded = jsonEncode(receivedMessages);
      expect(encoded, contains('KEY_VOLUP'));
      expect(encoded, contains(base64.encode(utf8.encode('matrix'))));
      expect(encoded, contains('ed.apps.launch'));
    });
  });

  group('LG webOS real SSAP + Pointer Input WebSocket protocol', () {
    test('completes PIN pairing, SSAP audio/IME, and Pointer socket commands', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final ssapUris = <String>[];
      final pointerFrames = <String>[];

      server.listen((req) async {
        if (!WebSocketTransformer.isUpgradeRequest(req)) {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(req);
        if (req.uri.path == '/pointer') {
          ws.listen((dynamic frame) {
            pointerFrames.add(frame as String);
          });
          return;
        }

        String? regId;
        ws.listen((dynamic raw) {
          final msg = jsonDecode(raw as String) as Map<String, dynamic>;
          final type = msg['type'] as String?;
          final id = msg['id']?.toString() ?? '';
          if (type == 'register') {
            regId = id;
            final payload = (msg['payload'] as Map<String, dynamic>?) ?? {};
            if (payload['client-key'] == 'lg-secret-client-key-42') {
              ws.add(
                jsonEncode({
                  'type': 'registered',
                  'id': id,
                  'payload': {'client-key': 'lg-secret-client-key-42'},
                }),
              );
            } else {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {'pairingType': 'PIN', 'returnValue': true},
                }),
              );
            }
          } else if (type == 'request') {
            final uri = msg['uri'] as String;
            ssapUris.add(uri);
            if (uri == 'ssap://pairing/setPin') {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {'returnValue': true},
                }),
              );
              ws.add(
                jsonEncode({
                  'type': 'registered',
                  'id': regId,
                  'payload': {'client-key': 'lg-secret-client-key-42'},
                }),
              );
            } else if (uri ==
                'ssap://com.webos.service.networkinput/getPointerInputSocket') {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {
                    'returnValue': true,
                    'socketPath':
                        'ws://${server.address.address}:${server.port}/pointer',
                  },
                }),
              );
            } else if (uri == 'ssap://audio/getVolume') {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {'volume': 28, 'muted': false},
                }),
              );
            } else if (uri ==
                'ssap://com.webos.applicationManager/listLaunchPoints') {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {
                    'launchPoints': [
                      {'id': 'netflix', 'title': 'Netflix'},
                    ],
                  },
                }),
              );
            } else {
              ws.add(
                jsonEncode({
                  'type': 'response',
                  'id': id,
                  'payload': {'returnValue': true},
                }),
              );
            }
          }
        });
      });

      final adapter = LgWebOsAdapter(
        device: TvDevice(
          id: 'lg_test',
          name: 'LG OLED C3',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.lgWebOs,
          manufacturer: 'LG Electronics',
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      // Step 1: Full PIN pairing flow
      final pinPrompt = await adapter.startPairing(preferPin: true);
      expect(pinPrompt.completed, isFalse);
      expect(pinPrompt.pinLength, 8);
      final paired = await adapter.submitPairingCredential('12345678');
      expect(paired.completed, isTrue);
      expect(paired.token, 'lg-secret-client-key-42');

      // Step 2: Reconnect using saved client-key without re-pairing
      await adapter.connect(
        authToken: paired.token,
        preferSecure: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(adapter.isConnected, isTrue);
      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.sendCommand(RemoteCommand.dpadUp);
      await adapter.sendPointerMove(12, -8);
      await adapter.sendPointerClick();
      await adapter.sendScroll(0, -15);
      await adapter.sendText('interstellar', submitAfter: true);
      final apps = await adapter.fetchInstalledApps();
      expect(apps.single.name, 'Netflix');
      await adapter.launchApp('netflix');

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ssapUris, contains('ssap://audio/volumeUp'));
      expect(ssapUris, contains('ssap://com.webos.service.ime/insertText'));
      expect(ssapUris, contains('ssap://com.webos.service.ime/sendEnterKey'));
      expect(ssapUris, contains('ssap://system.launcher/launch'));
      expect(pointerFrames, contains('type:button\nname:UP\n\n'));
      expect(pointerFrames, contains('type:move\ndx:12\ndy:-8\ndown:0\n\n'));
      expect(pointerFrames, contains('type:click\n\n'));
      expect(pointerFrames, contains('type:scroll\ndx:0\ndy:-15\n\n'));
    });
  });

  group('Android TV Remote Protocol v2 real mTLS + Protobuf', () {
    test('generates X.509 RSA cert, completes 4-step hex PIN pairing & remote key injection over TLS', () async {
      final serverCert = X509CertGenerator.generateSelfSigned(
        commonName: 'TestAndroidTV',
        bitLength: 1024,
      );
      final serverCtx = SecurityContext(withTrustedRoots: false)
        ..useCertificateChainBytes(utf8.encode(serverCert.certificatePem))
        ..usePrivateKeyBytes(utf8.encode(serverCert.privateKeyPem));

      final secureStore = SecureTokenStorage(
        store: InMemorySecureKeyValueStore(),
      );
      // Pre-generate fast 1024-bit cert or let standard 2048-bit cert generate
      final clientCert = await secureStore.getOrCreateAndroidTvCertificate();

      // Compute valid 6-hex PIN for nonce [0xAB, 0xCD]
      final nonce = Uint8List.fromList([0xAB, 0xCD]);
      final expectedAlpha = X509CertGenerator.computeAndroidTvPairingSecret(
        clientCertDer: clientCert.certificateDer,
        serverCertDer: serverCert.certificateDer,
        pinNonceBytes: nonce,
      );
      final validPin = [expectedAlpha[0], nonce[0], nonce[1]]
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join();

      // Pairing TLS server (port 6467 equivalent)
      final pairingServer = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        serverCtx,
      );
      addTearDown(pairingServer.close);

      pairingServer.listen((socket) {
        var step = 0;
        final buf = <int>[];
        socket.listen((chunk) {
          buf.addAll(chunk);
          while (buf.isNotEmpty) {
            final len = buf.first;
            if (buf.length < 1 + len) break;
            buf.removeRange(0, 1 + len);
            step++;
            if (step == 1) {
              // PairingRequestAck (field 11)
              _writeProtoFrame(socket, [0x08, 0x02, 0x10, 0xC8, 0x01, 0x5A, 0x00]);
            } else if (step == 2) {
              // PairingOption (field 20)
              _writeProtoFrame(socket, [0x08, 0x02, 0x10, 0xC8, 0x01, 0xA2, 0x01, 0x00]);
            } else if (step == 3) {
              // PairingConfigurationAck (field 31)
              _writeProtoFrame(socket, [0x08, 0x02, 0x10, 0xC8, 0x01, 0xFA, 0x01, 0x00]);
            } else if (step == 4) {
              // PairingSecretAck (field 41)
              _writeProtoFrame(socket, [0x08, 0x02, 0x10, 0xC8, 0x01, 0xCA, 0x02, 0x00]);
            }
          }
        });
      });

      // Remote Control TLS server (port 6466 equivalent)
      final remoteServer = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        serverCtx,
      );
      addTearDown(remoteServer.close);

      final receivedRemoteFrames = <Uint8List>[];
      remoteServer.listen((socket) {
        // Send RemoteConfigure (field 1) to start handshake
        _writeProtoFrame(socket, [0x0A, 0x02, 0x08, 0x01]);
        var stage = 0;
        final buf = <int>[];
        socket.listen((chunk) {
          buf.addAll(chunk);
          while (buf.isNotEmpty) {
            final len = buf.first;
            if (buf.length < 1 + len) break;
            final payload = Uint8List.fromList(buf.sublist(1, 1 + len));
            buf.removeRange(0, 1 + len);
            receivedRemoteFrames.add(payload);
            stage++;
            if (stage == 1) {
              // Send RemoteSetActive (field 2)
              _writeProtoFrame(socket, [0x12, 0x02, 0x08, 0x01]);
            }
          }
        });
      });

      final adapter = AndroidTvRemoteV2Adapter(
        device: TvDevice(
          id: 'atv_test',
          name: 'Google TV Streamer',
          ip: InternetAddress.loopbackIPv4.address,
          port: remoteServer.port,
          platform: TvPlatform.androidTv,
          manufacturer: 'Google',
        ),
        networkService: net,
        secureStorage: secureStore,
        logger: logger,
        pairingPortOverride: pairingServer.port,
        remotePortOverride: remoteServer.port,
      );
      addTearDown(adapter.dispose);

      // Start pairing -> waits for 6-hex PIN
      final startRes = await adapter.startPairing();
      expect(startRes.completed, isFalse);
      expect(startRes.isHexPin, isTrue);
      expect(startRes.pinLength, 6);

      // Invalid PIN must be rejected before succeeding
      await expectLater(
        () => adapter.submitPairingCredential('000000'),
        throwsA(isA<PairingRejectedException>()),
      );

      // Valid cryptographic PIN completes pairing & connects remote TLS session!
      final doneRes = await adapter.submitPairingCredential(validPin);
      expect(doneRes.completed, isTrue);
      expect(doneRes.token, isNotNull);
      expect(adapter.isConnected, isTrue);

      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.launchApp('https://www.youtube.com');
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Verify Configure + SetActive + KeyInject + AppLinkLaunch frames arrived
      expect(receivedRemoteFrames.length, greaterThanOrEqualTo(4));
    });
  });

  group('Sony Bravia real JSON-RPC & IRCC-IP SOAP protocol', () {
    test('authenticates with PIN cookie, sends IRCC SOAP and launches app', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final receivedSoap = <String>[];

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        if (req.uri.path == '/sony/accessControl') {
          final auth = req.headers.value('authorization');
          if (auth == null) {
            req.response.statusCode = 401;
          } else {
            req.response
              ..statusCode = 200
              ..headers.set('set-cookie', 'auth=sony_cookie_123; Path=/');
          }
        } else if (req.uri.path == '/sony/system') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'result': [
                {'status': 'active'},
              ],
            }));
        } else if (req.uri.path == '/sony/audio') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'result': [
                [
                  {'volume': 32, 'maxVolume': 100, 'mute': false},
                ],
              ],
            }));
        } else if (req.uri.path == '/sony/IRCC') {
          receivedSoap.add(body);
          req.response.statusCode = 200;
        } else if (req.uri.path == '/sony/appControl') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'result': [
                [
                  {'title': 'YouTube', 'uri': 'sony://youtube'},
                ],
              ],
            }));
        }
        await req.response.close();
      });

      final adapter = SonyBraviaAdapter(
        device: TvDevice(
          id: 'sony_test',
          name: 'Sony Bravia XR',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.sonyBravia,
          manufacturer: 'Sony',
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      final step1 = await adapter.startPairing(preferPin: true);
      expect(step1.completed, isFalse);
      expect(step1.pinLength, 4);

      final step2 = await adapter.submitPairingCredential('1234');
      expect(step2.completed, isTrue);
      expect(step2.token, 'cookie:auth=sony_cookie_123');
      expect(adapter.isConnected, isTrue);

      await adapter.sendCommand(RemoteCommand.volumeUp);
      final apps = await adapter.fetchInstalledApps();
      expect(apps.single.name, 'YouTube');
      expect(receivedSoap.single, contains('AAAAAQAAAAEAAAASAw=='));
    });
  });

  group('Panasonic Viera real NRC SOAP + RenderingControl protocol', () {
    test('verifies /nrc/ddd.xml, reads volume, sends NRC keys, text, and launches apps', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final soapBodies = <String>[];

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        if (req.uri.path == '/nrc/ddd.xml') {
          req.response
            ..statusCode = 200
            ..write('''
<root><device>
  <friendlyName>Panasonic VIERA 55</friendlyName>
  <manufacturer>Panasonic</manufacturer>
  <modelName>TH-55GX650</modelName>
</device></root>
''');
        } else if (req.uri.path == '/dmr/control_0') {
          if (body.contains('GetVolume')) {
            req.response
              ..statusCode = 200
              ..write('<CurrentVolume>35</CurrentVolume>');
          } else {
            req.response
              ..statusCode = 200
              ..write('<CurrentMute>0</CurrentMute>');
          }
        } else if (req.uri.path == '/nrc/control_0') {
          soapBodies.add(body);
          if (body.contains('X_GetAppList')) {
            req.response
              ..statusCode = 200
              ..write(
                "<X_AppList>'vc_app'product_id=0010000200000001'Netflix'0'</X_AppList>",
              );
          } else {
            req.response.statusCode = 200;
          }
        }
        await req.response.close();
      });

      final adapter = PanasonicVieraAdapter(
        device: TvDevice(
          id: 'panasonic_test',
          name: 'Panasonic',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.panasonicViera,
          manufacturer: 'Panasonic',
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      await adapter.connect();
      expect(adapter.isConnected, isTrue);
      expect(adapter.device.name, 'Panasonic VIERA 55');

      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.sendText('news', submitAfter: true);
      final apps = await adapter.fetchInstalledApps();
      expect(apps.single.name, 'Netflix');
      await adapter.launchApp('0010000200000001');

      final joined = soapBodies.join('\n');
      expect(joined, contains('NRC_VOLUP-ONOFF'));
      expect(joined, contains('<X_String>news</X_String>'));
      expect(joined, contains('NRC_ENTER-ONOFF'));
      expect(joined, contains('product_id=0010000200000001'));
    });
  });

  group('Vizio SmartCast real REST PIN pairing & key commands', () {
    test('completes 4-digit PIN pairing and dispatches key_command and app launch', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final received = <String>[];

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        received.add('${req.method} ${req.uri.path} $body');
        if (req.uri.path == '/pairing/start') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'STATUS': {'RESULT': 'SUCCESS'},
              'ITEM': {'PAIRING_REQ_TOKEN': 771122},
            }));
        } else if (req.uri.path == '/pairing/pair') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'STATUS': {'RESULT': 'SUCCESS'},
              'ITEM': {'AUTH_TOKEN': 'VIZIO_AUTH_999'},
            }));
        } else if (req.uri.path == '/state/device/power_mode') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'STATUS': {'RESULT': 'SUCCESS'},
              'ITEMS': [
                {'VALUE': 1},
              ],
            }));
        } else {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({'STATUS': {'RESULT': 'SUCCESS'}}));
        }
        await req.response.close();
      });

      final adapter = VizioSmartCastAdapter(
        device: TvDevice(
          id: 'vizio_test',
          name: 'Vizio M-Series',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.vizioSmartCast,
          manufacturer: 'Vizio',
        ),
        networkService: net,
        logger: logger,
        useHttpForTesting: true,
      );
      addTearDown(adapter.dispose);

      final p1 = await adapter.startPairing();
      expect(p1.completed, isFalse);
      expect(p1.pinLength, 4);

      final p2 = await adapter.submitPairingCredential('4321');
      expect(p2.completed, isTrue);
      expect(p2.token, 'VIZIO_AUTH_999');

      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.launchApp('5:1');
      final all = received.join('\n');
      expect(all, contains('"CODESET":5,"CODE":1'));
      expect(all, contains('"APP_ID":"1","NAME_SPACE":5'));
    });
  });

  group('Philips JointSpace real REST protocol', () {
    test('connects to /1/system, reads volume, and sends /1/input/key', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final keysSent = <String>[];

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        if (req.uri.path == '/1/system') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({'name': 'Philips Ambilight', 'model': '55OLED807'}));
        } else if (req.uri.path == '/1/audio/volume') {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({'current': 22, 'max': 60, 'muted': false}));
        } else if (req.uri.path == '/1/input/key') {
          keysSent.add(body);
          req.response.statusCode = 200;
        }
        await req.response.close();
      });

      final adapter = PhilipsJointSpaceAdapter(
        device: TvDevice(
          id: 'philips_test',
          name: 'Philips',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.philipsJointSpace,
          manufacturer: 'Philips',
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      await adapter.connect();
      expect(adapter.isConnected, isTrue);
      expect(adapter.device.name, 'Philips Ambilight');
      await adapter.sendCommand(RemoteCommand.dpadUp);
      expect(keysSent.single, contains('CursorUp'));
    });
  });

  group('Universal UPnP / DLNA MediaRenderer SOAP protocol', () {
    test('controls volume, mute, and playback and rejects unsupported D-Pad keys', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final actions = <String>[];

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        final action = req.headers.value('soapaction') ?? '';
        actions.add('$action|$body');
        if (action.contains('GetVolume')) {
          req.response
            ..statusCode = 200
            ..write('<CurrentVolume>25</CurrentVolume>');
        } else if (action.contains('GetMute')) {
          req.response
            ..statusCode = 200
            ..write('<CurrentMute>0</CurrentMute>');
        } else {
          req.response.statusCode = 200;
        }
        await req.response.close();
      });

      final base = 'http://${server.address.address}:${server.port}';
      final adapter = DlnaUpnpAdapter(
        device: TvDevice(
          id: 'dlna_test',
          name: 'Hisense Smart TV',
          ip: server.address.address,
          port: server.port,
          platform: TvPlatform.dlnaUpnp,
          manufacturer: 'Hisense',
          extraMetadata: {
            'renderingControlUrl': '$base/upnp/RenderingControl',
            'avTransportUrl': '$base/upnp/AVTransport',
          },
        ),
        networkService: net,
        logger: logger,
      );
      addTearDown(adapter.dispose);

      await adapter.connect();
      await adapter.sendCommand(RemoteCommand.volumeUp);
      await adapter.sendCommand(RemoteCommand.muteToggle);
      await adapter.sendCommand(RemoteCommand.pause);

      final log = actions.join('\n');
      expect(log, contains('<DesiredVolume>28</DesiredVolume>'));
      expect(log, contains('<DesiredMute>1</DesiredMute>'));
      expect(log, contains('AVTransport:1#Pause'));

      await expectLater(
        () => adapter.sendCommand(RemoteCommand.dpadUp),
        throwsA(isA<UnsupportedFeatureException>()),
      );
    });
  });
}

void _writeProtoFrame(SecureSocket socket, List<int> payload) {
  socket.add([payload.length, ...payload]);
}
