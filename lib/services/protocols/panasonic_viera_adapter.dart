import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:xml/xml.dart';

import '../../core/constants/app_constants.dart';
import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';
import '../../models/connection_state.dart';
import '../../models/pairing_session.dart';
import '../../models/remote_command.dart';
import '../../models/tv_app.dart';
import '../../models/tv_capability.dart';
import '../../models/tv_device.dart';
import '../network/network_communication_service.dart';
import 'tv_protocol_adapter.dart';

/// Real Panasonic Viera Smart TV local-network adapter supporting BOTH:
/// - **Classic Viera NRC SOAP** (`http://<ip>:55000/nrc/control_0`)
/// - **2018+ Encrypted Viera NRC** (`X_DisplayPinCode` -> `X_RequestAuth` ->
///   AES-128-CBC + HMAC-SHA256 `X_EncryptedCommand` with persisted `appId:encKey`)
/// - **UPnP RenderingControl** (`/dmr/control_0`: `GetVolume`, `SetVolume`, `GetMute`)
class PanasonicVieraAdapter extends TvProtocolAdapter {
  PanasonicVieraAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool _connected = false;
  bool _usesEncryption = false;

  // Encrypted Viera v2 session state
  String? _appId;
  String? _encKeyB64;
  Uint8List? _iv;
  Uint8List? _aesKey;
  Uint8List? _hmacKey;
  String? _sessionId;
  int _sessionSeq = 1;
  Uint8List? _pendingChallenge;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  static const String _nrcService =
      'urn:panasonic-com:service:p00NetworkControl:1';
  static const String _rcService =
      'urn:schemas-upnp-org:service:RenderingControl:1';

  int get _port =>
      _device.port > 0 ? _device.port : AppConstants.panasonicVieraPort;

  @override
  TvDevice get device => _device;

  @override
  bool get isConnected => _connected;

  @override
  Stream<TvLiveTelemetry> get telemetryStream => _telemetryController.stream;

  @override
  Stream<String> get unexpectedDisconnectStream =>
      _disconnectController.stream;

  @override
  Set<TvCapability> get capabilities => const {
    TvCapability.powerOff,
    TvCapability.powerOnWol,
    TvCapability.volumeControl,
    TvCapability.volumeFeedback,
    TvCapability.volumeAbsolute,
    TvCapability.channelControl,
    TvCapability.numericKeypad,
    TvCapability.colorKeys,
    TvCapability.dpadNavigation,
    TvCapability.mediaControls,
    TvCapability.inputSource,
    TvCapability.tvGuide,
    TvCapability.infoButton,
    TvCapability.subtitles,
    TvCapability.touchpadSwipe,
    TvCapability.textInput,
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
    TvCapability.pinPairing,
  };

  Uri _uri(String path) => Uri.http('${_device.ip}:$_port', path);

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    final sw = Stopwatch()..start();

    // Load previously paired encrypted credentials if saved ("appId|encKeyB64")
    if (authToken != null && authToken.contains('|')) {
      final parts = authToken.split('|');
      if (parts.length == 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
        _appId = parts[0];
        _encKeyB64 = parts[1];
        _deriveSessionKeysFromEncKey(_encKeyB64!);
        _usesEncryption = true;
      }
    }

    bool verified = false;
    try {
      final resp = await networkService.httpGet(
        _uri('/nrc/ddd.xml'),
        timeout: AppConstants.defaultConnectTimeout,
      );
      if (resp.statusCode == 200 && resp.body.contains('<device>')) {
        verified = true;
        final doc = XmlDocument.parse(resp.body);
        String tag(String name) =>
            doc.findAllElements(name).firstOrNull?.innerText.trim() ?? '';
        final friendly = tag('friendlyName');
        final model = tag('modelName');
        _device = _device.copyWith(
          name: friendly.isNotEmpty ? friendly : _device.name,
          modelName: model.isNotEmpty ? model : _device.modelName,
          isPaired: true,
        );
      }
    } catch (_) {}

