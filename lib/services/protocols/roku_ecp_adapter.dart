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
import '../../models/tv_input_source.dart';
import '../network/network_communication_service.dart';
import 'tv_protocol_adapter.dart';

/// Real Roku External Control Protocol (ECP) adapter over local HTTP port 8060.
///
/// Reference: Roku External Control Protocol (ECP) specification:
/// - `GET /query/device-info`
/// - `GET /query/apps`, `GET /query/active-app`, `GET /query/icon/<id>`
/// - `POST /keypress/<key>` (including `Lit_<url-encoded-utf8-char>`)
/// - `POST /launch/<appId>`
class RokuEcpAdapter extends TvProtocolAdapter {
  RokuEcpAdapter({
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

  @override
  TvDevice get device => _device;

  int get _port =>
      _device.port > 0 ? _device.port : AppConstants.rokuEcpPort;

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
    TvCapability.powerOnNetwork,
    TvCapability.powerOnWol,
    TvCapability.volumeControl,
    TvCapability.channelControl,
    TvCapability.dpadNavigation,
    TvCapability.mediaControls,
    TvCapability.inputSource,
    TvCapability.inputSourceList,
    TvCapability.infoButton,
    TvCapability.voiceSearch,
    TvCapability.touchpadSwipe,
    TvCapability.textInput,
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
  };

  Uri _ecpUri(String path, [Map<String, String>? queryParams]) =>
      Uri.http('${_device.ip}:$_port', path, queryParams);

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    final sw = Stopwatch()..start();
    final resp = await networkService.httpGet(
      _ecpUri('/query/device-info'),
      timeout: AppConstants.defaultConnectTimeout,
    );
    sw.stop();

    if (resp.statusCode == 403) {
      throw const PairingRejectedException(
        'Roku rejected local ECP access (HTTP 403).',
        recoveryHint:
            'On your Roku TV, go to Settings > System > Advanced system settings > Control by mobile apps > Network access and select "Permissive" or "Default".',
      );
    }
    if (resp.statusCode != 200 || !resp.body.contains('<device-info>')) {
      throw TvConnectionException(
        'Device at ${_device.ip}:$_port did not return a valid Roku ECP response (HTTP ${resp.statusCode}).',
      );
    }

    final doc = XmlDocument.parse(resp.body);
    String tag(String name) =>
        doc.findAllElements(name).firstOrNull?.innerText.trim() ?? '';

    final powerMode = tag('power-mode');
    final friendlyName = tag('user-device-name').isNotEmpty
        ? tag('user-device-name')
        : tag('friendly-device-name');
    final mac = tag('wifi-mac').isNotEmpty
        ? tag('wifi-mac')
        : tag('ethernet-mac');

    _device = _device.copyWith(
      name: friendlyName.isNotEmpty ? friendlyName : _device.name,
      modelName: tag('model-name').isNotEmpty
          ? tag('model-name')
          : _device.modelName,
      macAddress: mac.isNotEmpty ? mac : _device.macAddress,
      osVersion: tag('software-version').isNotEmpty
          ? tag('software-version')
          : _device.osVersion,
      isPaired: true,
    );

    _connected = true;
    logger.info('RokuECP', 'Connected to ${_device.name} at ${_device.ip}:$_port');

    final activeApp = await _fetchActiveAppName();
    _telemetryController.add(
      TvLiveTelemetry(
        isPoweredOn: powerMode.toLowerCase() == 'poweron',
        activeAppName: activeApp,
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
          'Roku ECP operates directly on your local Wi-Fi network without a PIN.',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    return startPairing();
  }

  @override
  Future<void> cancelPairing() async {}

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Roku device.');
    }

    if (command == RemoteCommand.powerOn && _device.hasValidMac) {
      // Send WoL first in case the Roku TV is in deep standby, then ECP PowerOn.
      try {
        await networkService.sendWakeOnLan(_device.macAddress!);
      } catch (_) {}
    }

    final key = _mapCommandToRokuKey(command);
    if (key == null) {
      throw UnsupportedFeatureException(
        'Roku ECP does not support "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    final resp = await networkService.httpPost(
      _ecpUri('/keypress/$key'),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode == 403) {
      throw const CommandExecutionException(
        'Roku blocked remote command (HTTP 403). Enable "Control by mobile apps" in Roku settings.',
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Roku ECP rejected key "$key" (HTTP ${resp.statusCode}).',
      );
    }
    logger.debug('RokuECP', 'Sent keypress/$key');
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Roku device.');
    }
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      final encoded = Uri.encodeComponent(char);
      final resp = await networkService.httpPost(
        _ecpUri('/keypress/Lit_$encoded'),
        timeout: AppConstants.defaultCommandTimeout,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw CommandExecutionException(
          'Failed sending character "$char" to Roku (HTTP ${resp.statusCode}).',
        );
      }
    }
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
    logger.debug('RokuECP', 'Sent ${text.length} character(s) via Lit_ ECP');
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!_connected) return const <TvApp>[];
    final resp = await networkService.httpGet(
      _ecpUri('/query/apps'),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode != 200) return const <TvApp>[];

    final activeName = await _fetchActiveAppName();
    final doc = XmlDocument.parse(resp.body);
    final apps = <TvApp>[];
    for (final elem in doc.findAllElements('app')) {
      final id = elem.getAttribute('id') ?? '';
      final name = elem.innerText.trim();
      if (id.isEmpty || name.isEmpty) continue;
      apps.add(
        TvApp(
          id: id,
          name: name,
          version: elem.getAttribute('version'),
          iconUrl: _ecpUri('/query/icon/$id').toString(),
          isRunning: activeName != null && activeName == name,
        ),
      );
    }
    return apps;
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Roku device.');
    }
    final resp = await networkService.httpPost(
      _ecpUri('/launch/$appId'),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Failed to launch Roku app $appId (HTTP ${resp.statusCode}).',
      );
    }
    logger.info('RokuECP', 'Launched app $appId');
  }

  @override
  Future<int?> measureLatencyMs() async {
    final sw = Stopwatch()..start();
    try {
      final resp = await networkService.httpGet(
        _ecpUri('/query/active-app'),
        timeout: const Duration(seconds: 2),
      );
      sw.stop();
      if (resp.statusCode == 200) {
        final active = _parseActiveApp(resp.body);
        _telemetryController.add(
          TvLiveTelemetry(
            activeAppName: active,
            latencyMs: sw.elapsedMilliseconds,
            lastUpdated: DateTime.now(),
          ),
        );
        return sw.elapsedMilliseconds;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchActiveAppName() async {
    try {
      final resp = await networkService.httpGet(
        _ecpUri('/query/active-app'),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode == 200) {
        return _parseActiveApp(resp.body);
      }
    } catch (_) {}
    return null;
  }

  String? _parseActiveApp(String xml) {
    try {
      final doc = XmlDocument.parse(xml);
      final app = doc.findAllElements('app').firstOrNull;
      final text = app?.innerText.trim();
      return (text != null && text.isNotEmpty) ? text : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<TvInputSource>> fetchInputSources() async => const [
    TvInputSource(id: 'InputHDMI1', label: 'HDMI 1'),
    TvInputSource(id: 'InputHDMI2', label: 'HDMI 2'),
    TvInputSource(id: 'InputHDMI3', label: 'HDMI 3'),
    TvInputSource(id: 'InputHDMI4', label: 'HDMI 4'),
    TvInputSource(id: 'InputTuner', label: 'Live TV / Antenna'),
    TvInputSource(id: 'InputAV1', label: 'AV Input'),
  ];

  @override
  Future<void> selectInputSource(String inputId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Roku device.');
    }
    final resp = await networkService.httpPost(
      _ecpUri('/keypress/$inputId'),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Failed switching Roku input to $inputId (HTTP ${resp.statusCode}).',
      );
    }
  }

  String? _mapCommandToRokuKey(RemoteCommand cmd) {
    switch (cmd) {
      case RemoteCommand.powerToggle:
        return 'Power';
      case RemoteCommand.powerOn:
        return 'PowerOn';
      case RemoteCommand.powerOff:
        return 'PowerOff';
      case RemoteCommand.volumeUp:
        return 'VolumeUp';
      case RemoteCommand.volumeDown:
        return 'VolumeDown';
      case RemoteCommand.muteToggle:
        return 'VolumeMute';
      case RemoteCommand.channelUp:
        return 'ChannelUp';
      case RemoteCommand.channelDown:
        return 'ChannelDown';
      case RemoteCommand.dpadUp:
        return 'Up';
      case RemoteCommand.dpadDown:
        return 'Down';
      case RemoteCommand.dpadLeft:
        return 'Left';
      case RemoteCommand.dpadRight:
        return 'Right';
      case RemoteCommand.select:
        return 'Select';
      case RemoteCommand.back:
        return 'Back';
      case RemoteCommand.home:
        return 'Home';
      case RemoteCommand.menu:
      case RemoteCommand.info:
        return 'Info';
      case RemoteCommand.settings:
        return 'Home';
      case RemoteCommand.play:
      case RemoteCommand.pause:
      case RemoteCommand.playPause:
        return 'Play';
      case RemoteCommand.stop:
        return 'Back';
      case RemoteCommand.rewind:
        return 'Rev';
      case RemoteCommand.fastForward:
        return 'Fwd';
      case RemoteCommand.previous:
        return 'InstantReplay';
      case RemoteCommand.next:
        return 'Fwd';
      case RemoteCommand.inputSource:
        return 'InputHDMI1';
      case RemoteCommand.voiceSearch:
        return 'Search';
      case RemoteCommand.backspace:
        return 'Backspace';
      case RemoteCommand.enter:
        return 'Enter';
      case RemoteCommand.digit0:
        return 'Lit_0';
      case RemoteCommand.digit1:
        return 'Lit_1';
      case RemoteCommand.digit2:
        return 'Lit_2';
      case RemoteCommand.digit3:
        return 'Lit_3';
      case RemoteCommand.digit4:
        return 'Lit_4';
      case RemoteCommand.digit5:
        return 'Lit_5';
      case RemoteCommand.digit6:
        return 'Lit_6';
      case RemoteCommand.digit7:
        return 'Lit_7';
      case RemoteCommand.digit8:
        return 'Lit_8';
      case RemoteCommand.digit9:
        return 'Lit_9';
      case RemoteCommand.colorRed:
      case RemoteCommand.colorGreen:
      case RemoteCommand.colorYellow:
      case RemoteCommand.colorBlue:
      case RemoteCommand.tvGuide:
      case RemoteCommand.subtitles:
        return null;
    }
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
