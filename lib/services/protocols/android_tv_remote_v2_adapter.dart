import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/constants/app_constants.dart';
import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';
import '../../core/utils/x509_cert_generator.dart';
import '../../models/connection_state.dart';
import '../../models/pairing_session.dart';
import '../../models/remote_command.dart';
import '../../models/tv_app.dart';
import '../../models/tv_capability.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../network/network_communication_service.dart';
import '../storage/secure_token_storage.dart';
import 'tv_protocol_adapter.dart';

/// Real Android TV / Google TV Remote Protocol v2 adapter.
///
/// Implements the official mutual-TLS protobuf wire protocol:
/// - **Pairing (TLS port 6467)**:
///   1. `PairingRequest` -> `PairingRequestAck`
///   2. `PairingOption` (HEXADECIMAL, length 6, INPUT role) -> `PairingOption`
///   3. `PairingConfiguration` -> `PairingConfigurationAck` (TV shows 6-hex PIN)
///   4. `PairingSecret` (`SHA256(clientMod || clientExp || serverMod || serverExp || pinNonce)`)
///      -> `PairingSecretAck`
/// - **Remote Control (TLS port 6466)**:
///   1. `RemoteConfigure` + `RemoteSetActive` handshake
///   2. Automatic `RemotePingRequest` -> `RemotePingResponse` keepalive
///   3. Live `RemoteStart` (power) and `RemoteSetVolumeLevel` telemetry
///   4. `RemoteKeyInject` (Android `KeyEvent` codes), `RemoteAppLinkLaunchRequest`
class AndroidTvRemoteV2Adapter extends TvProtocolAdapter {
  AndroidTvRemoteV2Adapter({
    required this._device,
    required this.networkService,
    required this.secureStorage,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final SecureTokenStorage secureStorage;
  final AppLogger logger;

  SecureSocket? _remoteSocket;
  StreamSubscription<Uint8List>? _remoteSub;
  SecureSocket? _pairingSocket;
  StreamSubscription<Uint8List>? _pairingSub;

  ClientCertificateBundle? _clientCert;
  Uint8List? _pairingServerCertDer;
  final _VarintFrameDecoder _pairingFrameDecoder = _VarintFrameDecoder();
  final _VarintFrameDecoder _remoteFrameDecoder = _VarintFrameDecoder();
  final StreamController<Uint8List> _pairingFrames =
      StreamController<Uint8List>.broadcast();

  bool _connected = false;
  bool _remoteConfigured = false;
  Completer<void>? _remoteReadyCompleter;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  int get _remotePort =>
      _device.port > 0 ? _device.port : AppConstants.androidTvRemotePort;

  int get _pairingPort => AppConstants.androidTvPairingPort;

  @override
  TvDevice get device => _device;

  @override
  bool get isConnected => _connected && _remoteSocket != null;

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
    TvCapability.channelControl,
    TvCapability.numericKeypad,
    TvCapability.colorKeys,
    TvCapability.dpadNavigation,
    TvCapability.mediaControls,
    TvCapability.inputSource,
    TvCapability.tvGuide,
    TvCapability.infoButton,
    TvCapability.subtitles,
    TvCapability.voiceSearch,
    TvCapability.touchpadSwipe,
    TvCapability.textInput,
    TvCapability.launchApps,
    TvCapability.pinPairing,
  };

  Future<SecurityContext> _buildClientSecurityContext() async {
    _clientCert ??= await secureStorage.getOrCreateAndroidTvCertificate();
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(_clientCert!.certificatePem));
    ctx.usePrivateKeyBytes(utf8.encode(_clientCert!.privateKeyPem));
    return ctx;
  }

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    await disconnect();
    if (authToken == null || authToken.isEmpty) {
      throw const PairingRequiredException(
        'Android TV requires one-time PIN pairing before remote control.',
        requiresPin: true,
        recoveryHint:
            'Start pairing to display the 6-character hex PIN on your Android TV screen.',
      );
    }

    final ctx = await _buildClientSecurityContext();
    try {
      _remoteSocket = await networkService.connectSecureSocket(
        _device.ip,
        _remotePort,
        context: ctx,
        timeout: AppConstants.defaultConnectTimeout,
      );
    } on TvConnectionException catch (e) {
      // Android TV rejects un-paired client certificates during TLS handshake.
      if (e.message.toLowerCase().contains('handshake') ||
          e.message.toLowerCase().contains('certificate')) {
        throw const PairingRequiredException(
          'Android TV did not recognize this device certificate. Please pair again.',
          requiresPin: true,
        );
      }
      rethrow;
    }

