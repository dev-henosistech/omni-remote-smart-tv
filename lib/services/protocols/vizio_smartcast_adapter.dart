import 'dart:async';
import 'dart:convert';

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

/// Real Vizio SmartCast local-network REST API adapter (HTTPS port 7345/9000):
/// - `PUT /pairing/start` -> displays 4-digit PIN & returns `PAIRING_REQ_TOKEN`
/// - `PUT /pairing/pair` -> exchanges PIN for permanent `AUTH_TOKEN`
/// - `PUT /key_command/` -> sends `(CODESET, CODE)` key events with `AUTH` header
/// - `PUT /app/launch` -> launches SmartCast apps (`APP_ID`, `NAME_SPACE`)
/// - `GET /state/device/power_mode` -> checks live power status
class VizioSmartCastAdapter extends TvProtocolAdapter {
  VizioSmartCastAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool _connected = false;
  String? _authToken;
  int? _pairingReqToken;

  static const String _clientDeviceId = 'omniremote_vizio_1';

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  int get _port =>
      _device.port > 0 ? _device.port : AppConstants.vizioSmartCastPort;

  @override
  TvDevice get device => _device;

  @override
  bool get isConnected => _connected && _authToken != null;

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
    TvCapability.numericKeypad,
    TvCapability.dpadNavigation,
    TvCapability.mediaControls,
    TvCapability.inputSource,
    TvCapability.infoButton,
    TvCapability.subtitles,
    TvCapability.touchpadSwipe,
    TvCapability.launchApps,
    TvCapability.pinPairing,
  };

  Uri _uri(String path) => Uri.https('${_device.ip}:$_port', path);

  Map<String, String> _headers() => {
    'Content-Type': 'application/json',
    if (_authToken != null && _authToken!.isNotEmpty) 'AUTH': _authToken!,
  };

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    if (authToken == null || authToken.isEmpty) {
      throw const PairingRequiredException(
        'Vizio SmartCast TV requires 4-digit PIN pairing before remote control.',
        requiresPin: true,
        recoveryHint:
            'Start pairing to display the 4-digit PIN at the top of your Vizio TV screen.',
      );
    }

    _authToken = authToken;
    final sw = Stopwatch()..start();
    final resp = await networkService.httpGet(
      _uri('/state/device/power_mode'),
      headers: _headers(),
      timeout: AppConstants.defaultConnectTimeout,
    );
    sw.stop();

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const PairingRequiredException(
        'Vizio TV rejected the stored AUTH token. Please pair again.',
        requiresPin: true,
      );
    }
    if (resp.statusCode != 200) {
      throw TvConnectionException(
        'Vizio SmartCast returned HTTP ${resp.statusCode}.',
      );
    }

    bool? isOn;
    try {
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final items = json['ITEMS'] as List<dynamic>?;
      final first = items?.firstOrNull as Map<String, dynamic>?;
      final val = first?['VALUE'];
      if (val is num) isOn = val == 1;
    } catch (_) {}

    _connected = true;
    logger.info('Vizio', 'Connected to ${_device.name} at ${_device.ip}:$_port');
    _telemetryController.add(
      TvLiveTelemetry(
        isPoweredOn: isOn,
        latencyMs: sw.elapsedMilliseconds,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    final resp = await networkService.httpPut(
      _uri('/pairing/start'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'DEVICE_ID': _clientDeviceId,
        'DEVICE_NAME': AppConstants.clientDisplayName,
      }),
      timeout: AppConstants.defaultConnectTimeout,
    );

    if (resp.statusCode != 200) {
      throw TvConnectionException(
        'Failed to start Vizio SmartCast pairing (HTTP ${resp.statusCode}).',
      );
    }

    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final item = json['ITEM'] as Map<String, dynamic>?;
    final reqToken = (item?['PAIRING_REQ_TOKEN'] as num?)?.toInt();
    if (reqToken == null) {
      throw const PairingRejectedException(
        'Vizio TV did not return a PAIRING_REQ_TOKEN. Ensure the TV is powered on.',
      );
    }
    _pairingReqToken = reqToken;

    return const PairingResult(
      completed: false,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.awaitingUserInput,
      pinLength: 4,
      isHexPin: false,
      instructions:
          'Enter the 4-digit PIN displayed at the top of your Vizio SmartCast TV screen.',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    final pin = credential.trim();
    if (_pairingReqToken == null) {
      throw const TvConnectionException(
        'Vizio pairing session expired. Restart pairing.',
      );
    }
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      throw const PairingRejectedException(
        'Vizio pairing PIN must be 4 numeric digits.',
      );
    }

    final resp = await networkService.httpPut(
      _uri('/pairing/pair'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'DEVICE_ID': _clientDeviceId,
        'CHALLENGE_TYPE': 1,
        'RESPONSE_VALUE': pin,
        'PAIRING_REQ_TOKEN': _pairingReqToken,
      }),
      timeout: AppConstants.defaultConnectTimeout,
    );

    if (resp.statusCode != 200) {
      throw const PairingRejectedException(
        'Vizio TV rejected the PIN. Verify the 4 digits shown on screen.',
      );
    }
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final status = (json['STATUS'] as Map<String, dynamic>?)?['RESULT']
        ?.toString()
        .toUpperCase();
    final token = (json['ITEM'] as Map<String, dynamic>?)?['AUTH_TOKEN']
        ?.toString();
    if (status != 'SUCCESS' || token == null || token.isEmpty) {
      throw const PairingRejectedException(
        'Vizio TV did not accept the PIN. Please retry.',
      );
    }

    await connect(authToken: token);
    return PairingResult(
      completed: true,
      token: token,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.succeeded,
      instructions: 'Paired with Vizio SmartCast TV.',
    );
  }

  @override
  Future<void> cancelPairing() async {
    _pairingReqToken = null;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn && !isConnected && _device.hasValidMac) {
      await networkService.sendWakeOnLan(_device.macAddress!);
      return;
    }
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Vizio SmartCast TV.');
    }

    final key = _vizioKeys[command];
    if (key == null) {
      throw UnsupportedFeatureException(
        'Vizio SmartCast local API does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    final resp = await networkService.httpPut(
      _uri('/key_command/'),
      headers: _headers(),
      body: jsonEncode({
        'KEYLIST': [
          {
            'CODESET': key.codeset,
            'CODE': key.code,
            'ACTION': 'KEYPRESS',
          },
        ],
      }),
      timeout: AppConstants.defaultCommandTimeout,
    );

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Vizio key_command failed (HTTP ${resp.statusCode}).',
      );
    }
    logger.debug('Vizio', 'Sent codeset=${key.codeset} code=${key.code}');
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) {
    throw UnsupportedFeatureException(
      'Vizio SmartCast REST API does not expose a generic keyboard text endpoint.',
      featureName: 'Text Input',
      platformName: _device.platform.displayName,
    );
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async =>
      TvApp.platformQuickShortcuts(_device.platform);

  @override
  Future<void> launchApp(String appId) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Vizio SmartCast TV.');
    }
    // Format: "<namespace>:<appId>" (e.g. "5:1" for YouTube, "3:1" for Netflix)
    final parts = appId.split(':');
    final ns = parts.length == 2 ? (int.tryParse(parts[0]) ?? 2) : 2;
    final id = parts.length == 2 ? parts[1] : appId;

    final resp = await networkService.httpPut(
      _uri('/app/launch'),
      headers: _headers(),
      body: jsonEncode({
        'VALUE': {'APP_ID': id, 'NAME_SPACE': ns, 'MESSAGE': null},
      }),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Failed launching Vizio app $appId (HTTP ${resp.statusCode}).',
      );
    }
  }

  @override
  Future<int?> measureLatencyMs() async {
    final sw = Stopwatch()..start();
    try {
      final resp = await networkService.httpGet(
        _uri('/state/device/power_mode'),
        headers: _headers(),
        timeout: const Duration(seconds: 2),
      );
      sw.stop();
      if (resp.statusCode == 200) {
        _telemetryController.add(
          TvLiveTelemetry(
            latencyMs: sw.elapsedMilliseconds,
            lastUpdated: DateTime.now(),
          ),
        );
        return sw.elapsedMilliseconds;
      }
    } catch (_) {}
    return null;
  }

  static const Map<RemoteCommand, ({int codeset, int code})> _vizioKeys = {
    RemoteCommand.powerToggle: (codeset: 11, code: 2),
    RemoteCommand.powerOn: (codeset: 11, code: 1),
    RemoteCommand.powerOff: (codeset: 11, code: 0),
    RemoteCommand.volumeUp: (codeset: 5, code: 1),
    RemoteCommand.volumeDown: (codeset: 5, code: 0),
    RemoteCommand.muteToggle: (codeset: 5, code: 4),
    RemoteCommand.channelUp: (codeset: 8, code: 1),
    RemoteCommand.channelDown: (codeset: 8, code: 0),
    RemoteCommand.dpadUp: (codeset: 3, code: 8),
    RemoteCommand.dpadDown: (codeset: 3, code: 0),
    RemoteCommand.dpadLeft: (codeset: 3, code: 1),
    RemoteCommand.dpadRight: (codeset: 3, code: 7),
    RemoteCommand.select: (codeset: 3, code: 2),
    RemoteCommand.enter: (codeset: 3, code: 2),
    RemoteCommand.back: (codeset: 4, code: 0),
    RemoteCommand.home: (codeset: 4, code: 3),
    RemoteCommand.menu: (codeset: 4, code: 8),
    RemoteCommand.settings: (codeset: 4, code: 8),
    RemoteCommand.play: (codeset: 2, code: 3),
    RemoteCommand.pause: (codeset: 2, code: 2),
    RemoteCommand.playPause: (codeset: 2, code: 3),
    RemoteCommand.rewind: (codeset: 2, code: 1),
    RemoteCommand.fastForward: (codeset: 2, code: 0),
    RemoteCommand.inputSource: (codeset: 7, code: 1),
    RemoteCommand.info: (codeset: 4, code: 6),
    RemoteCommand.subtitles: (codeset: 4, code: 4),
    RemoteCommand.digit0: (codeset: 0, code: 48),
    RemoteCommand.digit1: (codeset: 0, code: 49),
    RemoteCommand.digit2: (codeset: 0, code: 50),
    RemoteCommand.digit3: (codeset: 0, code: 51),
    RemoteCommand.digit4: (codeset: 0, code: 52),
    RemoteCommand.digit5: (codeset: 0, code: 53),
    RemoteCommand.digit6: (codeset: 0, code: 54),
    RemoteCommand.digit7: (codeset: 0, code: 55),
    RemoteCommand.digit8: (codeset: 0, code: 56),
    RemoteCommand.digit9: (codeset: 0, code: 57),
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
