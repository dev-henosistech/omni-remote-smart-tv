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

/// Universal UPnP / DLNA MediaRenderer SOAP adapter for any Smart TV or AV
/// device (Hisense, TCL, Sharp, Toshiba, Xiaomi, Vu, etc.) that exposes standard
/// UPnP `RenderingControl:1` (Volume / Mute) and/or `AVTransport:1` (Play /
/// Pause / Stop / Next / Previous) endpoints over SSDP.
///
/// Explicitly declares ONLY the capabilities actually supported by the device's
/// discovered UPnP services — never simulates D-Pad or unsupported TV keys.
class DlnaUpnpAdapter extends TvProtocolAdapter {
  DlnaUpnpAdapter({
    required this._device,
    required this.networkService,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool _connected = false;
  int _lastVolume = 20;
  bool _lastMuted = false;

  static const String _rcService =
      'urn:schemas-upnp-org:service:RenderingControl:1';
  static const String _avService =
      'urn:schemas-upnp-org:service:AVTransport:1';

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  String? get _renderingControlUrl =>
      _device.extraMetadata['renderingControlUrl'];

  String? get _avTransportUrl => _device.extraMetadata['avTransportUrl'];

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
  Set<TvCapability> get capabilities => {
    if (_renderingControlUrl != null) TvCapability.volumeControl,
    if (_renderingControlUrl != null) TvCapability.volumeFeedback,
    if (_renderingControlUrl != null) TvCapability.volumeAbsolute,
    if (_avTransportUrl != null) TvCapability.mediaControls,
    if (_device.hasValidMac) TvCapability.powerOnWol,
  };

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    if (_renderingControlUrl == null && _avTransportUrl == null) {
      throw TvConnectionException(
        '${_device.name} did not advertise UPnP RenderingControl or AVTransport control URLs.',
      );
    }

    final sw = Stopwatch()..start();
    if (_renderingControlUrl != null) {
      await _refreshVolumeAndMute();
    } else if (_avTransportUrl != null) {
      await _sendUpnpSoap(
        url: _avTransportUrl!,
        service: _avService,
        action: 'GetTransportInfo',
        innerXml: '<InstanceID>0</InstanceID>',
      );
    }
    sw.stop();

    _connected = true;
    logger.info(
      'DLNA',
      'Connected to UPnP/DLNA renderer ${_device.name} at ${_device.ip}',
    );
    _telemetryController.add(
      TvLiveTelemetry(
        isPoweredOn: true,
        volumeLevel: _renderingControlUrl != null ? _lastVolume : null,
        maxVolume: 100,
        isMuted: _renderingControlUrl != null ? _lastMuted : null,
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
          'Connected to UPnP / DLNA Smart TV (Volume & Media Playback supported).',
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

  Future<HttpResponseData> _sendUpnpSoap({
    required String url,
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
      Uri.parse(url),
      headers: {
        'Content-Type': 'text/xml; charset="utf-8"',
        'SOAPACTION': '"$service#$action"',
      },
      body: envelope,
      timeout: AppConstants.defaultCommandTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw CommandExecutionException(
        'UPnP $action failed (HTTP ${resp.statusCode}).',
      );
    }
    return resp;
  }

  Future<void> _refreshVolumeAndMute() async {
    final rcUrl = _renderingControlUrl;
    if (rcUrl == null) return;

    final volResp = await _sendUpnpSoap(
      url: rcUrl,
      service: _rcService,
      action: 'GetVolume',
      innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
    );
    final volDoc = XmlDocument.parse(volResp.body);
    final v = int.tryParse(
      volDoc.findAllElements('CurrentVolume').firstOrNull?.innerText.trim() ??
          '',
    );
    if (v != null) _lastVolume = v.clamp(0, 100);

    try {
      final muteResp = await _sendUpnpSoap(
        url: rcUrl,
        service: _rcService,
        action: 'GetMute',
        innerXml: '<InstanceID>0</InstanceID><Channel>Master</Channel>',
      );
      final muteDoc = XmlDocument.parse(muteResp.body);
      final m =
          muteDoc
              .findAllElements('CurrentMute')
              .firstOrNull
              ?.innerText
              .trim() ??
          '';
      _lastMuted = m == '1' || m.toLowerCase() == 'true';
    } catch (_) {}
  }

  @override
  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    if (command == RemoteCommand.powerOn && _device.hasValidMac) {
      await networkService.sendWakeOnLan(_device.macAddress!);
      return;
    }
    if (!_connected) {
      throw const TvConnectionException('Not connected to UPnP/DLNA device.');
    }

    final rcUrl = _renderingControlUrl;
    final avUrl = _avTransportUrl;

    switch (command) {
      case RemoteCommand.volumeUp:
      case RemoteCommand.volumeDown:
        if (rcUrl == null) {
          throw UnsupportedFeatureException(
            'This UPnP device does not expose RenderingControl volume.',
            featureName: command.displayName,
            platformName: _device.platform.displayName,
          );
        }
        await _refreshVolumeAndMute();
        final step = command == RemoteCommand.volumeUp ? 3 : -3;
        final nextVol = (_lastVolume + step).clamp(0, 100);
        await _sendUpnpSoap(
          url: rcUrl,
          service: _rcService,
          action: 'SetVolume',
          innerXml:
              '<InstanceID>0</InstanceID>'
              '<Channel>Master</Channel>'
              '<DesiredVolume>$nextVol</DesiredVolume>',
        );
        _lastVolume = nextVol;
        _telemetryController.add(
          TvLiveTelemetry(
            volumeLevel: _lastVolume,
            maxVolume: 100,
            lastUpdated: DateTime.now(),
          ),
        );
        return;

      case RemoteCommand.muteToggle:
        if (rcUrl == null) {
          throw UnsupportedFeatureException(
            'This UPnP device does not expose RenderingControl mute.',
            featureName: command.displayName,
            platformName: _device.platform.displayName,
          );
        }
        _lastMuted = !_lastMuted;
        await _sendUpnpSoap(
          url: rcUrl,
          service: _rcService,
          action: 'SetMute',
          innerXml:
              '<InstanceID>0</InstanceID>'
              '<Channel>Master</Channel>'
              '<DesiredMute>${_lastMuted ? 1 : 0}</DesiredMute>',
        );
        _telemetryController.add(
          TvLiveTelemetry(isMuted: _lastMuted, lastUpdated: DateTime.now()),
        );
        return;

      case RemoteCommand.play:
      case RemoteCommand.playPause:
        if (avUrl == null) break;
        await _sendUpnpSoap(
          url: avUrl,
          service: _avService,
          action: 'Play',
          innerXml: '<InstanceID>0</InstanceID><Speed>1</Speed>',
        );
        return;

      case RemoteCommand.pause:
        if (avUrl == null) break;
        await _sendUpnpSoap(
          url: avUrl,
          service: _avService,
          action: 'Pause',
          innerXml: '<InstanceID>0</InstanceID>',
        );
        return;

      case RemoteCommand.stop:
        if (avUrl == null) break;
        await _sendUpnpSoap(
          url: avUrl,
          service: _avService,
          action: 'Stop',
          innerXml: '<InstanceID>0</InstanceID>',
        );
        return;

      case RemoteCommand.next:
        if (avUrl == null) break;
        await _sendUpnpSoap(
          url: avUrl,
          service: _avService,
          action: 'Next',
          innerXml: '<InstanceID>0</InstanceID>',
        );
        return;

      case RemoteCommand.previous:
        if (avUrl == null) break;
        await _sendUpnpSoap(
          url: avUrl,
          service: _avService,
          action: 'Previous',
          innerXml: '<InstanceID>0</InstanceID>',
        );
        return;

      default:
        break;
    }

    throw UnsupportedFeatureException(
      'Generic UPnP/DLNA TVs only expose Volume, Mute, and Media Playback over UPnP — "${command.displayName}" requires a vendor-specific protocol.',
      featureName: command.displayName,
      platformName: _device.platform.displayName,
    );
  }

  @override
  Future<void> setVolume(int level) async {
    final rcUrl = _renderingControlUrl;
    if (!_connected || rcUrl == null) {
      throw const TvConnectionException(
        'UPnP RenderingControl is not connected on this device.',
      );
    }
    final clamped = level.clamp(0, 100);
    await _sendUpnpSoap(
      url: rcUrl,
      service: _rcService,
      action: 'SetVolume',
      innerXml:
          '<InstanceID>0</InstanceID>'
          '<Channel>Master</Channel>'
          '<DesiredVolume>$clamped</DesiredVolume>',
    );
    _lastVolume = clamped;
    _telemetryController.add(
      TvLiveTelemetry(
        volumeLevel: clamped,
        maxVolume: 100,
        lastUpdated: DateTime.now(),
      ),
    );
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) {
    throw UnsupportedFeatureException(
      'Universal UPnP / DLNA does not support remote keyboard text input.',
      featureName: 'Text Input',
      platformName: _device.platform.displayName,
    );
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async => const <TvApp>[];

  @override
  Future<void> launchApp(String appId) {
    throw UnsupportedFeatureException(
      'Universal UPnP / DLNA does not support remote TV app launching.',
      featureName: 'Launch Apps',
      platformName: _device.platform.displayName,
    );
  }

  @override
  Future<int?> measureLatencyMs() async {
    final target = _renderingControlUrl ?? _avTransportUrl;
    if (target == null) return null;
    final uri = Uri.parse(target);
    final ms = await networkService.probeTcpPort(
      uri.host,
      uri.hasPort ? uri.port : 80,
    );
    if (ms != null) {
      _telemetryController.add(
        TvLiveTelemetry(latencyMs: ms, lastUpdated: DateTime.now()),
      );
    }
    return ms;
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}