    _remoteFrameDecoder.reset();
    _remoteConfigured = false;
    _remoteReadyCompleter = Completer<void>();

    _remoteSub = _remoteSocket!.listen(
      (chunk) {
        for (final frame in _remoteFrameDecoder.addChunk(chunk)) {
          _handleRemoteFrame(frame);
        }
      },
      onError: (Object err) {
        if (_remoteReadyCompleter != null &&
            !_remoteReadyCompleter!.isCompleted) {
          _remoteReadyCompleter!.completeError(
            TvConnectionException('Android TV TLS error: $err', cause: err),
          );
        } else if (_connected) {
          _connected = false;
          _disconnectController.add('Android TV connection lost: $err');
        }
      },
      onDone: () {
        if (_remoteReadyCompleter != null &&
            !_remoteReadyCompleter!.isCompleted) {
          _remoteReadyCompleter!.completeError(
            const PairingRequiredException(
              'Android TV closed the remote session before configuration completed. Re-pairing may be required.',
              requiresPin: true,
            ),
          );
        } else if (_connected) {
          _connected = false;
          _disconnectController.add('Android TV disconnected.');
        }
      },
    );

    await _remoteReadyCompleter!.future.timeout(
      AppConstants.defaultConnectTimeout,
      onTimeout: () async {
        await disconnect();
        throw const TvConnectionException(
          'Timed out completing Android TV Remote v2 handshake.',
        );
      },
    );
    _connected = true;
    logger.info(
      'AndroidTV',
      'Connected to ${_device.name} on TLS ${_device.ip}:$_remotePort',
    );
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    await cancelPairing();
    final ctx = await _buildClientSecurityContext();

    _pairingSocket = await networkService.connectSecureSocket(
      _device.ip,
      _pairingPort,
      context: ctx,
      timeout: AppConstants.defaultConnectTimeout,
    );
    final peerCert = _pairingSocket!.peerCertificate;
    if (peerCert == null || peerCert.der.isEmpty) {
      await cancelPairing();
      throw const TvConnectionException(
        'Android TV did not present a server TLS certificate during pairing.',
      );
    }
    _pairingServerCertDer = peerCert.der;
    _pairingFrameDecoder.reset();

    _pairingSub = _pairingSocket!.listen(
      (chunk) {
        for (final frame in _pairingFrameDecoder.addChunk(chunk)) {
          if (!_pairingFrames.isClosed) _pairingFrames.add(frame);
        }
      },
      onError: (Object err) {
        logger.warn('AndroidTV', 'Pairing socket error', err);
      },
    );

    // Step 1: PairingRequest (field 10) -> wait PairingRequestAck (field 11)
    _writeFramed(_pairingSocket!, encodePairingRequest());
    final ack1 = await _nextPairingFrame('PairingRequestAck');
    _assertPairingStatusOk(ack1, expectedField: 11);

    // Step 2: PairingOption (field 20) -> wait PairingOption (field 20)
    _writeFramed(_pairingSocket!, encodePairingOption());
    final ack2 = await _nextPairingFrame('PairingOption');
    _assertPairingStatusOk(ack2, expectedField: 20);

    // Step 3: PairingConfiguration (field 30) -> wait PairingConfigurationAck (field 31)
    _writeFramed(_pairingSocket!, encodePairingConfiguration());
    final ack3 = await _nextPairingFrame('PairingConfigurationAck');
    _assertPairingStatusOk(ack3, expectedField: 31);

    logger.info(
      'AndroidTV',
      'Pairing PIN is now displayed on Android TV (${_device.ip}:$_pairingPort)',
    );

