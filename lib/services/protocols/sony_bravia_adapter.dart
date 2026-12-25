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
import '../../models/tv_input_source.dart';
import '../network/network_communication_service.dart';
import 'tv_protocol_adapter.dart';

/// Real Sony Bravia local network adapter using Sony JSON-RPC (`/sony/system`,
/// `/sony/audio`, `/sony/appControl`, `/sony/accessControl`) and IRCC-IP SOAP
/// (`/sony/IRCC`) with either PIN-based cookie auth or Pre-Shared Key (PSK).
class SonyBraviaAdapter extends TvProtocolAdapter {
  SonyBraviaAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool _connected = false;
  String? _authCredential; // Stored as "psk:<key>" or "cookie:<cookieValue>"
  bool _isMuted = false;
  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  int get _port =>
      _device.port > 0 ? _device.port : AppConstants.sonyBraviaPort;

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
    TvCapability.powerOnNetwork,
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
    TvCapability.inputSourceList,
    TvCapability.tvGuide,
    TvCapability.infoButton,
    TvCapability.subtitles,
    TvCapability.touchpadSwipe,
    TvCapability.textInput,
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
    TvCapability.pinPairing,
    TvCapability.preSharedKeyAuth,
  };

  Uri _sonyUri(String path) => Uri.http('${_device.ip}:$_port', path);

  Map<String, String> _authHeaders({String contentType = 'application/json'}) {
    final headers = <String, String>{'Content-Type': contentType};
    final cred = _authCredential;
    if (cred != null) {
      if (cred.startsWith('psk:')) {
        headers['X-Auth-PSK'] = cred.substring(4);
      } else if (cred.startsWith('cookie:')) {
        headers['Cookie'] = cred.substring(7);
      }
    }
    return headers;
  }

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    if (authToken == null || authToken.isEmpty) {
      throw const PairingRequiredException(
        'Sony Bravia requires PIN pairing or a Pre-Shared Key (PSK).',
        requiresPin: true,
        requiresPreSharedKey: true,
        recoveryHint:
            'Pair with the 4-digit PIN displayed on your TV or enter your TV\'s Pre-Shared Key (Settings > Network > Home Network > IP Control).',
      );
    }

    _authCredential = authToken;
    final sw = Stopwatch()..start();
    final resp = await _jsonRpc('/sony/system', 'getPowerStatus', const []);
    sw.stop();

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw const PairingRejectedException(
        'Sony Bravia rejected the stored authentication credential.',
      );
    }
    if (resp.statusCode != 200) {
      throw TvConnectionException(
        'Sony Bravia returned HTTP ${resp.statusCode}.',
      );
    }

    _connected = true;
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final result = json['result'] as List<dynamic>?;
    final powerStatus = (result != null && result.isNotEmpty)
        ? (result.first as Map<String, dynamic>)['status']?.toString()
        : null;
    _telemetryController.add(
      TvLiveTelemetry(
        isPoweredOn: powerStatus == 'active',
        latencyMs: sw.elapsedMilliseconds,
        lastUpdated: DateTime.now(),
      ),
    );
    unawaited(_fetchVolumeInfo());
    logger.info('SonyBravia', 'Connected to ${_device.name} at ${_device.ip}');
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    if (!preferPin) {
      return const PairingResult(
        completed: false,
        method: PairingMethod.preSharedKey,
        nextStage: PairingStage.awaitingUserInput,
        pinLength: 16,
        instructions:
            'Enter the Pre-Shared Key configured on your Sony Bravia TV (Settings > Network > Home Network > IP Control > Pre-Shared Key).',
      );
    }

    // Trigger PIN display via /sony/accessControl actRegister
    final body = jsonEncode({
      'method': 'actRegister',
      'params': [
        {
          'clientid': 'OmniRemote:1',
          'nickname': AppConstants.clientDisplayName,
          'level': 'private',
        },
        [
          {'value': 'yes', 'function': 'WOL'},
        ],
      ],
      'id': 1,
      'version': '1.0',
    });

    final resp = await networkService.httpPost(
      _sonyUri('/sony/accessControl'),
      headers: {'Content-Type': 'application/json'},
      body: body,
      timeout: AppConstants.defaultConnectTimeout,
    );

    if (resp.statusCode == 200) {
      final cookie = resp.headers['set-cookie'];
      if (cookie != null && cookie.isNotEmpty) {
        final token = 'cookie:${cookie.split(';').first}';
        await connect(authToken: token);
        return PairingResult(
          completed: true,
          token: token,
          method: PairingMethod.pinEntry,
          nextStage: PairingStage.succeeded,
          instructions: 'Paired with Sony Bravia.',
        );
      }
    }

    // HTTP 401 is expected on step 1: it triggers the 4-digit PIN popup on the TV!
    return const PairingResult(
      completed: false,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.awaitingUserInput,
      pinLength: 4,
      isHexPin: false,
      instructions:
          'Enter the 4-digit PIN displayed on your Sony Bravia screen (or enter your Pre-Shared Key prefixed with "psk:").',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    final trimmed = credential.trim();
    if (trimmed.isEmpty) {
      throw const PairingRejectedException('Please enter a PIN or Pre-Shared Key.');
    }

    // Direct Pre-Shared Key mode if user enters "psk:<key>" or non-4-digit key
    if (trimmed.startsWith('psk:') ||
        !RegExp(r'^\d{4}$').hasMatch(trimmed)) {
      final psk = trimmed.startsWith('psk:') ? trimmed.substring(4) : trimmed;
      final token = 'psk:$psk';
      await connect(authToken: token);
      return PairingResult(
        completed: true,
        token: token,
        method: PairingMethod.preSharedKey,
        nextStage: PairingStage.succeeded,
        instructions: 'Authorized Sony Bravia with Pre-Shared Key.',
      );
    }

    // Complete PIN registration using HTTP Basic Auth ":<pin>"
    final basicAuth = base64.encode(utf8.encode(':$trimmed'));
    final body = jsonEncode({
      'method': 'actRegister',
      'params': [
        {
          'clientid': 'OmniRemote:1',
          'nickname': AppConstants.clientDisplayName,
          'level': 'private',
        },
        [
          {'value': 'yes', 'function': 'WOL'},
        ],
      ],
      'id': 2,
      'version': '1.0',
    });

    final resp = await networkService.httpPost(
      _sonyUri('/sony/accessControl'),
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Basic $basicAuth',
      },
      body: body,
      timeout: AppConstants.defaultConnectTimeout,
    );

    if (resp.statusCode != 200) {
      throw const PairingRejectedException(
        'Sony Bravia rejected the PIN. Verify the 4 digits shown on screen.',
      );
    }
    final cookie = resp.headers['set-cookie'];
    if (cookie == null || cookie.isEmpty) {
      throw const PairingRejectedException(
        'Sony Bravia did not return an auth cookie after PIN verification.',
      );
    }

    final token = 'cookie:${cookie.split(';').first}';
    await connect(authToken: token);
    return PairingResult(
      completed: true,
      token: token,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.succeeded,
      instructions: 'Paired with Sony Bravia.',
    );
  }

  @override
  Future<void> cancelPairing() async {}

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  Future<HttpResponseData> _jsonRpc(
    String path,
    String method,
    List<dynamic> params, {
    String version = '1.0',
  }) {
    return networkService.httpPost(
      _sonyUri(path),
      headers: _authHeaders(),
      body: jsonEncode({
        'method': method,
        'id': 1,
        'params': params,
        'version': version,
      }),
      timeout: AppConstants.defaultCommandTimeout,
    );
  }

  Future<void> _sendIrcc(String irccCode) async {
    final soap =
        '<?xml version="1.0"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:X_SendIRCC xmlns:u="urn:schemas-sony-com:service:IRCC:1">'
        '<IRCCCode>$irccCode</IRCCCode>'
        '</u:X_SendIRCC></s:Body></s:Envelope>';

    final headers = _authHeaders(contentType: 'text/xml; charset=UTF-8')
      ..['SOAPACTION'] = '"urn:schemas-sony-com:service:IRCC:1#X_SendIRCC"';

    final resp = await networkService.httpPost(
      _sonyUri('/sony/IRCC'),
      headers: headers,
      body: soap,
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Sony IRCC command failed (HTTP ${resp.statusCode}).',
      );
    }
  }

  Future<void> _fetchVolumeInfo() async {
    try {
      final resp = await _jsonRpc(
        '/sony/audio',
        'getVolumeInformation',
        const [],
      );
      if (resp.statusCode == 200) {
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        final outer = json['result'] as List<dynamic>?;
        final speakers = outer?.firstOrNull as List<dynamic>?;
        final info = speakers?.firstOrNull as Map<String, dynamic>?;
        if (info != null) {
          _isMuted = info['mute'] as bool? ?? _isMuted;
          _telemetryController.add(
            TvLiveTelemetry(
              volumeLevel: (info['volume'] as num?)?.toInt(),
              maxVolume: (info['maxVolume'] as num?)?.toInt() ?? 100,
              isMuted: _isMuted,
              lastUpdated: DateTime.now(),
            ),
          );
        }
      }
    } catch (_) {}
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn) {
      if (_device.hasValidMac) {
        try {
          await networkService.sendWakeOnLan(_device.macAddress!);
        } catch (_) {}
      }
      await _jsonRpc('/sony/system', 'setPowerStatus', [
        {'status': true},
      ]);
      return;
    }

    if (!_connected) {
      throw const TvConnectionException('Not connected to Sony Bravia.');
    }

    if (command == RemoteCommand.powerOff) {
      await _jsonRpc('/sony/system', 'setPowerStatus', [
        {'status': false},
      ]);
      return;
    }
    if (command == RemoteCommand.muteToggle) {
      _isMuted = !_isMuted;
      await _jsonRpc('/sony/audio', 'setAudioMute', [
        {'status': _isMuted},
      ]);
      return;
    }

    final ircc = _irccCodes[command];
    if (ircc == null) {
      throw UnsupportedFeatureException(
        'Sony Bravia IRCC-IP does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }
    await _sendIrcc(ircc);
    if (command == RemoteCommand.volumeUp ||
        command == RemoteCommand.volumeDown) {
      unawaited(_fetchVolumeInfo());
    }
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Sony Bravia.');
    }
    final resp = await _jsonRpc(
      '/sony/appControl',
      'setTextForm',
      [
        {'text': text},
      ],
      version: '1.1',
    );
    if (resp.statusCode != 200) {
      throw CommandExecutionException(
        'Sony Bravia setTextForm failed (HTTP ${resp.statusCode}).',
      );
    }
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!_connected) return const <TvApp>[];
    final resp = await _jsonRpc(
      '/sony/appControl',
      'getApplicationList',
      const [],
    );
    if (resp.statusCode != 200) return const <TvApp>[];
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final outer = json['result'] as List<dynamic>?;
    final list = outer?.firstOrNull as List<dynamic>? ?? <dynamic>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(
          (m) => TvApp(
            id: m['uri']?.toString() ?? '',
            name: m['title']?.toString() ?? '',
            iconUrl: m['icon']?.toString(),
          ),
        )
        .where((a) => a.id.isNotEmpty && a.name.isNotEmpty)
        .toList();
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Sony Bravia.');
    }
    final resp = await _jsonRpc('/sony/appControl', 'setActiveApp', [
      {'uri': appId},
    ]);
    if (resp.statusCode != 200) {
      throw CommandExecutionException(
        'Sony Bravia setActiveApp failed (HTTP ${resp.statusCode}).',
      );
    }
  }

  @override
  Future<int?> measureLatencyMs() async {
    final sw = Stopwatch()..start();
    try {
      final resp = await _jsonRpc('/sony/system', 'getPowerStatus', const []);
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

  @override
  Future<void> setVolume(int level) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Sony Bravia.');
    }
    final clamped = level.clamp(0, 100);
    await _jsonRpc('/sony/audio', 'setAudioVolume', [
      {'target': 'speaker', 'volume': clamped.toString()},
    ]);
    _telemetryController.add(
      TvLiveTelemetry(
        volumeLevel: clamped,
        maxVolume: 100,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  @override
  Future<List<TvInputSource>> fetchInputSources() async {
    if (!_connected) return const <TvInputSource>[];
    try {
      final resp = await _jsonRpc(
        '/sony/avContent',
        'getCurrentExternalInputsStatus',
        const [],
      );
      if (resp.statusCode != 200) return const <TvInputSource>[];
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final outer = json['result'] as List<dynamic>?;
      final list = outer?.firstOrNull as List<dynamic>? ?? const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(
            (m) => TvInputSource(
              id: m['uri']?.toString() ?? '',
              label: m['label']?.toString().isNotEmpty == true
                  ? '${m['title']} (${m['label']})'
                  : (m['title']?.toString() ?? 'Input'),
              isActive: m['connection'] == true,
            ),
          )
          .where((i) => i.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const <TvInputSource>[];
    }
  }

  @override
  Future<void> selectInputSource(String inputId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Sony Bravia.');
    }
    await _jsonRpc('/sony/avContent', 'setPlayContent', [
      {'uri': inputId},
    ]);
  }

  // Standard Sony Bravia IRCC-IP codes
  static const Map<RemoteCommand, String> _irccCodes = {
    RemoteCommand.powerToggle: 'AAAAAQAAAAEAAAAVAw==',
    RemoteCommand.volumeUp: 'AAAAAQAAAAEAAAASAw==',
    RemoteCommand.volumeDown: 'AAAAAQAAAAEAAAATAw==',
    RemoteCommand.channelUp: 'AAAAAQAAAAEAAAAQAw==',
    RemoteCommand.channelDown: 'AAAAAQAAAAEAAAARAw==',
    RemoteCommand.dpadUp: 'AAAAAQAAAAEAAAB0Aw==',
    RemoteCommand.dpadDown: 'AAAAAQAAAAEAAAB1Aw==',
    RemoteCommand.dpadLeft: 'AAAAAQAAAAEAAAA0Aw==',
    RemoteCommand.dpadRight: 'AAAAAQAAAAEAAAAzAw==',
    RemoteCommand.select: 'AAAAAQAAAAEAAABlAw==',
    RemoteCommand.enter: 'AAAAAQAAAAEAAABlAw==',
    RemoteCommand.back: 'AAAAAgAAAJcAAAAjAw==',
    RemoteCommand.home: 'AAAAAQAAAAEAAABgAw==',
    RemoteCommand.menu: 'AAAAAgAAAJcAAAA2Aw==',
    RemoteCommand.settings: 'AAAAAgAAAJcAAAA2Aw==',
    RemoteCommand.play: 'AAAAAgAAAJcAAAAaAw==',
    RemoteCommand.pause: 'AAAAAgAAAJcAAAAZAw==',
    RemoteCommand.playPause: 'AAAAAgAAAJcAAAAaAw==',
    RemoteCommand.stop: 'AAAAAgAAAJcAAAAYAw==',
    RemoteCommand.rewind: 'AAAAAgAAAJcAAAAbAw==',
    RemoteCommand.fastForward: 'AAAAAgAAAJcAAAAcAw==',
    RemoteCommand.previous: 'AAAAAgAAAJcAAAA8Aw==',
    RemoteCommand.next: 'AAAAAgAAAJcAAAA9Aw==',
    RemoteCommand.inputSource: 'AAAAAQAAAAEAAAAlAw==',
    RemoteCommand.tvGuide: 'AAAAAgAAAKQAAABbAw==',
    RemoteCommand.info: 'AAAAAQAAAAEAAAA6Aw==',
    RemoteCommand.subtitles: 'AAAAAgAAAJcAAAAoAw==',
    RemoteCommand.digit0: 'AAAAAQAAAAEAAAAJAw==',
    RemoteCommand.digit1: 'AAAAAQAAAAEAAAAAAw==',
    RemoteCommand.digit2: 'AAAAAQAAAAEAAAABAw==',
    RemoteCommand.digit3: 'AAAAAQAAAAEAAAACAw==',
    RemoteCommand.digit4: 'AAAAAQAAAAEAAAADAw==',
    RemoteCommand.digit5: 'AAAAAQAAAAEAAAAEAw==',
    RemoteCommand.digit6: 'AAAAAQAAAAEAAAAFAw==',
    RemoteCommand.digit7: 'AAAAAQAAAAEAAAAGAw==',
    RemoteCommand.digit8: 'AAAAAQAAAAEAAAAHAw==',
    RemoteCommand.digit9: 'AAAAAQAAAAEAAAAIAw==',
    RemoteCommand.colorRed: 'AAAAAgAAAJcAAAAlAw==',
    RemoteCommand.colorGreen: 'AAAAAgAAAJcAAAAmAw==',
    RemoteCommand.colorYellow: 'AAAAAgAAAJcAAAAnAw==',
    RemoteCommand.colorBlue: 'AAAAAgAAAJcAAAAkAw==',
    RemoteCommand.backspace: 'AAAAAgAAAJcAAAAjAw==',
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
