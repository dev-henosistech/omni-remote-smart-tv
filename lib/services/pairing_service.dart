import 'dart:async';

import '../core/errors/tv_exceptions.dart';
import '../core/logging/app_logger.dart';
import '../models/pairing_session.dart';
import '../models/tv_device.dart';
import '../models/tv_platform.dart';
import 'protocols/protocol_adapter_factory.dart';
import 'protocols/tv_protocol_adapter.dart';
import 'storage/secure_token_storage.dart';
import 'tv_connection_manager.dart';

/// Manages real Smart TV pairing flows (PIN verification, on-screen Allow
/// approval, and Pre-Shared Key auth) and secure token persistence.
class PairingService {
  PairingService({
    required this.adapterFactory,
    required this.connectionManager,
    required this.secureStorage,
    required this.logger,
  });

  final ProtocolAdapterFactory adapterFactory;
  final TvConnectionManager connectionManager;
  final SecureTokenStorage secureStorage;
  final AppLogger logger;

  TvProtocolAdapter? _pairingAdapter;
  PairingSession? _session;
  final StreamController<PairingSession?> _sessionController =
      StreamController<PairingSession?>.broadcast();

  PairingSession? get currentSession => _session;
  Stream<PairingSession?> get sessionStream => _sessionController.stream;

  void _emit(PairingSession? session) {
    _session = session;
    if (!_sessionController.isClosed) {
      _sessionController.add(session);
    }
  }

  /// Starts pairing with [device]. Depending on the TV platform, this displays
  /// a PIN on the TV, triggers an on-screen Allow prompt, or prepares PSK entry.
  Future<PairingSession> startPairing(
    TvDevice device, {
    bool preferPin = true,
  }) async {
    await cancelPairing();

    final defaultMethod = _defaultMethodFor(device.platform, preferPin: preferPin);
    _emit(
      PairingSession(
        device: device,
        method: defaultMethod,
        stage: PairingStage.initiating,
        instructions: _initialInstructionsFor(device.platform, defaultMethod),
        pinLength: device.platform == TvPlatform.androidTv
            ? 6
            : (device.platform == TvPlatform.lgWebOs ? 8 : 4),
        isHexPin: device.platform == TvPlatform.androidTv,
      ),
    );

    final adapter = adapterFactory.createAdapter(device);
    _pairingAdapter = adapter;

    try {
      if (defaultMethod == PairingMethod.tvOnScreenApproval) {
        _emit(
          _session!.copyWith(
            stage: PairingStage.awaitingTvApproval,
            instructions: _initialInstructionsFor(
              device.platform,
              PairingMethod.tvOnScreenApproval,
            ),
          ),
        );
      }

      final result = await adapter.startPairing(preferPin: preferPin);
      if (result.completed) {
        await _completeWithAdapter(adapter, result);
        return _session!;
      }

      final updated = _session!.copyWith(
        method: result.method,
        stage: result.nextStage,
        instructions: result.instructions,
        pinLength: result.pinLength,
        isHexPin: result.isHexPin,
        clearError: true,
      );
      _emit(updated);
      return updated;
    } on PairingRejectedException catch (e) {
      logger.warn('Pairing', 'Pairing rejected by ${device.name}: ${e.message}');
      final failed = _session!.copyWith(
        stage: PairingStage.rejected,
        errorMessage: e.message,
      );
      _emit(failed);
      await _disposePairingAdapter();
      return failed;
    } catch (e) {
      logger.error('Pairing', 'Failed starting pairing with ${device.name}', e);
      final failed = _session!.copyWith(
        stage: PairingStage.failed,
        errorMessage: e is TvException ? e.message : e.toString(),
      );
      _emit(failed);
      await _disposePairingAdapter();
      return failed;
    }
  }

  /// Submits the PIN or Pre-Shared Key entered by the user.
  Future<PairingSession> submitCredential(String credential) async {
    final adapter = _pairingAdapter;
    final session = _session;
    if (adapter == null || session == null) {
      throw const TvException(
        'No active pairing session. Start pairing again.',
        code: 'NO_PAIRING_SESSION',
      );
    }

    _emit(session.copyWith(stage: PairingStage.verifying, clearError: true));

    try {
      final result = await adapter.submitPairingCredential(credential);
      if (result.completed) {
        await _completeWithAdapter(adapter, result);
        return _session!;
      }
      final updated = _session!.copyWith(
        stage: result.nextStage,
        instructions: result.instructions,
      );
      _emit(updated);
      return updated;
    } on PairingRejectedException catch (e) {
      final rejected = _session!.copyWith(
        stage: PairingStage.awaitingUserInput,
        errorMessage: e.message,
      );
      _emit(rejected);
      return rejected;
    } catch (e) {
      final failed = _session!.copyWith(
        stage: PairingStage.failed,
        errorMessage: e is TvException ? e.message : e.toString(),
      );
      _emit(failed);
      await _disposePairingAdapter();
      return failed;
    }
  }