    return const PairingResult(
      completed: false,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.awaitingUserInput,
      pinLength: 6,
      isHexPin: true,
      instructions:
          'Enter the 6-character hexadecimal code shown on your Android TV / Google TV screen (digits 0-9 and letters A-F).',
    );
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) async {
    if (_pairingSocket == null ||
        _clientCert == null ||
        _pairingServerCertDer == null) {
      throw const TvConnectionException(
        'Pairing session expired. Restart pairing to generate a new code on your TV.',
      );
    }

    final cleanHex = credential.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
    if (cleanHex.length != 6 || !RegExp(r'^[0-9A-F]{6}$').hasMatch(cleanHex)) {
      throw const PairingRejectedException(
        'Android TV PIN must be exactly 6 hexadecimal characters (0-9, A-F).',
      );
    }

    final pinBytes = Uint8List(3);
    for (var i = 0; i < 3; i++) {
      pinBytes[i] = int.parse(cleanHex.substring(i * 2, i * 2 + 2), radix: 16);
    }

    // Android TV Remote v2 specification:
    // pinBytes[0] is the check byte matching alpha[0]; pinBytes[1..2] is the nonce.
    final alpha = X509CertGenerator.computeAndroidTvPairingSecret(
      clientCertDer: _clientCert!.certificateDer,
      serverCertDer: _pairingServerCertDer!,
      pinNonceBytes: Uint8List.sublistView(pinBytes, 1),
    );

    if (alpha[0] != pinBytes[0]) {
      throw const PairingRejectedException(
        'The entered PIN does not match the verification hash for this TV. Please double-check the 6 characters on your TV screen.',
      );
    }

    // Step 4: PairingSecret (field 40) -> wait PairingSecretAck (field 41)
    _writeFramed(_pairingSocket!, encodePairingSecret(alpha));
    final ack4 = await _nextPairingFrame('PairingSecretAck');
    _assertPairingStatusOk(ack4, expectedField: 41);

    await cancelPairing();

    // Persist a marker token confirming this device paired with our stored client cert.
    final pairedToken = 'androidtv_v2_cert_paired_${DateTime.now().millisecondsSinceEpoch}';
    await connect(authToken: pairedToken);

    return PairingResult(
      completed: true,
      token: pairedToken,
      method: PairingMethod.pinEntry,
      nextStage: PairingStage.succeeded,
      instructions: 'Successfully paired with Android TV.',
    );
  }

  @override
  Future<void> cancelPairing() async {
    await _pairingSub?.cancel();
    _pairingSub = null;
    try {
      await _pairingSocket?.close();
    } catch (_) {}
    _pairingSocket = null;
    _pairingServerCertDer = null;
  }

  Future<Uint8List> _nextPairingFrame(String label) {
    return _pairingFrames.stream.first.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        throw TvConnectionException(
          'Timed out waiting for Android TV $label message.',
        );
      },
    );
  }

  void _assertPairingStatusOk(Uint8List frame, {required int expectedField}) {
    final fields = _ProtoCodec.parseFields(frame);
    final status = fields.firstVarint(2) ?? 200;
    if (status != 200) {
      throw PairingRejectedException(
        'Android TV pairing failed with protocol status $status.',
      );
    }
    if (!fields.hasField(expectedField)) {
      throw PairingRejectedException(
        'Unexpected Android TV pairing response (expected field $expectedField).',
      );
    }
  }

  void _handleRemoteFrame(Uint8List frame) {
    final fields = _ProtoCodec.parseFields(frame);

    // Field 1: RemoteConfigure (TV -> Client) -> reply with RemoteConfigure
    if (fields.hasField(1) && !_remoteConfigured) {
      _remoteConfigured = true;
      _writeFramed(_remoteSocket!, encodeRemoteConfigure());
      return;
    }

    // Field 2: RemoteSetActive (TV -> Client) -> reply with RemoteSetActive
    if (fields.hasField(2)) {
      _writeFramed(_remoteSocket!, encodeRemoteSetActive(622));
      if (_remoteReadyCompleter != null && !_remoteReadyCompleter!.isCompleted) {
        _remoteReadyCompleter!.complete();
      }
      return;
    }

    // Field 8: RemotePingRequest -> reply immediately with Field 9 RemotePingResponse
    final pingPayload = fields.firstBytes(8);
    if (pingPayload != null) {
      final pingFields = _ProtoCodec.parseFields(pingPayload);
      final val1 = pingFields.firstVarint(1) ?? 0;
      _writeFramed(_remoteSocket!, encodeRemotePingResponse(val1));
      return;
    }

    // Field 40: RemoteStart (power state)
    final startPayload = fields.firstBytes(40);
    if (startPayload != null) {
      final sf = _ProtoCodec.parseFields(startPayload);
      final started = (sf.firstVarint(1) ?? 0) != 0;
      _telemetryController.add(
        TvLiveTelemetry(isPoweredOn: started, lastUpdated: DateTime.now()),
      );
      return;
    }

    // Field 50: RemoteSetVolumeLevel
    final volPayload = fields.firstBytes(50);
    if (volPayload != null) {
      final vf = _ProtoCodec.parseFields(volPayload);
      final maxVol = vf.firstVarint(4);
      final level = vf.firstVarint(5);
      final muted = vf.firstVarint(6);
      _telemetryController.add(
        TvLiveTelemetry(
          volumeLevel: level,
          maxVolume: maxVol,
          isMuted: muted != null ? muted != 0 : null,
          lastUpdated: DateTime.now(),
        ),
      );
    }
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
      throw const TvConnectionException('Not connected to Android TV.');
    }

    final keyCode = _mapCommandToAndroidKeyCode(command);
    if (keyCode == null) {
      throw UnsupportedFeatureException(
        'Android TV Remote v2 does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }

    if (isLongPress) {
      _writeFramed(_remoteSocket!, encodeRemoteKeyInject(keyCode, direction: 1));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      _writeFramed(_remoteSocket!, encodeRemoteKeyInject(keyCode, direction: 2));
    } else {
      _writeFramed(_remoteSocket!, encodeRemoteKeyInject(keyCode, direction: 3));
    }
    logger.debug('AndroidTV', 'Injected KeyEvent $keyCode (long=$isLongPress)');
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Android TV.');
    }
    // Send character-by-character Android KeyEvent injections (universally
    // supported across Android TV / Google TV apps including YouTube search).
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      final mapped = _mapCharToAndroidKey(char);
      if (mapped != null) {
        if (mapped.shift) {
          _writeFramed(_remoteSocket!, encodeRemoteKeyInject(59, direction: 1)); // SHIFT_LEFT down
        }
        _writeFramed(
          _remoteSocket!,
          encodeRemoteKeyInject(mapped.keyCode, direction: 3),
        );
        if (mapped.shift) {
          _writeFramed(_remoteSocket!, encodeRemoteKeyInject(59, direction: 2)); // SHIFT_LEFT up
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    // Android TV Remote Protocol v2 supports launching apps via deep link URI
    // (RemoteAppLinkLaunchRequest) but does not provide an endpoint to enumerate
    // installed packages. Return curated deep-link shortcuts.
    return TvApp.platformQuickShortcuts(TvPlatform.androidTv);
  }

  @override
  Future<void> launchApp(String appId) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Android TV.');
    }
    _writeFramed(_remoteSocket!, encodeRemoteAppLinkLaunch(appId));
    logger.info('AndroidTV', 'Sent RemoteAppLinkLaunchRequest: $appId');
  }

  @override
  Future<int?> measureLatencyMs() async {
    final ms = await networkService.probeTcpPort(_device.ip, _remotePort);
    if (ms != null) {
      _telemetryController.add(
        TvLiveTelemetry(latencyMs: ms, lastUpdated: DateTime.now()),
      );
    }
    return ms;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _remoteSub?.cancel();
    _remoteSub = null;
    try {
      await _remoteSocket?.close();
    } catch (_) {}
    _remoteSocket = null;
  }

  @override
  Future<void> dispose() async {
    await cancelPairing();
    await disconnect();
    await _pairingFrames.close();
    await _telemetryController.close();
    await _disconnectController.close();
  }

  void _writeFramed(SecureSocket socket, Uint8List payload) {
    final frame = BytesBuilder(copy: false)
      ..add(_ProtoCodec.encodeVarint(payload.length))
      ..add(payload);
    socket.add(frame.toBytes());
  }

  // --- Android TV Remote Protocol v2 Protobuf Message Encoders ---

  static Uint8List encodePairingRequest() {
    final req = _ProtoCodec.buildMessage([
      _ProtoCodec.stringField(1, AppConstants.androidTvServiceName),
      _ProtoCodec.stringField(2, AppConstants.clientDisplayName),
    ]);
    return _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 2), // protocol_version = 2
      _ProtoCodec.varintField(2, 200), // STATUS_OK
      _ProtoCodec.bytesField(10, req), // pairing_request
    ]);
  }

  static Uint8List encodePairingOption() {
    final encoding = _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 3), // ENCODING_TYPE_HEXADECIMAL
      _ProtoCodec.varintField(2, 6), // symbol_length = 6
    ]);
    final option = _ProtoCodec.buildMessage([
      _ProtoCodec.bytesField(1, encoding), // input_encodings
      _ProtoCodec.varintField(3, 1), // preferred_role = ROLE_TYPE_INPUT
    ]);
    return _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 2),
      _ProtoCodec.varintField(2, 200),
      _ProtoCodec.bytesField(20, option),
    ]);
  }

  static Uint8List encodePairingConfiguration() {
    final encoding = _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 3), // ENCODING_TYPE_HEXADECIMAL
      _ProtoCodec.varintField(2, 6),
    ]);
    final config = _ProtoCodec.buildMessage([
      _ProtoCodec.bytesField(1, encoding),
      _ProtoCodec.varintField(2, 1), // client_role = ROLE_TYPE_INPUT
    ]);
    return _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 2),
      _ProtoCodec.varintField(2, 200),
      _ProtoCodec.bytesField(30, config),
    ]);
  }

  static Uint8List encodePairingSecret(Uint8List secret) {
    final payload = _ProtoCodec.buildMessage([
      _ProtoCodec.bytesField(1, secret),
    ]);
    return _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 2),
      _ProtoCodec.varintField(2, 200),
      _ProtoCodec.bytesField(40, payload),
    ]);
  }

  static Uint8List encodeRemoteConfigure() {
    final deviceInfo = _ProtoCodec.buildMessage([
      _ProtoCodec.stringField(1, 'Mobile'),
      _ProtoCodec.stringField(2, 'OmniRemote'),
      _ProtoCodec.varintField(3, 1),
      _ProtoCodec.stringField(4, '1.0'),
      _ProtoCodec.stringField(5, AppConstants.androidTvServiceName),
      _ProtoCodec.stringField(6, '1.0.0'),
    ]);
    final cfg = _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, 622),
      _ProtoCodec.bytesField(2, deviceInfo),
    ]);
    return _ProtoCodec.buildMessage([_ProtoCodec.bytesField(1, cfg)]);
  }

  static Uint8List encodeRemoteSetActive(int active) {
    final msg = _ProtoCodec.buildMessage([_ProtoCodec.varintField(1, active)]);
    return _ProtoCodec.buildMessage([_ProtoCodec.bytesField(2, msg)]);
  }

  static Uint8List encodeRemotePingResponse(int val1) {
    final msg = _ProtoCodec.buildMessage([_ProtoCodec.varintField(1, val1)]);
    return _ProtoCodec.buildMessage([_ProtoCodec.bytesField(9, msg)]);
  }

  static Uint8List encodeRemoteKeyInject(int keyCode, {int direction = 3}) {
    final msg = _ProtoCodec.buildMessage([
      _ProtoCodec.varintField(1, keyCode),
      _ProtoCodec.varintField(2, direction), // 1=START_LONG, 2=END_LONG, 3=SHORT
    ]);
    return _ProtoCodec.buildMessage([_ProtoCodec.bytesField(10, msg)]);
  }

  static Uint8List encodeRemoteAppLinkLaunch(String appLink) {
    final msg = _ProtoCodec.buildMessage([
      _ProtoCodec.stringField(1, appLink),
    ]);
    return _ProtoCodec.buildMessage([_ProtoCodec.bytesField(90, msg)]);
  }

  static int? _mapCommandToAndroidKeyCode(RemoteCommand cmd) {
    switch (cmd) {
      case RemoteCommand.powerToggle:
      case RemoteCommand.powerOff:
      case RemoteCommand.powerOn:
        return 26; // KEYCODE_POWER
      case RemoteCommand.volumeUp:
        return 24; // KEYCODE_VOLUME_UP
      case RemoteCommand.volumeDown:
        return 25; // KEYCODE_VOLUME_DOWN
      case RemoteCommand.muteToggle:
        return 164; // KEYCODE_VOLUME_MUTE
      case RemoteCommand.channelUp:
        return 166; // KEYCODE_CHANNEL_UP
      case RemoteCommand.channelDown:
        return 167; // KEYCODE_CHANNEL_DOWN
      case RemoteCommand.dpadUp:
        return 19; // KEYCODE_DPAD_UP
      case RemoteCommand.dpadDown:
        return 20; // KEYCODE_DPAD_DOWN
      case RemoteCommand.dpadLeft:
        return 21; // KEYCODE_DPAD_LEFT
      case RemoteCommand.dpadRight:
        return 22; // KEYCODE_DPAD_RIGHT
      case RemoteCommand.select:
        return 23; // KEYCODE_DPAD_CENTER
      case RemoteCommand.back:
        return 4; // KEYCODE_BACK
      case RemoteCommand.home:
        return 3; // KEYCODE_HOME
      case RemoteCommand.menu:
        return 82; // KEYCODE_MENU
      case RemoteCommand.settings:
        return 176; // KEYCODE_SETTINGS
      case RemoteCommand.play:
        return 126; // KEYCODE_MEDIA_PLAY
      case RemoteCommand.pause:
        return 127; // KEYCODE_MEDIA_PAUSE
      case RemoteCommand.playPause:
        return 85; // KEYCODE_MEDIA_PLAY_PAUSE
      case RemoteCommand.stop:
        return 86; // KEYCODE_MEDIA_STOP
      case RemoteCommand.rewind:
        return 89; // KEYCODE_MEDIA_REWIND
      case RemoteCommand.fastForward:
        return 90; // KEYCODE_MEDIA_FAST_FORWARD
      case RemoteCommand.previous:
        return 88; // KEYCODE_MEDIA_PREVIOUS
      case RemoteCommand.next:
        return 87; // KEYCODE_MEDIA_NEXT
      case RemoteCommand.inputSource:
        return 178; // KEYCODE_TV_INPUT
      case RemoteCommand.tvGuide:
        return 172; // KEYCODE_GUIDE
      case RemoteCommand.info:
        return 165; // KEYCODE_INFO
      case RemoteCommand.subtitles:
        return 175; // KEYCODE_CAPTIONS
      case RemoteCommand.voiceSearch:
        return 219; // KEYCODE_ASSIST
      case RemoteCommand.digit0:
        return 7;
      case RemoteCommand.digit1:
        return 8;
      case RemoteCommand.digit2:
        return 9;
      case RemoteCommand.digit3:
        return 10;
      case RemoteCommand.digit4:
        return 11;
      case RemoteCommand.digit5:
        return 12;
      case RemoteCommand.digit6:
        return 13;
      case RemoteCommand.digit7:
        return 14;
      case RemoteCommand.digit8:
        return 15;
      case RemoteCommand.digit9:
        return 16;
      case RemoteCommand.colorRed:
        return 183; // KEYCODE_PROG_RED
      case RemoteCommand.colorGreen:
        return 184; // KEYCODE_PROG_GREEN
      case RemoteCommand.colorYellow:
        return 185; // KEYCODE_PROG_YELLOW
      case RemoteCommand.colorBlue:
        return 186; // KEYCODE_PROG_BLUE
      case RemoteCommand.backspace:
        return 67; // KEYCODE_DEL
      case RemoteCommand.enter:
        return 66; // KEYCODE_ENTER
    }
  }

  static ({int keyCode, bool shift})? _mapCharToAndroidKey(String ch) {
    final code = ch.codeUnitAt(0);
    if (code >= 97 && code <= 122) {
      // a-z -> KEYCODE_A(29) .. KEYCODE_Z(54)
      return (keyCode: 29 + (code - 97), shift: false);
    }
    if (code >= 65 && code <= 90) {
      return (keyCode: 29 + (code - 65), shift: true);
    }
    if (code >= 48 && code <= 57) {
      // 0-9 -> KEYCODE_0(7) .. KEYCODE_9(16)
      return (keyCode: 7 + (code - 48), shift: false);
    }
    switch (ch) {
      case ' ':
        return (keyCode: 62, shift: false);
      case '.':
        return (keyCode: 56, shift: false);
      case ',':
        return (keyCode: 55, shift: false);
      case '-':
        return (keyCode: 69, shift: false);
      case '_':
        return (keyCode: 69, shift: true);
      case '@':
        return (keyCode: 77, shift: false);
      case '/':
        return (keyCode: 76, shift: false);
      case '!':
        return (keyCode: 8, shift: true);
      case '?':
        return (keyCode: 76, shift: true);
      case ':':
        return (keyCode: 74, shift: true);
      case ';':
        return (keyCode: 74, shift: false);
      case '\n':
        return (keyCode: 66, shift: false);
      default:
        return null;
    }
  }
}

