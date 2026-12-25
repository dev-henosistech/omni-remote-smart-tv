import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' as pc;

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
import '../storage/secure_token_storage.dart';
import 'tv_protocol_adapter.dart';

/// Real Amazon Fire TV / Android TV ADB-over-LAN adapter (`TCP :5555`).
///
/// Implements the official ADB wire protocol (`CNXN`, `AUTH`, `OPEN`, `WRTE`,
/// `OKAY`, `CLSE`) with RSA-2048 key authentication persisted in
/// [SecureTokenStorage]. Works with Amazon Fire TV Stick / Cube, Fire TV
/// Edition TVs (Toshiba/Insignia/Xiaomi/Onida), and Android TV boxes when
/// "ADB Debugging" is enabled in TV Developer Options.
class FireTvAdbAdapter extends TvProtocolAdapter {
  FireTvAdbAdapter({
    required this._device,
    required this.networkService,
    required this.secureStorage,
    required this.logger,
  });

  final TvDevice _device;
  final NetworkCommunicationService networkService;
  final SecureTokenStorage secureStorage;
  final AppLogger logger;

  Socket? _socket;
  StreamSubscription<Uint8List>? _sub;
  final List<int> _rxBuf = <int>[];
  final StreamController<_AdbPacket> _packets =
      StreamController<_AdbPacket>.broadcast();
  bool _connected = false;
  int _nextLocalId = 1;
  pc.RSAPrivateKey? _rsaPrivate;
  pc.RSAPublicKey? _rsaPublic;

  final StreamController<TvLiveTelemetry> _telemetryController =
      StreamController<TvLiveTelemetry>.broadcast();
  final StreamController<String> _disconnectController =
      StreamController<String>.broadcast();

  static const int _cmdCnxn = 0x4E584E43; // CNXN
  static const int _cmdAuth = 0x48545541; // AUTH
  static const int _cmdOpen = 0x4E45504F; // OPEN
  static const int _cmdOkay = 0x59414B4F; // OKAY
  static const int _cmdClse = 0x45534C43; // CLSE
  static const int _cmdWrte = 0x45545257; // WRTE

  static const int _authToken = 1;
  static const int _authSignature = 2;
  static const int _authRsaPublicKey = 3;

  static const String _adbKeyStorageId = '__omniremote_adb_rsa_key_v1__';

  int get _port =>
      _device.port > 0 ? _device.port : AppConstants.fireTvAdbPort;

  @override
  TvDevice get device => _device;