    if (!verified) {
      final tcp = await networkService.probeTcpPort(_device.ip, _port);
      if (tcp == null) {
        throw TvConnectionException(
          'Unable to reach Panasonic Viera TV at ${_device.ip}:$_port.',
          recoveryHint:
              'On your Panasonic TV, enable Menu > Network > TV Remote App Settings > TV Remote (ON) and Powered On by Apps (ON).',
        );
      }
    }

    // If encrypted credentials exist, establish a fresh encrypted session ID
    if (_usesEncryption && _appId != null) {
      await _requestEncryptedSessionId();
    } else {
      // Probe if this Panasonic TV enforces 2018+ PIN encryption (X_GetEncryptSessionId returns 200/401/500)
      try {
        final probe = await _rawSoap(
          path: '/nrc/control_0',
          service: _nrcService,
          action: 'X_GetAppList',
          innerXml: '',
        );
        if (probe.statusCode == 401 || probe.statusCode == 403) {
          throw const PairingRequiredException(
            'This Panasonic Viera TV requires 4-digit PIN pairing.',
            requiresPin: true,
            recoveryHint:
                'Tap Pair to display the 4-digit PIN code on your Panasonic TV screen.',
          );
        }
      } on PairingRequiredException {
        rethrow;
      } catch (_) {}
    }

    sw.stop();
    _connected = true;
    logger.info(
      'Panasonic',
      'Connected to ${_device.name} at ${_device.ip}:$_port (encrypted=$_usesEncryption)',
    );
    final vol = await _fetchVolume();
    _telemetryController.add(
      TvLiveTelemetry(
        isPoweredOn: true,
        volumeLevel: vol?.volume,
        maxVolume: 100,
        isMuted: vol?.muted,
        latencyMs: sw.elapsedMilliseconds,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    // Attempt Panasonic 2018+ X_DisplayPinCode first
    try {
      final resp = await _rawSoap(
        path: '/nrc/control_0',
        service: _nrcService,
        action: 'X_DisplayPinCode',
        innerXml: '<X_DeviceName>${AppConstants.appName}</X_DeviceName>',
      );
      if (resp.statusCode == 200 && resp.body.contains('X_ChallengeKey')) {
        final doc = XmlDocument.parse(resp.body);
        final challengeB64 = doc
            .findAllElements('X_ChallengeKey')
            .firstOrNull
            ?.innerText
            .trim();
        if (challengeB64 != null && challengeB64.isNotEmpty) {
          _pendingChallenge = Uint8List.fromList(base64.decode(challengeB64));
          return const PairingResult(
            completed: false,
            method: PairingMethod.pinEntry,
            nextStage: PairingStage.awaitingUserInput,
            pinLength: 4,
            isHexPin: false,
            instructions:
                'Enter the 4-digit PIN displayed on your Panasonic Viera TV screen.',
          );
        }
      }
    } catch (_) {}

    // Classic unencrypted Panasonic Viera model: connects directly without PIN
    await connect();
    return const PairingResult(
      completed: true,
      method: PairingMethod.none,
      nextStage: PairingStage.succeeded,
      instructions:
          'Connected to Panasonic Viera Network Remote Control over local Wi-Fi.',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    final pin = credential.trim();
    if (_pendingChallenge == null) {
      return startPairing();
    }
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      throw const PairingRejectedException(
        'Panasonic Viera PIN must be 4 numeric digits.',
      );
    }

    // Derive initial pairing AES/HMAC keys from X_ChallengeKey
    final iv = _pendingChallenge!;
    final key = _derivePanasonicKey(iv);
    final hmacKey = Uint8List.fromList([...key, ...key]);

    final encryptedPin = _encryptPayload(
      '<X_PinCode>$pin</X_PinCode>',
      key: key,
      iv: iv,
      hmacKey: hmacKey,
    );

    final resp = await _rawSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: 'X_RequestAuth',
      innerXml: '<X_AuthInfo>$encryptedPin</X_AuthInfo>',
    );

    if (resp.statusCode != 200 || !resp.body.contains('X_AuthResult')) {
      throw const PairingRejectedException(
        'Panasonic TV rejected the 4-digit PIN. Please check the code on screen.',
      );
    }

    final doc = XmlDocument.parse(resp.body);
    final authResultB64 =
        doc.findAllElements('X_AuthResult').firstOrNull?.innerText.trim() ?? '';
    final decryptedXml = _decryptPayload(authResultB64, key: key, iv: iv);
    final innerDoc = XmlDocument.parse('<root>$decryptedXml</root>');
    final appId =
        innerDoc.findAllElements('X_ApplicationId').firstOrNull?.innerText.trim() ??
        '';
    final encKey =
        innerDoc.findAllElements('X_Keyword').firstOrNull?.innerText.trim() ??
        '';

    if (appId.isEmpty || encKey.isEmpty) {
      throw const PairingRejectedException(
        'Panasonic TV returned an invalid encrypted auth response.',
      );
    }

    final combinedToken = '$appId|$encKey';
    _pendingChallenge = null;
    await connect(authToken: combinedToken);
    return PairingResult(
      completed: true,
      token: combinedToken,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.succeeded,
      instructions: 'Paired securely with Panasonic Viera TV.',
    );
  }

