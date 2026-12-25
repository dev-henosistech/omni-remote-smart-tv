import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// Real Samsung Smart TV (Tizen 2016+) adapter using the local SmartView
/// WebSocket API (`wss://<ip>:8002` with token auth, or `ws://<ip>:8001` legacy)
/// and REST device info endpoint (`http://<ip>:8001/api/v2/`).
class SamsungTizenAdapter extends TvProtocolAdapter {
  SamsungTizenAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  WebSocket? _ws;
  StreamSubscription<dynamic>? _wsSub;
  bool _connected = false;
  bool _usesTokenAuth = true;
  Completer<List<TvApp>>? _appsCompleter;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  @override
  TvDevice get device => _device;

  @override
  bool get isConnected => _connected && _ws != null;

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
    TvCapability.onScreenPromptPairing,
  };

  Uri _buildWsUri({
    required bool secure,
    required int port,
    String? token,
  }) {
    final encodedName = base64.encode(utf8.encode(AppConstants.clientDisplayName));
    final params = <String, String>{'name': encodedName};
    if (token != null && token.isNotEmpty) {
      params['token'] = token;
    }
    return Uri(
      scheme: secure ? 'wss' : 'ws',
      host: _device.ip,
      port: port,
      path: '/api/v2/channels/samsung.remote.control',
      queryParameters: params,
    );
  }

  Future<void> _fetchDeviceInfo() async {
    try {
      final resp = await networkService.httpGet(
        Uri.http('${_device.ip}:${AppConstants.samsungWsPort}', '/api/v2/'),
        timeout: const Duration(seconds: 3),
      );
      if (resp.statusCode == 200) {
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        final dev = json['device'] as Map<String, dynamic>?;
        if (dev != null) {
          _usesTokenAuth =
              (dev['TokenAuthSupport']?.toString().toLowerCase() ?? 'true') ==
              'true';
          _device = _device.copyWith(
            name: (dev['name'] as String?) ?? _device.name,
            modelName: (dev['modelName'] as String?) ?? _device.modelName,
            macAddress: (dev['wifiMac'] as String?) ?? _device.macAddress,
            osVersion: (dev['OS'] as String?) ?? _device.osVersion,
          );
          final powerState = dev['PowerState']?.toString().toLowerCase();
          if (powerState != null) {
            _telemetryController.add(
              TvLiveTelemetry(
                isPoweredOn: powerState == 'on',
                lastUpdated: DateTime.now(),
              ),
            );
          }
        }
      }
    } catch (e) {
      logger.debug('Samsung', 'Optional REST /api/v2/ info fetch failed: $e');
    }
  }

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    await disconnect();
    await _fetchDeviceInfo();

    final useSecure =
        preferSecure && (_usesTokenAuth || _device.port == AppConstants.samsungWssPort);
    final port = useSecure
        ? (_device.port == AppConstants.samsungWsPort
              ? AppConstants.samsungWssPort
              : (_device.port > 0
                    ? _device.port
                    : AppConstants.samsungWssPort))
        : AppConstants.samsungWsPort;

    // If token auth is required and we have no token yet, trigger pairing flow
    // so the UI clearly instructs the user to approve on the TV screen.
    if (useSecure && (authToken == null || authToken.isEmpty)) {
      throw const PairingRequiredException(
        'Samsung TV requires on-screen authorization before remote control.',
        recoveryHint:
            'Tap Pair and select "Allow" on the popup shown on your Samsung TV screen.',
      );
    }

    await _openAndWaitHandshake(
      secure: useSecure,
      port: port,
      token: authToken,
      timeout: AppConstants.defaultConnectTimeout,
    );
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    await disconnect();
    await _fetchDeviceInfo();

    final useSecure =
        _usesTokenAuth || _device.port == AppConstants.samsungWssPort;
    final port = useSecure
        ? AppConstants.samsungWssPort
        : AppConstants.samsungWsPort;

    logger.info(
      'Samsung',
      'Initiating TV on-screen Allow pairing on ${_device.ip}:$port',
    );
    final receivedToken = await _openAndWaitHandshake(
      secure: useSecure,
      port: port,
      token: null,
      timeout: AppConstants.defaultPairingTimeout,
    );

    return PairingResult(
      completed: true,
      token: receivedToken,
      method: PairingMethod.tvOnScreenApproval,
      nextStage: PairingStage.succeeded,
      instructions: 'Authorized on Samsung TV.',
    );
  }

  Future<String?> _openAndWaitHandshake({
    required bool secure,
    required int port,
    required String? token,
    required Duration timeout,
  }) async {
    final uri = _buildWsUri(secure: secure, port: port, token: token);
    final ws = await networkService.connectWebSocket(
      uri,
      timeout: AppConstants.defaultConnectTimeout,
    );
    _ws = ws;

    final handshakeCompleter = Completer<String?>();
    _wsSub = ws.listen(
      (dynamic raw) {
        if (raw is! String) return;
        try {
          final msg = jsonDecode(raw) as Map<String, dynamic>;
          final event = msg['event'] as String? ?? '';
          logger.debug('Samsung', 'WS event: $event');

          if (event == 'ms.channel.connect') {
            final data = msg['data'] as Map<String, dynamic>?;
            final newToken = data?['token']?.toString();
            _connected = true;
            if (!handshakeCompleter.isCompleted) {
              handshakeCompleter.complete(newToken ?? token);
            }
          } else if (event == 'ms.channel.unauthorized') {
            if (!handshakeCompleter.isCompleted) {
              handshakeCompleter.completeError(
                const PairingRejectedException(
                  'Connection was denied on the Samsung TV.',
                  recoveryHint:
                      'Check Settings > General > External Device Manager > Device Connection Manager > Device List on your Samsung TV.',
                ),
              );
            }
          } else if (event == 'ms.channel.timeOut') {
            if (!handshakeCompleter.isCompleted) {
              handshakeCompleter.completeError(
                const PairingRejectedException(
                  'Samsung TV authorization prompt timed out.',
                  recoveryHint: 'Retry pairing and press Allow on the TV within 30 seconds.',
                ),
              );
            }
          } else if (event == 'ed.installedApp.get') {
            _handleInstalledAppsPayload(msg['data']);
          }
        } catch (e) {
          logger.warn('Samsung', 'Failed to parse WS message', e);
        }
      },
      onError: (Object err) {
        if (!handshakeCompleter.isCompleted) {
          handshakeCompleter.completeError(
            TvConnectionException('Samsung WebSocket error: $err', cause: err),
          );
        } else if (_connected) {
          _connected = false;
          _disconnectController.add('Samsung TV connection lost: $err');
        }
      },
      onDone: () {
        if (!handshakeCompleter.isCompleted) {
          handshakeCompleter.completeError(
            const TvConnectionException(
              'Samsung TV closed the WebSocket before completing handshake.',
            ),
          );
        } else if (_connected) {
          _connected = false;
          _disconnectController.add('Samsung TV closed the connection.');
        }
      },
    );

    try {
      return await handshakeCompleter.future.timeout(
        timeout,
        onTimeout: () {
          throw const PairingRejectedException(
            'Timed out waiting for Samsung TV authorization.',
          );
        },
      );
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    // Samsung Tizen uses on-screen Allow prompt rather than PIN entry.
    return startPairing();
  }

  @override
  Future<void> cancelPairing() => disconnect();

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn) {
      if (!_device.hasValidMac) {
        throw UnsupportedFeatureException(
          'Power On for Samsung TV requires Wake-on-LAN with a saved MAC address.',
          featureName: 'Power On (Wake-on-LAN)',
          platformName: _device.platform.displayName,
        );
      }
      await networkService.sendWakeOnLan(_device.macAddress!);
      return;
    }

    if (!isConnected) {
      throw const TvConnectionException('Not connected to Samsung TV.');
    }

    final keyCode = _mapCommandToSamsungKey(command);
    if (keyCode == null) {
      throw UnsupportedFeatureException(
        'Samsung Tizen WebSocket API does not support "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    final payload = {
      'method': 'ms.remote.control',
      'params': {
        'Cmd': isLongPress ? 'Press' : 'Click',
        'DataOfCmd': keyCode,
        'Option': 'false',
        'TypeOfRemote': 'SendRemoteKey',
      },
    };
    _ws!.add(jsonEncode(payload));
    if (isLongPress) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
      _ws!.add(
        jsonEncode({
          'method': 'ms.remote.control',
          'params': {
            'Cmd': 'Release',
            'DataOfCmd': keyCode,
            'Option': 'false',
            'TypeOfRemote': 'SendRemoteKey',
          },
        }),
      );
    }
    logger.debug('Samsung', 'Sent $keyCode (longPress=$isLongPress)');
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Samsung TV.');
    }
    final b64 = base64.encode(utf8.encode(text));
    _ws!.add(
      jsonEncode({
        'method': 'ms.remote.control',
        'params': {
          'Cmd': b64,
          'DataOfCmd': 'base64',
          'TypeOfRemote': 'SendInputString',
        },
      }),
    );
    if (submitAfter) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      _ws!.add(
        jsonEncode({
          'method': 'ms.remote.control',
          'params': {
            'Cmd': '',
            'TypeOfRemote': 'SendInputEnd',
          },
        }),
      );
      await sendCommand(RemoteCommand.enter);
    }
    logger.debug('Samsung', 'Sent text via SendInputString (${text.length} chars)');
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!isConnected) return const <TvApp>[];
    _appsCompleter = Completer<List<TvApp>>();
    _ws!.add(
      jsonEncode({
        'method': 'ms.channel.emit',
        'params': {'event': 'ed.installedApp.get', 'to': 'host'},
      }),
    );
    try {
      return await _appsCompleter!.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => const <TvApp>[],
      );
    } finally {
      _appsCompleter = null;
    }
  }

  void _handleInstalledAppsPayload(dynamic data) {
    if (_appsCompleter == null || _appsCompleter!.isCompleted) return;
    final apps = <TvApp>[];
    final list = (data is Map ? data['data'] : data) as List<dynamic>?;
    if (list != null) {
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final id = item['appId']?.toString() ?? '';
        final name = item['name']?.toString() ?? '';
        if (id.isNotEmpty && name.isNotEmpty) {
          apps.add(TvApp(id: id, name: name));
        }
      }
    }
    _appsCompleter!.complete(apps);
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Samsung TV.');
    }
    _ws!.add(
      jsonEncode({
        'method': 'ms.channel.emit',
        'params': {
          'event': 'ed.apps.launch',
          'to': 'host',
          'data': {'appId': appId, 'action_type': 'DEEP_LINK'},
        },
      }),
    );
    logger.info('Samsung', 'Requested app launch: $appId');
  }

  @override
  Future<int?> measureLatencyMs() async {
    final port = _usesTokenAuth
        ? AppConstants.samsungWssPort
        : AppConstants.samsungWsPort;
    final ms = await networkService.probeTcpPort(_device.ip, port);
    if (ms != null) {
      _telemetryController.add(
        TvLiveTelemetry(latencyMs: ms, lastUpdated: DateTime.now()),
      );
    }
    return ms;
  }

  String? _mapCommandToSamsungKey(RemoteCommand cmd) {
    switch (cmd) {
      case RemoteCommand.powerToggle:
      case RemoteCommand.powerOff:
        return 'KEY_POWER';
      case RemoteCommand.powerOn:
        return null; // Handled via WoL
      case RemoteCommand.volumeUp:
        return 'KEY_VOLUP';
      case RemoteCommand.volumeDown:
        return 'KEY_VOLDOWN';
      case RemoteCommand.muteToggle:
        return 'KEY_MUTE';
      case RemoteCommand.channelUp:
        return 'KEY_CHUP';
      case RemoteCommand.channelDown:
        return 'KEY_CHDOWN';
      case RemoteCommand.dpadUp:
        return 'KEY_UP';
      case RemoteCommand.dpadDown:
        return 'KEY_DOWN';
      case RemoteCommand.dpadLeft:
        return 'KEY_LEFT';
      case RemoteCommand.dpadRight:
        return 'KEY_RIGHT';
      case RemoteCommand.select:
      case RemoteCommand.enter:
        return 'KEY_ENTER';
      case RemoteCommand.back:
        return 'KEY_RETURN';
      case RemoteCommand.home:
        return 'KEY_HOME';
      case RemoteCommand.menu:
        return 'KEY_MENU';
      case RemoteCommand.settings:
        return 'KEY_TOOLS';
      case RemoteCommand.play:
      case RemoteCommand.playPause:
        return 'KEY_PLAY';
      case RemoteCommand.pause:
        return 'KEY_PAUSE';
      case RemoteCommand.stop:
        return 'KEY_STOP';
      case RemoteCommand.rewind:
        return 'KEY_REWIND';
      case RemoteCommand.fastForward:
        return 'KEY_FF';
      case RemoteCommand.previous:
        return 'KEY_PREVIOUS';
      case RemoteCommand.next:
        return 'KEY_NEXT';
      case RemoteCommand.inputSource:
        return 'KEY_SOURCE';
      case RemoteCommand.tvGuide:
        return 'KEY_GUIDE';
      case RemoteCommand.info:
        return 'KEY_INFO';
      case RemoteCommand.subtitles:
        return 'KEY_CAPTION';
      case RemoteCommand.digit0:
        return 'KEY_0';
      case RemoteCommand.digit1:
        return 'KEY_1';
      case RemoteCommand.digit2:
        return 'KEY_2';
      case RemoteCommand.digit3:
        return 'KEY_3';
      case RemoteCommand.digit4:
        return 'KEY_4';
      case RemoteCommand.digit5:
        return 'KEY_5';
      case RemoteCommand.digit6:
        return 'KEY_6';
      case RemoteCommand.digit7:
        return 'KEY_7';
      case RemoteCommand.digit8:
        return 'KEY_8';
      case RemoteCommand.digit9:
        return 'KEY_9';
      case RemoteCommand.colorRed:
        return 'KEY_RED';
      case RemoteCommand.colorGreen:
        return 'KEY_GREEN';
      case RemoteCommand.colorYellow:
        return 'KEY_YELLOW';
      case RemoteCommand.colorBlue:
        return 'KEY_BLUE';
      case RemoteCommand.backspace:
        return 'KEY_RETURN';
      case RemoteCommand.voiceSearch:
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
