import 'dart:async';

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

/// Real Panasonic Viera Smart TV local-network adapter implementing the
/// documented Panasonic Network Remote Control (NRC) SOAP protocol on HTTP
/// port `55000`:
/// - `/nrc/ddd.xml` (device verification)
/// - `/nrc/control_0` (`X_SendKey`, `X_SendString`, `X_GetAppList`, `X_LaunchApp`)
/// - `/dmr/control_0` (`RenderingControl:1` `GetVolume`, `GetMute`)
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
    TvCapability.channelControl,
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
  };

  Uri _uri(String path) => Uri.http('${_device.ip}:$_port', path);

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    final sw = Stopwatch()..start();
    // Verify Panasonic NRC endpoint is reachable (try /nrc/ddd.xml or RenderingControl GetVolume)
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
      // Fallback probe directly against RenderingControl GetVolume
      final vol = await _fetchVolume();
      if (vol != null) {
        verified = true;
      }
    }

    if (!verified) {
      final tcp = await networkService.probeTcpPort(_device.ip, _port);
      if (tcp == null) {
        throw TvConnectionException(
          'Unable to reach Panasonic Viera TV at ${_device.ip}:$_port.',
          recoveryHint:
              'On your Panasonic TV, enable Menu > Network > TV Remote App Settings > TV Remote (ON) and Networked Standby (ON).',
        );
      }
    }
    sw.stop();

    _connected = true;
    logger.info(
      'Panasonic',
      'Connected to ${_device.name} at ${_device.ip}:$_port',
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
  Future<PairingResult> submitPairingCredential(String credential) =>
      startPairing();

  @override
  Future<void> cancelPairing() async {}

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  Future<HttpResponseData> _sendSoap({
    required String path,
    required String service,
    required String action,
    required String innerXml,
  }) async {
    final envelope =
        '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:$action xmlns:u="$service">$innerXml</u:$action></s:Body>'
        '</s:Envelope>';

    final resp = await networkService.httpPost(
      _uri(path),
      headers: {
        'Content-Type': 'text/xml; charset="utf-8"',
        'SOAPACTION': '"$service#$action"',
      },
      body: envelope,
      timeout: AppConstants.defaultCommandTimeout,
    );

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const PairingRejectedException(
        'Panasonic TV rejected unencrypted NRC command (HTTP 401/403).',
        recoveryHint:
            'On newer Panasonic models with PIN encryption enabled, check TV Remote App Settings or connect via Android TV mode if your Panasonic runs Google TV.',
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
      final volResp = await _sendSoap(
        path: '/dmr/control_0',
        service: _rcService,
        action: 'GetVolume',
        innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
      );
      final volDoc = XmlDocument.parse(volResp.body);
      final volVal = int.tryParse(
        volDoc.findAllElements('CurrentVolume').firstOrNull?.innerText.trim() ??
            '',
      );

      bool? muted;
      try {
        final muteResp = await _sendSoap(
          path: '/dmr/control_0',
          service: _rcService,
          action: 'GetMute',
          innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
        );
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
      } catch (_) {}

      return (volume: volVal, muted: muted);
    } catch (_) {
      return null;
    }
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

    await _sendSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: 'X_SendKey',
      innerXml: '<X_KeyEvent>$key</X_KeyEvent>',
    );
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
    await _sendSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: 'X_SendString',
      innerXml: '<X_String>$escaped</X_String>',
    );
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
    logger.debug('Panasonic', 'Sent text via X_SendString (${text.length} chars)');
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!_connected) return const <TvApp>[];
    try {
      final resp = await _sendSoap(
        path: '/nrc/control_0',
        service: _nrcService,
        action: 'X_GetAppList',
        innerXml: '',
      );
      final doc = XmlDocument.parse(resp.body);
      final rawList =
          doc.findAllElements('X_AppList').firstOrNull?.innerText ?? '';
      if (rawList.isEmpty) {
        return TvApp.platformQuickShortcuts(_device.platform);
      }
      // Panasonic X_AppList format: `'vc_app'product_id=0010000200000001'Netflix'...'`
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
    await _sendSoap(
      path: '/nrc/control_0',
      service: _nrcService,
      action: 'X_LaunchApp',
      innerXml:
          '<X_AppType>vc_app</X_AppType>'
          '<X_LaunchKeyword>${_escapeXml(keyword)}</X_LaunchKeyword>',
    );
    logger.info('Panasonic', 'Launched app $keyword');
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
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