  @override
  bool get isConnected => _connected && _socket != null;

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
    TvCapability.listInstalledApps,
    TvCapability.launchApps,
    TvCapability.onScreenPromptPairing,
  };

  Future<void> _ensureRsaKeypair() async {
    if (_rsaPrivate != null && _rsaPublic != null) return;
    final stored = await secureStorage.getAuthToken(_adbKeyStorageId);
    if (stored != null && stored.isNotEmpty) {
      try {
        final map = jsonDecode(stored) as Map<String, dynamic>;
        final n = BigInt.parse(map['n'] as String, radix: 16);
        final e = BigInt.parse(map['e'] as String, radix: 16);
        final d = BigInt.parse(map['d'] as String, radix: 16);
        final p = BigInt.parse(map['p'] as String, radix: 16);
        final q = BigInt.parse(map['q'] as String, radix: 16);
        _rsaPublic = pc.RSAPublicKey(n, e);
        _rsaPrivate = pc.RSAPrivateKey(n, d, p, q);
        return;
      } catch (_) {}
    }

    final rng = pc.FortunaRandom();
    final dartRng = Random.secure();
    final seed = Uint8List.fromList(
      List<int>.generate(32, (_) => dartRng.nextInt(256)),
    );
    rng.seed(pc.KeyParameter(seed));
    final keyGen = pc.RSAKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          rng,
        ),
      );
    final pair = keyGen.generateKeyPair();
    _rsaPublic = pair.publicKey as pc.RSAPublicKey;
    _rsaPrivate = pair.privateKey as pc.RSAPrivateKey;

    await secureStorage.saveAuthToken(
      _adbKeyStorageId,
      jsonEncode({
        'n': _rsaPrivate!.modulus!.toRadixString(16),
        'e': _rsaPublic!.exponent!.toRadixString(16),
        'd': _rsaPrivate!.privateExponent!.toRadixString(16),
        'p': _rsaPrivate!.p!.toRadixString(16),
        'q': _rsaPrivate!.q!.toRadixString(16),
      }),
    );
  }

  @override
  Future<void> connect({String? authToken, bool preferSecure = true}) async {
    await disconnect();
    if (authToken == null || authToken.isEmpty) {
      throw const PairingRequiredException(
        'Fire TV / Android ADB requires approving the on-screen USB/Network Debugging dialog on your TV.',
        recoveryHint:
            'Enable Settings > My Fire TV > Developer Options > ADB Debugging, tap Pair, and select "Always allow" on your TV.',
      );
    }
    await _handshake(timeout: AppConstants.defaultConnectTimeout);
  }

  @override
  Future<PairingResult> startPairing({bool preferPin = true}) async {
    await disconnect();
    await _handshake(timeout: AppConstants.defaultPairingTimeout);
    return PairingResult(
      completed: true,
      token: 'adb_authorized_${DateTime.now().millisecondsSinceEpoch}',
      method: PairingMethod.tvOnScreenApproval,
      nextStage: PairingStage.succeeded,
      instructions: 'Authorized Fire TV / ADB connection.',
    );
  }

  Future<void> _handshake({required Duration timeout}) async {
    await _ensureRsaKeypair();
    final sw = Stopwatch()..start();
    try {
      _socket = await Socket.connect(
        _device.ip,
        _port,
        timeout: AppConstants.defaultConnectTimeout,
      );
    } on SocketException catch (e) {
      throw TvConnectionException(
        'Unable to reach Fire TV / ADB at ${_device.ip}:$_port: ${e.message}',
        cause: e,
        recoveryHint:
            'Make sure "ADB Debugging" is enabled in Fire TV / Android TV Developer Options.',
      );
    }

    _rxBuf.clear();
    _sub = _socket!.listen(
      _onBytes,
      onError: (Object err) {
        if (_connected) {
          _connected = false;
          _disconnectController.add('Fire TV ADB connection lost: $err');
        }
      },
      onDone: () {
        if (_connected) {
          _connected = false;
          _disconnectController.add('Fire TV ADB closed connection.');
        }
      },
    );

    // Send CNXN (version 0x01000000, maxdata 4096)
    _sendPacket(
      _cmdCnxn,
      0x01000000,
      4096,
      Uint8List.fromList(utf8.encode('host::OmniRemote\x00')),
    );

    bool sentPubKey = false;
    final deadline = DateTime.now().add(timeout);

    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      final pkt = await _packets.stream.first.timeout(
        remaining,
        onTimeout: () {
          throw const PairingRejectedException(
            'Timed out waiting for Fire TV ADB authorization.',
            recoveryHint:
                'Look at your TV screen and press OK on "Always allow from this computer".',
          );
        },
      );

      if (pkt.command == _cmdCnxn) {
        sw.stop();
        _connected = true;
        logger.info('FireTV', 'ADB connected to ${_device.name} (${_device.ip})');
        _telemetryController.add(
          TvLiveTelemetry(
            isPoweredOn: true,
            latencyMs: sw.elapsedMilliseconds,
            lastUpdated: DateTime.now(),
          ),
        );
        return;
      }

      if (pkt.command == _cmdAuth && pkt.arg0 == _authToken) {
        if (!sentPubKey) {
          // First try signing the 20-byte SHA-1 token with our persisted RSA key
          final sig = _signAdbToken(pkt.payload);
          _sendPacket(_cmdAuth, _authSignature, 0, sig);
          sentPubKey = true;
        } else {
          // TV didn't recognize our key yet -> send ADB RSA public key to show on-screen Allow dialog
          final pubPayload = _encodeAdbPublicKey(_rsaPublic!);
          _sendPacket(_cmdAuth, _authRsaPublicKey, 0, pubPayload);
        }
      }
    }

    await disconnect();
    throw const PairingRejectedException('Fire TV ADB authorization timed out.');
  }

  /// Runs a single ADB shell command (`shell:<command>\0`) and returns stdout.
  Future<String> _runShell(String command) async {
    if (!isConnected) {
      throw const TvConnectionException('Not connected to Fire TV / ADB.');
    }
    final localId = _nextLocalId++;
    final completer = Completer<String>();
    final outBuf = BytesBuilder(copy: false);
    int? remoteId;

    final sub = _packets.stream.listen((pkt) {
      if (pkt.arg1 != localId) return;
      if (pkt.command == _cmdOkay) {
        remoteId ??= pkt.arg0;
      } else if (pkt.command == _cmdWrte) {
        remoteId ??= pkt.arg0;
        outBuf.add(pkt.payload);
        _sendPacket(_cmdOkay, localId, remoteId!, Uint8List(0));
      } else if (pkt.command == _cmdClse) {
        if (!completer.isCompleted) {
          completer.complete(
            utf8.decode(outBuf.toBytes(), allowMalformed: true),
          );
        }
      }
    });

    _sendPacket(
      _cmdOpen,
      localId,
      0,
      Uint8List.fromList(utf8.encode('shell:$command\x00')),
    );

    try {
      return await completer.future.timeout(
        AppConstants.defaultCommandTimeout,
        onTimeout: () => utf8.decode(outBuf.toBytes(), allowMalformed: true),
      );
    } finally {
      await sub.cancel();
    }
  }

  void _onBytes(Uint8List chunk) {
    _rxBuf.addAll(chunk);
    while (_rxBuf.length >= 24) {
      final header = ByteData.sublistView(
        Uint8List.fromList(_rxBuf.sublist(0, 24)),
      );
      final cmd = header.getUint32(0, Endian.little);
      final arg0 = header.getUint32(4, Endian.little);
      final arg1 = header.getUint32(8, Endian.little);
      final dataLen = header.getUint32(12, Endian.little);
      if (_rxBuf.length < 24 + dataLen) return;
      final payload = Uint8List.fromList(_rxBuf.sublist(24, 24 + dataLen));
      _rxBuf.removeRange(0, 24 + dataLen);
      if (!_packets.isClosed) {
        _packets.add(_AdbPacket(cmd, arg0, arg1, payload));
      }
    }
  }

  void _sendPacket(int command, int arg0, int arg1, Uint8List payload) {
    var checksum = 0;
    for (final b in payload) {
      checksum = (checksum + b) & 0xFFFFFFFF;
    }
    final header = ByteData(24)
      ..setUint32(0, command, Endian.little)
      ..setUint32(4, arg0, Endian.little)
      ..setUint32(8, arg1, Endian.little)
      ..setUint32(12, payload.length, Endian.little)
      ..setUint32(16, checksum, Endian.little)
      ..setUint32(20, command ^ 0xFFFFFFFF, Endian.little);

    final out = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(payload);
    _socket?.add(out.toBytes());
  }

  /// Signs the 20-byte ADB AUTH token using PKCS#1 v1.5 SHA-1 DigestInfo + raw RSA.
  Uint8List _signAdbToken(Uint8List token) {
    // DigestInfo prefix for SHA-1 (RFC 3447): 30 21 30 09 06 05 2b 0e 03 02 1a 05 00 04 14
    const sha1Prefix = <int>[
      0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e,
      0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14,
    ];
    final t = <int>[...sha1Prefix, ...token];
    const k = 256; // 2048-bit RSA modulus length in bytes
    final psLen = k - t.length - 3;
    final em = Uint8List(k);
    em[0] = 0x00;
    em[1] = 0x01;
    for (var i = 0; i < psLen; i++) {
      em[2 + i] = 0xFF;
    }
    em[2 + psLen] = 0x00;
    em.setRange(3 + psLen, k, t);

    final engine = pc.RSAEngine()
      ..init(false, pc.PrivateKeyParameter<pc.RSAPrivateKey>(_rsaPrivate!));
    return engine.process(em);
  }

  /// Encodes an RSA-2048 public key into ADB's RSAPublicKey binary struct + base64.
  Uint8List _encodeAdbPublicKey(pc.RSAPublicKey pub) {
    const numWords = 64; // 2048 / 32
    final mod = pub.modulus!;
    final r32 = BigInt.one << 32;
    final n0inv = (r32 - (mod % r32).modInverse(r32)) % r32;
    final r = BigInt.one << 2048;
    final rr = (r * r) % mod;

    final struct = ByteData(4 + 4 + numWords * 4 + numWords * 4 + 4);
    var off = 0;
    struct.setUint32(off, numWords, Endian.little);
    off += 4;
    struct.setUint32(off, n0inv.toInt(), Endian.little);
    off += 4;

    var tmpN = mod;
    for (var i = 0; i < numWords; i++) {
      struct.setUint32(off, (tmpN & BigInt.from(0xFFFFFFFF)).toInt(), Endian.little);
      off += 4;
      tmpN >>= 32;
    }
    var tmpRr = rr;
    for (var i = 0; i < numWords; i++) {
      struct.setUint32(off, (tmpRr & BigInt.from(0xFFFFFFFF)).toInt(), Endian.little);
      off += 4;
      tmpRr >>= 32;
    }
    struct.setUint32(off, pub.exponent!.toInt(), Endian.little);

    final encoded = '${base64.encode(struct.buffer.asUint8List())} omniremote@mobile\x00';
    return Uint8List.fromList(utf8.encode(encoded));
  }

  @override
  Future<PairingResult> submitPairingCredential(String credential) =>
      startPairing();

  @override
  Future<void> cancelPairing() => disconnect();

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _sub?.cancel();
    _sub = null;
    try {
      await _socket?.close();
    } catch (_) {}
    _socket = null;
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
    final keyCode = _androidKeyCodes[command];
    if (keyCode == null) {
      throw UnsupportedFeatureException(
        'Fire TV ADB does not map "${command.displayName}".',
        featureName: command.displayName,
        platformName: _device.platform.displayName,
      );
    }
    final longFlag = isLongPress ? '--longpress ' : '';
    await _runShell('input keyevent $longFlag$keyCode');
    logger.debug('FireTV', 'ADB keyevent $keyCode (long=$isLongPress)');
  }

  @override
  Future<void> sendText(String text, {bool submitAfter = false}) async {
    // Escape shell metacharacters and encode spaces as %s per Android `input text`
    final escaped = text
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll("'", "\\'")
        .replaceAll(' ', '%s')
        .replaceAll('&', '\\&')
        .replaceAll(';', '\\;')
        .replaceAll('(', '\\(')
        .replaceAll(')', '\\)');
    await _runShell('input text "$escaped"');
    if (submitAfter) {
      await sendCommand(RemoteCommand.enter);
    }
  }

  @override
  Future<List<TvApp>> fetchInstalledApps() async {
    if (!isConnected) return const <TvApp>[];
    try {
      final out = await _runShell('pm list packages -3');
      final apps = <TvApp>[];
      for (final line in out.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('package:')) continue;
        final pkg = trimmed.substring(8).trim();
        if (pkg.isEmpty) continue;
        final label = pkg.split('.').last;
        final niceName = label.isNotEmpty
            ? '${label[0].toUpperCase()}${label.substring(1)}'
            : pkg;
        apps.add(TvApp(id: pkg, name: niceName));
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
    await _runShell('monkey -p $appId -c android.intent.category.LAUNCHER 1');
    logger.info('FireTV', 'Launched package $appId via ADB');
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

  static const Map<RemoteCommand, int> _androidKeyCodes = {
    RemoteCommand.powerToggle: 26,
    RemoteCommand.powerOn: 224,
    RemoteCommand.powerOff: 223,
    RemoteCommand.volumeUp: 24,
    RemoteCommand.volumeDown: 25,
    RemoteCommand.muteToggle: 164,
    RemoteCommand.channelUp: 166,
    RemoteCommand.channelDown: 167,
    RemoteCommand.dpadUp: 19,
    RemoteCommand.dpadDown: 20,
    RemoteCommand.dpadLeft: 21,
    RemoteCommand.dpadRight: 22,
    RemoteCommand.select: 23,
    RemoteCommand.back: 4,
    RemoteCommand.home: 3,
    RemoteCommand.menu: 82,
    RemoteCommand.settings: 176,
    RemoteCommand.play: 126,
    RemoteCommand.pause: 127,
    RemoteCommand.playPause: 85,
    RemoteCommand.stop: 86,
    RemoteCommand.rewind: 89,
    RemoteCommand.fastForward: 90,
    RemoteCommand.previous: 88,
    RemoteCommand.next: 87,
    RemoteCommand.inputSource: 178,
    RemoteCommand.tvGuide: 172,
    RemoteCommand.info: 165,
    RemoteCommand.subtitles: 175,
    RemoteCommand.voiceSearch: 84,
    RemoteCommand.digit0: 7,
    RemoteCommand.digit1: 8,
    RemoteCommand.digit2: 9,
    RemoteCommand.digit3: 10,
    RemoteCommand.digit4: 11,
    RemoteCommand.digit5: 12,
    RemoteCommand.digit6: 13,
    RemoteCommand.digit7: 14,
    RemoteCommand.digit8: 15,
    RemoteCommand.digit9: 16,
    RemoteCommand.colorRed: 183,
    RemoteCommand.colorGreen: 184,
    RemoteCommand.colorYellow: 185,
    RemoteCommand.colorBlue: 186,
    RemoteCommand.backspace: 67,
    RemoteCommand.enter: 66,
  };

  @override
  Future<void> dispose() async {
    await disconnect();
    await _packets.close();
    await _telemetryController.close();
    await _disconnectController.close();
  }
}

class _AdbPacket {
  const _AdbPacket(this.command, this.arg0, this.arg1, this.payload);

  final int command;
  final int arg0;
  final int arg1;
  final Uint8List payload;
}