  @override
  Future<void> cancelPairing() async {
    _pendingChallenge = null;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  void _deriveSessionKeysFromEncKey(String encKeyB64) {
    _iv = Uint8List.fromList(base64.decode(encKeyB64));
    _aesKey = _derivePanasonicKey(_iv!);
    _hmacKey = Uint8List.fromList([..._aesKey!, ..._aesKey!]);
  }

  Future<void> _requestEncryptedSessionId() async {
    final encrypted = _encryptPayload(
      '<X_ApplicationId>$_appId</X_ApplicationId>',
      key: _aesKey!,
      iv: _iv!,
      hmacKey: _hmacKey!,
    );
    final resp = await _rawSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: 'X_GetEncryptSessionId',
      innerXml:
          '<X_ApplicationId>$_appId</X_ApplicationId>'
          '<X_EncInfo>$encrypted</X_EncInfo>',
    );
    if (resp.statusCode != 200 || !resp.body.contains('X_EncResult')) {
      throw const PairingRequiredException(
        'Panasonic encrypted session expired. Please re-pair with TV PIN.',
        requiresPin: true,
      );
    }
    final doc = XmlDocument.parse(resp.body);
    final encRes =
        doc.findAllElements('X_EncResult').firstOrNull?.innerText.trim() ?? '';
    final plain = _decryptPayload(encRes, key: _aesKey!, iv: _iv!);
    final inner = XmlDocument.parse('<root>$plain</root>');
    _sessionId =
        inner.findAllElements('X_SessionId').firstOrNull?.innerText.trim();
    _sessionSeq = 1;
  }

  /// Panasonic Viera NRC key derivation: swaps pairs of bytes inside 4-byte blocks
  /// and XORs with Panasonic's documented mask.
  static Uint8List _derivePanasonicKey(Uint8List iv) {
    const keyMask = <int>[
      0x15, 0xC9, 0x5A, 0xC2, 0xB0, 0x8A, 0xA7, 0xEB,
      0x4E, 0x22, 0x8F, 0x81, 0x1E, 0x34, 0xD0, 0x4F,
    ];
    final key = Uint8List(16);
    for (var i = 0; i < 16; i += 4) {
      key[i] = ~iv[i + 3] & 0xFF;
      key[i + 1] = ~iv[i + 2] & 0xFF;
      key[i + 2] = ~iv[i + 1] & 0xFF;
      key[i + 3] = ~iv[i] & 0xFF;
    }
    for (var i = 0; i < 16; i++) {
      key[i] ^= keyMask[i];
    }
    return key;
  }