/// Decodes varint-length-prefixed protobuf frames from a TCP/TLS byte stream.
class _VarintFrameDecoder {
  final List<int> _buffer = <int>[];

  void reset() => _buffer.clear();

  List<Uint8List> addChunk(Uint8List chunk) {
    _buffer.addAll(chunk);
    final frames = <Uint8List>[];
    while (true) {
      final header = _readVarint(_buffer, 0);
      if (header == null) break;
      final totalLen = header.bytesRead + header.value;
      if (_buffer.length < totalLen) break;
      final frame = Uint8List.fromList(
        _buffer.sublist(header.bytesRead, totalLen),
      );
      _buffer.removeRange(0, totalLen);
      frames.add(frame);
    }
    return frames;
  }

  static ({int value, int bytesRead})? _readVarint(List<int> buf, int offset) {
    var result = 0;
    var shift = 0;
    var idx = offset;
    while (idx < buf.length && shift < 35) {
      final b = buf[idx++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) {
        return (value: result, bytesRead: idx - offset);
      }
      shift += 7;
    }
    return null;
  }
}

/// Lightweight protobuf wire-format encoder/decoder (zero codegen overhead).
class _ProtoCodec {
  static Uint8List encodeVarint(int value) {
    final out = <int>[];
    var v = value;
    while (v >= 0x80) {
      out.add((v & 0x7F) | 0x80);
      v >>= 7;
    }
    out.add(v & 0x7F);
    return Uint8List.fromList(out);
  }

