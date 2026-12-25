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

/// Real Philips Smart TV (JointSpace v1 / v6) local-network REST API adapter:
/// - `GET /1/system` (HTTP `:1925`) or `GET /6/system` (HTTPS `:1926`)
/// - `POST /<v>/input/key` (`{"key": "VolumeUp"}`)
/// - `GET /<v>/audio/volume` (live volume & mute telemetry)
/// - `GET /<v>/applications` & `POST /<v>/activities/launch` (where exposed)
class PhilipsJointSpaceAdapter extends TvProtocolAdapter {
  PhilipsJointSpaceAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool _connected = false;
  bool _useHttps = false;
  String _apiVersion = '1';
  int _activePort = AppConstants.philipsJointSpacePort;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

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
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
  };

  Uri _uri(String path) {
    final fullPath = '/$_apiVersion$path';
    return _useHttps
        ? Uri.https('${_device.ip}:$_activePort', fullPath)
        : Uri.http('${_device.ip}:$_activePort', fullPath);
  }

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    final candidates = <({bool https, int port, String version})>[
      if (_device.port > 0 &&
          _device.port != AppConstants.philipsJointSpacePort &&
          _device.port != AppConstants.philipsJointSpaceSecurePort)
        (
          https: false,
          port: _device.port,
          version: _device.extraMetadata['apiVersion'] ?? '1',
        ),
      (https: false, port: AppConstants.philipsJointSpacePort, version: '1'),
      (
        https: true,
        port: AppConstants.philipsJointSpaceSecurePort,
        version: '6',
      ),
    ];

    final sw = Stopwatch()..start();
    Object? lastErr;
    for (final c in candidates) {
      _useHttps = c.https;
      _activePort = c.port;
      _apiVersion = c.version;
      try {
        final resp = await networkService.httpGet(
          _uri('/system'),
          timeout: const Duration(seconds: 3),
        );
        if (resp.statusCode == 401) {
          throw const PairingRequiredException(
            'Philips JointSpace v6 TV requires Digest authentication pairing.',
            requiresPin: true,
            recoveryHint:
                'If this Philips TV runs Android TV / Google TV, connect via Android TV mode for seamless 6-character PIN pairing.',
          );
        }
        if (resp.statusCode == 200) {
          sw.stop();
          try {
            final json = jsonDecode(resp.body) as Map<String, dynamic>;
            final name = json['name']?.toString();
            final model = json['model']?.toString();
            _device = _device.copyWith(
              name: (name != null && name.isNotEmpty) ? name : _device.name,
              modelName: (model != null && model.isNotEmpty)
                  ? model
                  : _device.modelName,
              port: _activePort,
              isPaired: true,
            );
          } catch (_) {}
          _connected = true;
          logger.info(
            'Philips',
            'Connected to ${_device.name} via JointSpace v$_apiVersion ($_activePort)',
          );
          await _refreshVolume(latencyMs: sw.elapsedMilliseconds);
          return;
        }
      } on PairingRequiredException {
        rethrow;
      } catch (e) {
        lastErr = e;
      }
    }

    throw TvConnectionException(
      'Unable to reach Philips JointSpace API at ${_device.ip}.',
      cause: lastErr,
      recoveryHint:
          'Verify JointSpace / Network Control is enabled on your Philips TV, or use Android TV mode if it runs Google TV.',
    );
  }

  Future<void> _refreshVolume({int? latencyMs}) async {
    try {
      final resp = await networkService.httpGet(
        _uri('/audio/volume'),
        timeout: const Duration(seconds: 2),
      );
      if (resp.statusCode == 200) {
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        _telemetryController.add(
          TvLiveTelemetry(
            isPoweredOn: true,
            volumeLevel: (json['current'] as num?)?.toInt(),
            maxVolume: (json['max'] as num?)?.toInt() ?? 60,
            isMuted: json['muted'] as bool?,
            latencyMs: latencyMs,
            lastUpdated: DateTime.now(),
          ),
        );
      }
    } catch (_) {}
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    await connect();
    return const PairingResult(
      completed: true,
      method: PairingMethod.none,
      nextStage: PairingStage.succeeded,
      instructions: 'Connected to Philips JointSpace TV over local Wi-Fi.',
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

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn) {
      if (_device.hasValidMac) {
        await networkService.sendWakeOnLan(_device.macAddress!);
        return;
      }
      throw UnsupportedFeatureException(
        'Power On on Philips JointSpace requires Wake-on-LAN (MAC address).',
        featureName: 'Power On (Wake-on-LAN)',
        platformName: _device.platform.displayName,
      );
    }

    if (!_connected) {
      throw const TvConnectionException('Not connected to Philips TV.');
    }

    final key = _philipsKeys[command];
    if (key == null) {
      throw UnsupportedFeatureException(
        'Philips JointSpace does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    final resp = await networkService.httpPost(
      _uri('/input/key'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'key': key}),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Philips JointSpace rejected key "$key" (HTTP ${resp.statusCode}).',
      );
    }
    if (command == RemoteCommand.volumeUp ||
        command == RemoteCommand.volumeDown ||
        command == RemoteCommand.muteToggle) {
      unawaited(_refreshVolume());
    }
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) {
    throw UnsupportedFeatureException(
      'Philips JointSpace v1 does not expose a generic keyboard text endpoint.',
      featureName: 'Text Input',
      platformName: _device.platform.displayName,
    );
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!_connected) return const <TvApp>[];
    try {
      final resp = await networkService.httpGet(
        _uri('/applications'),
        timeout: AppConstants.defaultCommandTimeout,
      );
      if (resp.statusCode != 200) return const <TvApp>[];
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final list = json['applications'] as List<dynamic>? ?? const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(
            (m) => TvApp(
              id: m['id']?.toString() ?? '',
              name: m['label']?.toString() ?? '',
            ),
          )
          .where((a) => a.id.isNotEmpty && a.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const <TvApp>[];
    }
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Philips TV.');
    }
    final resp = await networkService.httpPost(
      _uri('/activities/launch'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'intent': {
          'component': {'packageName': appId},
        },
      }),
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'Philips TV failed to launch app "$appId" (HTTP ${resp.statusCode}).',
      );
    }
  }

  @override
  Future<int?> measureLatencyMs() async {
    final sw = Stopwatch()..start();
    try {
      final resp = await networkService.httpGet(
        _uri('/system'),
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

  @override
  Future<void> setVolume(int level) async {
    if (!_connected) {
      throw const TvConnectionException('Not connected to Philips TV.');
    }
    final clamped = level.clamp(0, 60);
    await networkService.httpPost(
      _uri('/audio/volume'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'muted': false, 'current': clamped}),
      timeout: AppConstants.defaultCommandTimeout,
    );
    _telemetryController.add(
      TvLiveTelemetry(
        volumeLevel: clamped,
        maxVolume: 60,
        isMuted: false,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  static const Map<RemoteCommand, String> _philipsKeys = {
    RemoteCommand.powerToggle: 'Standby',
    RemoteCommand.powerOff: 'Standby',
    RemoteCommand.volumeUp: 'VolumeUp',
    RemoteCommand.volumeDown: 'VolumeDown',
    RemoteCommand.muteToggle: 'Mute',
    RemoteCommand.channelUp: 'ChannelStepUp',
    RemoteCommand.channelDown: 'ChannelStepDown',
    RemoteCommand.dpadUp: 'CursorUp',
    RemoteCommand.dpadDown: 'CursorDown',
    RemoteCommand.dpadLeft: 'CursorLeft',
    RemoteCommand.dpadRight: 'CursorRight',
    RemoteCommand.select: 'Confirm',
    RemoteCommand.enter: 'Confirm',
    RemoteCommand.back: 'Back',
    RemoteCommand.backspace: 'Back',
    RemoteCommand.home: 'Home',
    RemoteCommand.menu: 'Options',
    RemoteCommand.settings: 'Options',
    RemoteCommand.play: 'Play',
    RemoteCommand.pause: 'Pause',
    RemoteCommand.playPause: 'PlayPause',
    RemoteCommand.stop: 'Stop',
    RemoteCommand.rewind: 'Rewind',
    RemoteCommand.fastForward: 'FastForward',
    RemoteCommand.previous: 'Previous',
    RemoteCommand.next: 'Next',
    RemoteCommand.inputSource: 'Source',
    RemoteCommand.tvGuide: 'TvGuide',
    RemoteCommand.info: 'Info',
    RemoteCommand.subtitles: 'Subtitle',
    RemoteCommand.digit0: 'Digit0',
    RemoteCommand.digit1: 'Digit1',
    RemoteCommand.digit2: 'Digit2',
    RemoteCommand.digit3: 'Digit3',
    RemoteCommand.digit4: 'Digit4',
    RemoteCommand.digit5: 'Digit5',
    RemoteCommand.digit6: 'Digit6',
    RemoteCommand.digit7: 'Digit7',
    RemoteCommand.digit8: 'Digit8',
    RemoteCommand.digit9: 'Digit9',
    RemoteCommand.colorRed: 'RedColour',
    RemoteCommand.colorGreen: 'GreenColour',
    RemoteCommand.colorYellow: 'YellowColour',
    RemoteCommand.colorBlue: 'BlueColour',
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