  static String _encryptPayload(
    String plaintext, {
    required Uint8List key,
    required Uint8List iv,
    required Uint8List hmacKey,
  }) {
    final rng = Random.secure();
    final salt = Uint8List.fromList(List<int>.generate(12, (_) => rng.nextInt(256)));
    final plainBytes = utf8.encode(plaintext);
    final lenBytes = ByteData(4)..setUint32(0, plainBytes.length, Endian.big);
    final payload = Uint8List.fromList([
      ...salt,
      ...lenBytes.buffer.asUint8List(),
      ...plainBytes,
    ]);

    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    )..init(
      true,
      pc.PaddedBlockCipherParameters(
        pc.ParametersWithIV(pc.KeyParameter(key), iv),
        null,
      ),
    );

    final encrypted = cipher.process(payload);
    final sig = Hmac(sha256, hmacKey).convert(encrypted).bytes;
    return base64.encode([...encrypted, ...sig]);
  }

  static String _decryptPayload(
    String b64Ciphertext, {
    required Uint8List key,
    required Uint8List iv,
  }) {
    final raw = Uint8List.fromList(base64.decode(b64Ciphertext));
    // Strip trailing 32-byte HMAC-SHA256
    final enc = raw.length > 32 ? raw.sublist(0, raw.length - 32) : raw;
    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    )..init(
      false,
      pc.PaddedBlockCipherParameters(
        pc.ParametersWithIV(pc.KeyParameter(key), iv),
        null,
      ),
    );
    final plain = cipher.process(enc);
    if (plain.length <= 16) return '';
    return utf8.decode(plain.sublist(16), allowMalformed: true);
  }

  Future<HttpResponseData> _rawSoap({
    required String path,
    required String service,
    required String action,
    required String innerXml,
  }) {
    final envelope =
        '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:$action xmlns:u="$service">$innerXml</u:$action></s:Body>'
        '</s:Envelope>';

    return networkService.httpPost(
      _uri(path),
      headers: {
        'Content-Type': 'text/xml; charset="utf-8"',
        'SOAPACTION': '"$service#$action"',
      },
      body: envelope,
      timeout: AppConstants.defaultCommandTimeout,
    );
  }

  Future<HttpResponseData> _sendNrcCommand(
    String action,
    String innerXml,
  ) async {
    if (_usesEncryption &&
        _appId != null &&
        _sessionId != null &&
        _aesKey != null &&
        _iv != null &&
        _hmacKey != null) {
      final seq = _sessionSeq++;
      final wrapped =
          '<X_OriginalCommand>'
          '<u:$action xmlns:u="$_nrcService">$innerXml</u:$action>'
          '</X_OriginalCommand>'
          '<X_SessionId>$_sessionId</X_SessionId>'
          '<X_SequenceNumber>${seq.toString().padLeft(8, '0')}</X_SequenceNumber>';
      final encCmd = _encryptPayload(
        wrapped,
        key: _aesKey!,
        iv: _iv!,
        hmacKey: _hmacKey!,
      );
      final resp = await _rawSoap(
        path: '/nrc/control_0',
        service: _nrcService,
        action: 'X_EncryptedCommand',
        innerXml:
            '<X_ApplicationId>$_appId</X_ApplicationId>'
            '<X_EncInfo>$encCmd</X_EncInfo>',
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw CommandExecutionException(
          'Panasonic encrypted command $action failed (HTTP ${resp.statusCode}).',
        );
      }
      return resp;
    }

    final resp = await _rawSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: action,
      innerXml: innerXml,
    );
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const PairingRequiredException(
        'Panasonic TV requires 4-digit PIN pairing.',
        requiresPin: true,
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Panasonic SOAP $action failed (HTTP ${resp.statusCode}).',
      );
    }
    return resp;
  }

  Future<({int? volume, bool? muted})?> _fetchVolume() async {
    try {
      final volResp = await _rawSoap(
        path: '/dmr/control_0',
        service: _rcService,
        action: 'GetVolume',
        innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
      );
      if (volResp.statusCode != 200) return null;
      final volDoc = XmlDocument.parse(volResp.body);
      final volVal = int.tryParse(
        volDoc.findAllElements('CurrentVolume').firstOrNull?.innerText.trim() ??
            '',
      );

      bool? muted;
      try {
        final muteResp = await _rawSoap(
          path: '/dmr/control_0',
          service: _rcService,
          action: 'GetMute',
          innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
        );
        if (muteResp.statusCode == 200) {
          final muteDoc = XmlDocument.parse(muteResp.body);
          final mText =
              muteDoc
                  .findAllElements('CurrentMute')
                  .firstOrNull
                  ?.innerText
                  .trim() ??
              '';
          if (mText == '1' || mText.toLowerCase() == 'true') muted = true;
          if (mText == '0' || mText.toLowerCase() == 'false') muted = false;
        }
      } catch (_) {}

      return (volume: volVal, muted: muted);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setVolume(int level) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Panasonic Viera TV.');
    }
    final clamped = level.clamp(0, 100);
    final resp = await _rawSoap(
      path: '/dmr/control_0',
      service: _rcService,
      action: 'SetVolume',
      innerXml:
          '<InstanceID>0</InstanceID>'
          '<Channel>Master</Channel>'
          '<DesiredVolume>$clamped</DesiredVolume>',
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Panasonic SetVolume failed (HTTP ${resp.statusCode}).',
      );
    }
    _telemetryController.add(
      TvLiveTelemetry(
        volumeLevel: clamped,
        maxVolume: 100,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn) {
      if (!_device.hasValidMac) {
        throw UnsupportedFeatureException(
          'Power On for Panasonic Viera requires Wake-on-LAN ("Powered On by Apps" enabled + MAC address).',
          featureName: 'Power On (Wake-on-LAN)',
          platformName: _device.platform.displayName,
        );
      }
      await networkService.sendWakeOnLan(_device.macAddress!);
      return;
    }

    if (!_connected) {
      throw const TvConnectionException('Not connected to Panasonic Viera TV.');
    }

    final key = _nrcKeyCodes[command];
    if (key == null) {
      throw UnsupportedFeatureException(
        'Panasonic Viera NRC does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    await _sendNrcCommand('X_SendKey', '<X_KeyEvent>$key</X_KeyEvent>');
    logger.debug('Panasonic', 'Sent NRC key $key');

    if (command == RemoteCommand.volumeUp ||
        command == RemoteCommand.volumeDown ||
        command == RemoteCommand.muteToggle) {
      unawaited(
        _fetchVolume().then((v) {
          if (v != null && !_telemetryController.isClosed) {
            _telemetryController.add(
              TvLiveTelemetry(
                volumeLevel: v.volume,
                maxVolume: 100,
                isMuted: v.muted,
                lastUpdated: DateTime.now(),
              ),
            );
          }
        }),
      );
    }
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Panasonic Viera TV.');
    }
    final escaped = _escapeXml(text);
    await _sendNrcCommand('X_SendString', '<X_String>$escaped</X_String>');
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!_connected) return const <TvApp>[];
    try {
      final resp = await _sendNrcCommand('X_GetAppList', '');
      final doc = XmlDocument.parse(resp.body);
      final rawList =
          doc.findAllElements('X_AppList').firstOrNull?.innerText ?? '';
      if (rawList.isEmpty) {
        return TvApp.platformQuickShortcuts(_device.platform);
      }
      final regex = RegExp(r"product_id=([^']+)'([^']+)'");
      final apps = <TvApp>[];
      for (final m in regex.allMatches(rawList)) {
        final id = m.group(1)?.trim() ?? '';
        final name = m.group(2)?.trim() ?? '';
        if (id.isNotEmpty && name.isNotEmpty) {
          apps.add(TvApp(id: id, name: name));
        }
      }
      return apps.isNotEmpty
          ? apps
          : TvApp.platformQuickShortcuts(_device.platform);
    } catch (_) {
      return TvApp.platformQuickShortcuts(_device.platform);
    }
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Panasonic Viera TV.');
    }
    final keyword = appId.contains('product_id=')
        ? appId
        : 'product_id=$appId';
    await _sendNrcCommand(
      'X_LaunchApp',
      '<X_AppType>vc_app</X_AppType>'
          '<X_LaunchKeyword>${_escapeXml(keyword)}</X_LaunchKeyword>',
    );
  }

  @override
  Future<int?> measureLatencyMs() async {
    final ms = await networkService.probeTcpPort(_device.ip, _port);
    if (ms != null) {
      _telemetryController.add(
        TvLiveTelemetry(latencyMs: ms, lastUpdated: DateTime.now()),
      );
    }
    return ms;
  }

  static String _escapeXml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static const Map<RemoteCommand, String> _nrcKeyCodes = {
    RemoteCommand.powerToggle: 'NRC_POWER-ONOFF',
    RemoteCommand.powerOff: 'NRC_POWER-ONOFF',
    RemoteCommand.volumeUp: 'NRC_VOLUP-ONOFF',
    RemoteCommand.volumeDown: 'NRC_VOLDOWN-ONOFF',
    RemoteCommand.muteToggle: 'NRC_MUTE-ONOFF',
    RemoteCommand.channelUp: 'NRC_CH_UP-ONOFF',
    RemoteCommand.channelDown: 'NRC_CH_DOWN-ONOFF',
    RemoteCommand.dpadUp: 'NRC_UP-ONOFF',
    RemoteCommand.dpadDown: 'NRC_DOWN-ONOFF',
    RemoteCommand.dpadLeft: 'NRC_LEFT-ONOFF',
    RemoteCommand.dpadRight: 'NRC_RIGHT-ONOFF',
    RemoteCommand.select: 'NRC_ENTER-ONOFF',
    RemoteCommand.enter: 'NRC_ENTER-ONOFF',
    RemoteCommand.back: 'NRC_RETURN-ONOFF',
    RemoteCommand.backspace: 'NRC_RETURN-ONOFF',
    RemoteCommand.home: 'NRC_HOME-ONOFF',
    RemoteCommand.menu: 'NRC_MENU-ONOFF',
    RemoteCommand.settings: 'NRC_SUBMENU-ONOFF',
    RemoteCommand.play: 'NRC_PLAY-ONOFF',
    RemoteCommand.pause: 'NRC_PAUSE-ONOFF',
    RemoteCommand.playPause: 'NRC_PLAY-ONOFF',
    RemoteCommand.stop: 'NRC_STOP-ONOFF',
    RemoteCommand.rewind: 'NRC_REW-ONOFF',
    RemoteCommand.fastForward: 'NRC_FF-ONOFF',
    RemoteCommand.previous: 'NRC_SKIP_PREV-ONOFF',
    RemoteCommand.next: 'NRC_SKIP_NEXT-ONOFF',
    RemoteCommand.inputSource: 'NRC_CHG_INPUT-ONOFF',
    RemoteCommand.tvGuide: 'NRC_EPG-ONOFF',
    RemoteCommand.info: 'NRC_INFO-ONOFF',
    RemoteCommand.subtitles: 'NRC_STTL-ONOFF',
    RemoteCommand.digit0: 'NRC_D0-ONOFF',
    RemoteCommand.digit1: 'NRC_D1-ONOFF',
    RemoteCommand.digit2: 'NRC_D2-ONOFF',
    RemoteCommand.digit3: 'NRC_D3-ONOFF',
    RemoteCommand.digit4: 'NRC_D4-ONOFF',
    RemoteCommand.digit5: 'NRC_D5-ONOFF',
    RemoteCommand.digit6: 'NRC_D6-ONOFF',
    RemoteCommand.digit7: 'NRC_D7-ONOFF',
    RemoteCommand.digit8: 'NRC_D8-ONOFF',
    RemoteCommand.digit9: 'NRC_D9-ONOFF',
    RemoteCommand.colorRed: 'NRC_RED-ONOFF',
    RemoteCommand.colorGreen: 'NRC_GREEN-ONOFF',
    RemoteCommand.colorYellow: 'NRC_YELLOW-ONOFF',
    RemoteCommand.colorBlue: 'NRC_BLUE-ONOFF',
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
