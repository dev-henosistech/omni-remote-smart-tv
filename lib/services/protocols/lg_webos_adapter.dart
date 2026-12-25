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
import '../../models/tv_input_source.dart';
import '../network/network_communication_service.dart';
import 'tv_protocol_adapter.dart';

/// Real LG Smart TV (webOS) adapter implementing the SSAP (Second Screen
/// Application Protocol) WebSocket API (`wss://<ip>:3001` / `ws://<ip>:3000`)
/// plus the dedicated webOS Pointer Input Socket for D-Pad, cursor movement,
/// click, and two-finger scroll.
class LgWebOsAdapter extends TvProtocolAdapter {
  LgWebOsAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  WebSocket? _ws;
  StreamSubscription<dynamic>? _wsSub;
  WebSocket? _pointerWs;
  StreamSubscription<dynamic>? _pointerSub;
  bool _connected = false;
  bool _isMuted = false;
  int _nextMsgId = 1;
  final Map<String, Completer<Map<String, dynamic>>> _pendingRequests =
      <String, Completer<Map<String, dynamic>>>{};
  Completer<String>? _registrationCompleter;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  static const List<String> _permissions = <String>[
    'LAUNCH',
    'LAUNCH_WEBAPP',
    'APP_TO_APP',
    'CLOSE',
    'CONTROL_AUDIO',
    'CONTROL_DISPLAY',
    'CONTROL_INPUT_JOYSTICK',
    'CONTROL_INPUT_MEDIA_RECORDING',
    'CONTROL_INPUT_MEDIA_PLAYBACK',
    'CONTROL_INPUT_TV',
    'CONTROL_POWER',
    'READ_APP_STATUS',
    'READ_CURRENT_CHANNEL',
    'READ_INPUT_DEVICE_LIST',
    'READ_NETWORK_STATE',
    'READ_RUNNING_APPS',
    'READ_TV_CHANNEL_LIST',
    'WRITE_NOTIFICATION_TOAST',
    'READ_POWER_STATE',
    'READ_COUNTRY_INFO',
    'CONTROL_INPUT_TEXT',
    'CONTROL_MOUSE_AND_KEYBOARD',
    'READ_INSTALLED_APPS',
  ];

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
    TvCapability.touchpadPointer,
    TvCapability.touchpadSwipe,
    TvCapability.twoFingerScroll,
    TvCapability.textInput,
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
    TvCapability.pinPairing,
    TvCapability.onScreenPromptPairing,
  };

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    await disconnect();
    if (authToken == null || authToken.isEmpty) {
      throw const PairingRequiredException(
        'LG webOS TV requires pairing to obtain a client-key.',
        requiresPin: false,
        recoveryHint:
            'Start pairing to approve OmniRemote on your LG TV (or enter the TV PIN).',
      );
    }

    await _openSocket(preferSecure: preferSecure);
    await _sendRegister(
      pairingType: 'PROMPT',
      clientKey: authToken,
      timeout: AppConstants.defaultConnectTimeout,
    );
    _connected = true;
    await _ensurePointerSocket();
    unawaited(_refreshInitialTelemetry());
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    await disconnect();
    await _openSocket(preferSecure: true);

    final pairingType = preferPin ? 'PIN' : 'PROMPT';
    _registrationCompleter = Completer<String>();
    final registerId = 'reg_${_nextMsgId++}';

    _ws!.add(
      jsonEncode({
        'type': 'register',
        'id': registerId,
        'payload': {
          'forcePairing': false,
          'pairingType': pairingType,
          'manifest': _buildManifest(),
        },
      }),
    );

    if (preferPin) {
      // Wait briefly to see if TV accepts PIN pairing or immediately completes/errors.
      final firstReply = await Future.any<Object?>([
        _registrationCompleter!.future,
        Future<Object?>.delayed(const Duration(milliseconds: 900)),
      ]);
      if (firstReply is String) {
        _connected = true;
        await _ensurePointerSocket();
        return PairingResult(
          completed: true,
          token: firstReply,
          method: PairingMethod.pinEntry,
          nextStage: PairingStage.succeeded,
          instructions: 'Paired with LG webOS TV.',
        );
      }
      return const PairingResult(
        completed: false,
        method: PairingMethod.pinEntry,
        nextStage: PairingStage.awaitingUserInput,
        pinLength: 8,
        isHexPin: false,
        instructions:
            'Enter the 8-digit pairing PIN displayed on your LG webOS TV screen (or press Accept on your TV if an on-screen prompt appeared).',
      );
    }

    // PROMPT mode: wait for user to click Accept on the TV screen.
    final key = await _registrationCompleter!.future.timeout(
      AppConstants.defaultPairingTimeout,
      onTimeout: () {
        throw const PairingRejectedException(
          'Timed out waiting for LG webOS TV approval.',
        );
      },
    );
    _connected = true;
    await _ensurePointerSocket();
    return PairingResult(
      completed: true,
      token: key,
      method: PairingMethod.tvOnScreenApproval,
      nextStage: PairingStage.succeeded,
      instructions: 'Authorized on LG webOS TV.',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    if (_ws == null) {
      throw const TvConnectionException(
        'Pairing session closed. Restart pairing with your LG TV.',
      );
    }
    final pin = credential.trim();
    if (pin.isEmpty) {
      throw const PairingRejectedException('Please enter the PIN shown on your LG TV.');
    }

    await _sendSsapRequest('ssap://pairing/setPin', {'pin': pin});

    final clientKey = await (_registrationCompleter?.future ??
            Future<String>.error(
              const PairingRejectedException('No active LG registration.'),
            ))
        .timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            throw const PairingRejectedException(
              'LG TV did not accept the pairing PIN in time.',
            );
          },
        );

    _connected = true;
    await _ensurePointerSocket();
    unawaited(_refreshInitialTelemetry());
    return PairingResult(
      completed: true,
      token: clientKey,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.succeeded,
      instructions: 'Paired with LG webOS TV.',
    );
  }

  @override
  Future<void> cancelPairing() => disconnect();

  Future<void> _openSocket({required bool preferSecure}) async {
    final portsToTry = <({bool secure, int port})>[];
    if (_device.port > 0 &&
        _device.port != AppConstants.lgWsPort &&
        _device.port != AppConstants.lgWssPort) {
      portsToTry.add((secure: preferSecure, port: _device.port));
      portsToTry.add((secure: !preferSecure, port: _device.port));
    }
    if (preferSecure) {
      portsToTry.add((secure: true, port: AppConstants.lgWssPort));
      portsToTry.add((secure: false, port: AppConstants.lgWsPort));
    } else {
      portsToTry.add((secure: false, port: AppConstants.lgWsPort));
      portsToTry.add((secure: true, port: AppConstants.lgWssPort));
    }

    Object? lastError;
    for (final candidate in portsToTry) {
      final uri = Uri(
        scheme: candidate.secure ? 'wss' : 'ws',
        host: _device.ip,
        port: candidate.port,
      );
      try {
        _ws = await networkService.connectWebSocket(
          uri,
          timeout: const Duration(seconds: 5),
        );
        _listenMainSocket();
        logger.info('LGWebOS', 'Opened SSAP socket $uri');
        return;
      } catch (e) {
        lastError = e;
        logger.debug('LGWebOS', 'Failed connecting to $uri: $e');
      }
    }

    throw TvConnectionException(
      'Unable to reach LG webOS TV at ${_device.ip} on ports 3001/3000.',
      cause: lastError,
      recoveryHint:
          'Enable "LG Connect Apps" in Settings > Network on your LG TV.',
    );
  }

  void _listenMainSocket() {
    _wsSub = _ws!.listen(
      (dynamic raw) {
        if (raw is! String) return;
        try {
          final msg = jsonDecode(raw) as Map<String, dynamic>;
          final type = msg['type'] as String? ?? '';
          final id = msg['id']?.toString() ?? '';
          final payload =
              (msg['payload'] as Map<String, dynamic>?) ?? <String, dynamic>{};

          if (type == 'registered') {
            final clientKey = payload['client-key']?.toString() ?? '';
            if (_registrationCompleter != null &&
                !_registrationCompleter!.isCompleted) {
              _registrationCompleter!.complete(clientKey);
            }
            return;
          }

          if (type == 'error') {
            final errMsg = msg['error']?.toString() ?? 'LG webOS error';
            if (_registrationCompleter != null &&
                !_registrationCompleter!.isCompleted &&
                id.startsWith('reg_')) {
              _registrationCompleter!.completeError(
                PairingRejectedException('LG TV rejected pairing: $errMsg'),
              );
              return;
            }
            final pending = _pendingRequests.remove(id);
            if (pending != null && !pending.isCompleted) {
              pending.completeError(CommandExecutionException(errMsg));
            }
            return;
          }

          if (type == 'response') {
            final pending = _pendingRequests.remove(id);
            if (pending != null && !pending.isCompleted) {
              pending.complete(payload);
            }
          }
        } catch (e) {
          logger.warn('LGWebOS', 'Error decoding SSAP message', e);
        }
      },
      onError: (Object err) {
        _failPending(TvConnectionException('LG WebSocket error: $err', cause: err));
        if (_connected) {
          _connected = false;
          _disconnectController.add('LG webOS connection lost: $err');
        }
      },
      onDone: () {
        _failPending(const TvConnectionException('LG webOS socket closed.'));
        if (_connected) {
          _connected = false;
          _disconnectController.add('LG webOS TV disconnected.');
        }
      },
    );
  }

  Future<String> _sendRegister({
    required String pairingType,
    String? clientKey,
    required Duration timeout,
  }) async {
    _registrationCompleter = Completer<String>();
    final registerId = 'reg_${_nextMsgId++}';
    final payload = <String, dynamic>{
      'forcePairing': false,
      'pairingType': pairingType,
      'manifest': _buildManifest(),
    };
    if (clientKey != null && clientKey.isNotEmpty) {
      payload['client-key'] = clientKey;
    }

    _ws!.add(jsonEncode({'type': 'register', 'id': registerId, 'payload': payload}));

    return _registrationCompleter!.future.timeout(
      timeout,
      onTimeout: () {
        throw const PairingRequiredException(
          'LG webOS TV requires re-authorization.',
        );
      },
    );
  }

  Future<Map<String, dynamic>> _sendSsapRequest(
    String uri, [
    Map<String, dynamic>? payload,
  ]) async {
    if (_ws == null) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }
    final id = 'req_${_nextMsgId++}';
    final completer = Completer<Map<String, dynamic>>();
    _pendingRequests[id] = completer;

    final frame = <String, dynamic>{'id': id, 'type': 'request', 'uri': uri};
    if (payload != null) {
      frame['payload'] = payload;
    }
    _ws!.add(jsonEncode(frame));

    return completer.future.timeout(
      AppConstants.defaultCommandTimeout,
      onTimeout: () {
        _pendingRequests.remove(id);
        throw TvConnectionException('LG SSAP request $uri timed out.');
      },
    );
  }

  Future<void> _ensurePointerSocket() async {
    if (_pointerWs != null) return;
    try {
      final resp = await _sendSsapRequest(
        'ssap://com.webos.service.networkinput/getPointerInputSocket',
      );
      final socketPath = resp['socketPath']?.toString();
      if (socketPath == null || socketPath.isEmpty) return;
      _pointerWs = await networkService.connectWebSocket(
        Uri.parse(socketPath),
        timeout: const Duration(seconds: 4),
      );
      _pointerSub = _pointerWs!.listen(
        (_) {},
        onDone: () {
          _pointerWs = null;
        },
        onError: (_) {
          _pointerWs = null;
        },
      );
      logger.debug('LGWebOS', 'Connected pointer input socket: $socketPath');
    } catch (e) {
      logger.warn('LGWebOS', 'Could not open LG pointer input socket', e);
    }
  }

  Future<void> _sendPointerButton(String buttonName) async {
    await _ensurePointerSocket();
    if (_pointerWs == null) {
      throw const CommandExecutionException(
        'LG pointer input socket unavailable for navigation command.',
      );
    }
    _pointerWs!.add('type:button\nname:$buttonName\n\n');
  }

  Future<void> _refreshInitialTelemetry() async {
    try {
      final vol = await _sendSsapRequest('ssap://audio/getVolume');
      final level = (vol['volume'] as num?)?.toInt();
      final muted = vol['muted'] as bool?;
      if (muted != null) _isMuted = muted;
      String? activeApp;
      try {
        final fg = await _sendSsapRequest(
          'ssap://com.webos.applicationManager/getForegroundAppInfo',
        );
        activeApp = fg['appId']?.toString();
      } catch (_) {}
      _telemetryController.add(
        TvLiveTelemetry(
          isPoweredOn: true,
          volumeLevel: level,
          maxVolume: 100,
          isMuted: muted,
          activeAppName: activeApp,
          lastUpdated: DateTime.now(),
        ),
      );
    } catch (_) {}
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn) {
      if (!_device.hasValidMac) {
        throw UnsupportedFeatureException(
          'Power On for LG webOS requires Wake-on-LAN ("Mobile TV On" enabled + MAC address).',
          featureName: 'Power On (Wake-on-LAN)',
          platformName: _device.platform.displayName,
        );
      }
      await networkService.sendWakeOnLan(_device.macAddress!);
      return;
    }

    if (!isConnected) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }

    switch (command) {
      case RemoteCommand.powerToggle:
      case RemoteCommand.powerOff:
        await _sendSsapRequest('ssap://system/turnOff');
        return;
      case RemoteCommand.volumeUp:
        await _sendSsapRequest('ssap://audio/volumeUp');
        unawaited(_refreshInitialTelemetry());
        return;
      case RemoteCommand.volumeDown:
        await _sendSsapRequest('ssap://audio/volumeDown');
        unawaited(_refreshInitialTelemetry());
        return;
      case RemoteCommand.muteToggle:
        _isMuted = !_isMuted;
        await _sendSsapRequest('ssap://audio/setMute', {'mute': _isMuted});
        _telemetryController.add(
          TvLiveTelemetry(isMuted: _isMuted, lastUpdated: DateTime.now()),
        );
        return;
      case RemoteCommand.channelUp:
        await _sendSsapRequest('ssap://tv/channelUp');
        return;
      case RemoteCommand.channelDown:
        await _sendSsapRequest('ssap://tv/channelDown');
        return;
      case RemoteCommand.play:
      case RemoteCommand.playPause:
        await _sendSsapRequest('ssap://media.controls/play');
        return;
      case RemoteCommand.pause:
        await _sendSsapRequest('ssap://media.controls/pause');
        return;
      case RemoteCommand.stop:
        await _sendSsapRequest('ssap://media.controls/stop');
        return;
      case RemoteCommand.rewind:
        await _sendSsapRequest('ssap://media.controls/rewind');
        return;
      case RemoteCommand.fastForward:
        await _sendSsapRequest('ssap://media.controls/fastForward');
        return;
      case RemoteCommand.dpadUp:
        await _sendPointerButton('UP');
        return;
      case RemoteCommand.dpadDown:
        await _sendPointerButton('DOWN');
        return;
      case RemoteCommand.dpadLeft:
        await _sendPointerButton('LEFT');
        return;
      case RemoteCommand.dpadRight:
        await _sendPointerButton('RIGHT');
        return;
      case RemoteCommand.select:
        await _sendPointerButton('ENTER');
        return;
      case RemoteCommand.back:
        await _sendPointerButton('BACK');
        return;
      case RemoteCommand.home:
        await _sendPointerButton('HOME');
        return;
      case RemoteCommand.menu:
      case RemoteCommand.settings:
        await _sendPointerButton('MENU');
        return;
      case RemoteCommand.inputSource:
        await _sendPointerButton('EXTERNAL_INPUT');
        return;
      case RemoteCommand.tvGuide:
        await _sendPointerButton('GUIDE');
        return;
      case RemoteCommand.info:
        await _sendPointerButton('INFO');
        return;
      case RemoteCommand.subtitles:
        await _sendPointerButton('CC');
        return;
      case RemoteCommand.previous:
        await _sendPointerButton('REWIND');
        return;
      case RemoteCommand.next:
        await _sendPointerButton('FASTFORWARD');
        return;
      case RemoteCommand.backspace:
        await _sendSsapRequest('ssap://com.webos.service.ime/deleteCharacters', {
          'count': 1,
        });
        return;
      case RemoteCommand.enter:
        await _sendSsapRequest('ssap://com.webos.service.ime/sendEnterKey');
        return;
      case RemoteCommand.digit0:
        await _sendPointerButton('0');
        return;
      case RemoteCommand.digit1:
        await _sendPointerButton('1');
        return;
      case RemoteCommand.digit2:
        await _sendPointerButton('2');
        return;
      case RemoteCommand.digit3:
        await _sendPointerButton('3');
        return;
      case RemoteCommand.digit4:
        await _sendPointerButton('4');
        return;
      case RemoteCommand.digit5:
        await _sendPointerButton('5');
        return;
      case RemoteCommand.digit6:
        await _sendPointerButton('6');
        return;
      case RemoteCommand.digit7:
        await _sendPointerButton('7');
        return;
      case RemoteCommand.digit8:
        await _sendPointerButton('8');
        return;
      case RemoteCommand.digit9:
        await _sendPointerButton('9');
        return;
      case RemoteCommand.colorRed:
        await _sendPointerButton('RED');
        return;
      case RemoteCommand.colorGreen:
        await _sendPointerButton('GREEN');
        return;
      case RemoteCommand.colorYellow:
        await _sendPointerButton('YELLOW');
        return;
      case RemoteCommand.colorBlue:
        await _sendPointerButton('BLUE');
        return;
      case RemoteCommand.powerOn:
        return;
      case RemoteCommand.voiceSearch:
        throw UnsupportedFeatureException(
          'LG webOS local SSAP API does not expose remote microphone voice capture.',
          featureName: 'Voice Search',
          platformName: _device.platform.displayName,
        );
    }
  }

  @override
  Future<void> setVolume(int level) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }
    final clamped = level.clamp(0, 100);
    await _sendSsapRequest('ssap://audio/setVolume', {'volume': clamped});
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
    if (!isConnected) return const <TvInputSource>[];
    try {
      final resp = await _sendSsapRequest('ssap://tv/getExternalInputList');
      final devices = resp['devices'] as List<dynamic>? ?? const [];
      return devices
          .whereType<Map<String, dynamic>>()
          .map(
            (d) => TvInputSource(
              id: d['id']?.toString() ?? '',
              label: d['label']?.toString() ?? d['id']?.toString() ?? 'Input',
              isActive: d['connected'] == true,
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
    if (!isConnected) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }
    await _sendSsapRequest('ssap://tv/switchInput', {'inputId': inputId});
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }
    await _sendSsapRequest('ssap://com.webos.service.ime/insertText', {
      'text': text,
      'replace': 0,
    });
    if (submitAfter) {
      await _sendSsapRequest('ssap://com.webos.service.ime/sendEnterKey');
    }
  }

  @override
  Future<void> sendPointerMove(double dx, double dy) async {
    await _ensurePointerSocket();
    if (_pointerWs == null) {
      throw const CommandExecutionException('LG pointer socket unavailable.');
    }
    _pointerWs!.add('type:move\ndx:${dx.round()}\ndy:${dy.round()}\ndown:0\n\n');
  }

  @override
  Future<void> sendPointerClick() async {
    await _ensurePointerSocket();
    if (_pointerWs == null) {
      await sendCommand(RemoteCommand.select);
      return;
    }
    _pointerWs!.add('type:click\n\n');
  }

  @override
  Future<void> sendScroll(double dx, double dy) async {
    await _ensurePointerSocket();
    if (_pointerWs == null) {
      throw const CommandExecutionException('LG pointer socket unavailable.');
    }
    _pointerWs!.add('type:scroll\ndx:${dx.round()}\ndy:${dy.round()}\n\n');
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!isConnected) return const <TvApp>[];
    final resp = await _sendSsapRequest(
      'ssap://com.webos.applicationManager/listLaunchPoints',
    );
    final rawList = resp['launchPoints'] as List<dynamic>? ?? <dynamic>[];
    final apps = <TvApp>[];
    for (final item in rawList.whereType<Map<String, dynamic>>()) {
      final id = item['id']?.toString() ?? '';
      final title = item['title']?.toString() ?? '';
      if (id.isEmpty || title.isEmpty) continue;
      apps.add(TvApp(id: id, name: title));
    }
    return apps;
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to LG webOS TV.');
    }
    await _sendSsapRequest('ssap://system.launcher/launch', {'id': appId});
    logger.info('LGWebOS', 'Launched app $appId');
  }

  @override
  Future<int?> measureLatencyMs() async {
    if (!isConnected) return null;
    final sw = Stopwatch()..start();
    try {
      await _sendSsapRequest('ssap://audio/getVolume');
      sw.stop();
      _telemetryController.add(
        TvLiveTelemetry(
          latencyMs: sw.elapsedMilliseconds,
          lastUpdated: DateTime.now(),
        ),
      );
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _pointerSub?.cancel();
    _pointerSub = null;
    try {
      await _pointerWs?.close();
    } catch (_) {}
    _pointerWs = null;

    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
    _failPending(const TvConnectionException('Disconnected from LG webOS TV.'));
  }

  void _failPending(Object error) {
    for (final c in _pendingRequests.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pendingRequests.clear();
    if (_registrationCompleter != null && !_registrationCompleter!.isCompleted) {
      _registrationCompleter!.completeError(error);
    }
  }

  Map<String, dynamic> _buildManifest() => {
    'manifestVersion': 1,
    'appVersion': '1.0.0',
    'signed': {
      'created': '20260101',
      'appId': 'com.omniremote.smarttv',
      'vendorId': 'com.omniremote',
      'localizedAppNames': {'': AppConstants.appName},
      'localizedVendorNames': {'': 'OmniRemote'},
      'permissions': _permissions,
      'serial': '2f930e2d2cfe083771f68e4fe7bb07',
    },
    'permissions': _permissions,
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