  static Uint8List varintField(int fieldNumber, int value) {
    final tag = (fieldNumber << 3) | 0;
    final b = BytesBuilder(copy: false)
      ..add(encodeVarint(tag))
      ..add(encodeVarint(value));
    return b.toBytes();
  }

  static Uint8List bytesField(int fieldNumber, Uint8List bytes) {
    final tag = (fieldNumber << 3) | 2;
    final b = BytesBuilder(copy: false)
      ..add(encodeVarint(tag))
      ..add(encodeVarint(bytes.length))
      ..add(bytes);
    return b.toBytes();
  }

  static Uint8List stringField(int fieldNumber, String value) =>
      bytesField(fieldNumber, Uint8List.fromList(utf8.encode(value)));

  static Uint8List buildMessage(List<Uint8List> fields) {
    final b = BytesBuilder(copy: false);
    for (final f in fields) {
      b.add(f);
    }
    return b.toBytes();
  }

  static _ParsedProto parseFields(Uint8List data) {
    final varints = <int, List<int>>{};
    final bytes = <int, List<Uint8List>>{};
    var idx = 0;
    while (idx < data.length) {
      final tagRes = _VarintFrameDecoder._readVarint(data, idx);
      if (tagRes == null) break;
      idx += tagRes.bytesRead;
      final fieldNum = tagRes.value >> 3;
      final wireType = tagRes.value & 0x07;

      if (wireType == 0) {
        final valRes = _VarintFrameDecoder._readVarint(data, idx);
        if (valRes == null) break;
        idx += valRes.bytesRead;
        varints.putIfAbsent(fieldNum, () => <int>[]).add(valRes.value);
      } else if (wireType == 2) {
        final lenRes = _VarintFrameDecoder._readVarint(data, idx);
        if (lenRes == null) break;
        idx += lenRes.bytesRead;
        if (idx + lenRes.value > data.length) break;
        bytes
            .putIfAbsent(fieldNum, () => <Uint8List>[])
            .add(Uint8List.sublistView(data, idx, idx + lenRes.value));
        idx += lenRes.value;
      } else if (wireType == 5) {
        idx += 4;
      } else if (wireType == 1) {
        idx += 8;
      } else {
        break;
      }
    }
    return _ParsedProto(varints, bytes);
  }
}

class _ParsedProto {
  const _ParsedProto(this.varints, this.bytes);

  final Map<int, List<int>> varints;
  final Map<int, List<Uint8List>> bytes;

  bool hasField(int field) =>
      varints.containsKey(field) || bytes.containsKey(field);

  int? firstVarint(int field) => varints[field]?.firstOrNull;

  Uint8List? firstBytes(int field) => bytes[field]?.firstOrNull;
}