  Future<void> _completeWithAdapter(
    TvProtocolAdapter adapter,
    PairingResult result,
  ) async {
    final token = result.token;
    if (token != null && token.isNotEmpty) {
      await secureStorage.saveAuthToken(adapter.device.id, token);
    }
    // Hand over the live connected adapter directly to the connection manager.
    _pairingAdapter = null;
    await connectionManager.attachConnectedAdapter(adapter, issuedToken: token);

    _emit(
      _session!.copyWith(
        stage: PairingStage.succeeded,
        instructions: result.instructions.isNotEmpty
            ? result.instructions
            : 'Paired and connected to ${adapter.device.name}.',
        clearError: true,
      ),
    );
    logger.info('Pairing', 'Paired successfully with ${adapter.device.name}');
  }

  Future<void> cancelPairing() async {
    await _disposePairingAdapter();
    _emit(null);
  }

  Future<void> _disposePairingAdapter() async {
    final adapter = _pairingAdapter;
    _pairingAdapter = null;
    if (adapter != null) {
      try {
        await adapter.cancelPairing();
        await adapter.dispose();
      } catch (_) {}
    }
  }

  PairingMethod _defaultMethodFor(TvPlatform platform, {required bool preferPin}) {
    switch (platform) {
      case TvPlatform.androidTv:
      case TvPlatform.vizioSmartCast:
      case TvPlatform.panasonicViera:
        return PairingMethod.pinEntry;
      case TvPlatform.samsungTizen:
      case TvPlatform.fireTvAdb:
        return PairingMethod.tvOnScreenApproval;
      case TvPlatform.lgWebOs:
        return preferPin
            ? PairingMethod.pinEntry
            : PairingMethod.tvOnScreenApproval;
      case TvPlatform.sonyBravia:
        return preferPin ? PairingMethod.pinEntry : PairingMethod.preSharedKey;
      case TvPlatform.roku:
      case TvPlatform.philipsJointSpace:
      case TvPlatform.dlnaUpnp:
      case TvPlatform.unknown:
        return PairingMethod.none;
    }
  }

  String _initialInstructionsFor(TvPlatform platform, PairingMethod method) {
    switch (platform) {
      case TvPlatform.androidTv:
        return 'Connecting to your Android TV / Google TV to display a 6-character pairing code on screen...';
      case TvPlatform.samsungTizen:
        return 'Look at your Samsung TV screen and press "Allow" using your physical remote to authorize OmniRemote.';
      case TvPlatform.fireTvAdb:
        return 'Look at your Fire TV / Android TV screen and select "Always allow from this computer" to authorize ADB control.';
      case TvPlatform.lgWebOs:
        if (method == PairingMethod.pinEntry) {
          return 'Requesting an 8-digit pairing PIN on your LG webOS TV screen...';
        }
        return 'Look at your LG webOS TV screen and select "Accept" to authorize OmniRemote.';
      case TvPlatform.sonyBravia:
        if (method == PairingMethod.preSharedKey) {
          return 'Enter your Sony Bravia Pre-Shared Key (configured in TV IP Control settings).';
        }
        return 'Requesting a 4-digit pairing PIN on your Sony Bravia TV screen...';
      case TvPlatform.vizioSmartCast:
        return 'Requesting a 4-digit pairing PIN at the top of your Vizio SmartCast TV screen...';
      case TvPlatform.panasonicViera:
        return 'Connecting to Panasonic Viera (requesting 4-digit PIN on 2018+ encrypted models)...';
      case TvPlatform.philipsJointSpace:
        return 'Connecting to Philips JointSpace TV over your local Wi-Fi...';
      case TvPlatform.dlnaUpnp:
        return 'Connecting to UPnP / DLNA Smart TV over your local Wi-Fi...';
      case TvPlatform.roku:
        return 'Connecting directly to Roku ECP over your local Wi-Fi network...';
      case TvPlatform.unknown:
        return 'Unsupported TV platform.';
    }
  }

  Future<void> dispose() async {
    await cancelPairing();
    await _sessionController.close();
  }
}
