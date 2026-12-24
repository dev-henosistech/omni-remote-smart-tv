import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

import '../core/constants/app_constants.dart';
import '../core/errors/tv_exceptions.dart';
import '../core/logging/app_logger.dart';
import '../core/utils/network_info.dart';
import '../models/connection_state.dart';
import '../models/tv_capability.dart';
import '../models/tv_device.dart';
import 'network/device_discovery_service.dart';
import 'protocols/protocol_adapter_factory.dart';
import 'protocols/tv_protocol_adapter.dart';
import 'storage/device_storage_service.dart';
import 'storage/secure_token_storage.dart';

/// Manages the lifecycle of the active Smart TV connection:
/// - Connects using securely stored tokens (without re-pairing when authorized)
/// - Automatically reconciles dynamic DHCP IP changes via local rediscovery
/// - Monitors Wi-Fi disconnection events & heartbeats
/// - Auto-reconnects to the last connected TV when enabled
class TvConnectionManager {
  TvConnectionManager({
    required this.adapterFactory,
    required this.discoveryService,
    required this.storageService,
    required this.secureStorage,
    required this.networkInfoProvider,
    required this.logger,
  }) {
    _startConnectivityMonitor();
  }

  final ProtocolAdapterFactory adapterFactory;
  final DeviceDiscoveryService discoveryService;
  final DeviceStorageService storageService;
  final SecureTokenStorage secureStorage;
  final LocalNetworkInfoProvider networkInfoProvider;
  final AppLogger logger;

  TvProtocolAdapter? _activeAdapter;
  StreamSubscription<TvLiveTelemetry>? _telemetrySub;
  StreamSubscription<String>? _unexpectedDisconnectSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _heartbeatTimer;

  TvConnectionSnapshot _snapshot = const TvConnectionSnapshot();
  final StreamController<TvConnectionSnapshot> _stateController =
      StreamController<TvConnectionSnapshot>.broadcast();

  TvConnectionSnapshot get snapshot => _snapshot;
  Stream<TvConnectionSnapshot> get stateStream => _stateController.stream;
  TvProtocolAdapter? get activeAdapter => _activeAdapter;

  Set<TvCapability> get activeCapabilities =>
      _activeAdapter?.capabilities ?? const <TvCapability>{};

  void _emit(TvConnectionSnapshot next) {
    _snapshot = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void _startConnectivityMonitor() {
    try {
      _connectivitySub = networkInfoProvider.onConnectivityChanged.listen((
        results,
      ) {
        final hasLocalNet =
            results.contains(ConnectivityResult.wifi) ||
            results.contains(ConnectivityResult.ethernet);
        if (!hasLocalNet && _snapshot.isConnected) {
          logger.warn('ConnMgr', 'Wi-Fi disconnected while connected to TV');
          unawaited(
            _handleUnexpectedDisconnect(
              'Wi-Fi connection lost. Reconnect to your local Wi-Fi network.',
            ),
          );
        }
      });
    } catch (_) {
      // Ignore in headless test environments where connectivity plugin is absent.
    }
  }

  /// Connects to [device]. Throws [PairingRequiredException] when the TV
  /// needs user authorization or PIN pairing first.
  Future<void> connect(
    TvDevice device, {
    bool preferSecure = true,
    bool allowIpRediscovery = true,
  }) async {
    if (!device.isSupported) {
      final err = UnsupportedFeatureException(
        '${device.name} (${device.ip}) does not support a known local TV remote protocol.',
        featureName: 'TV Control',
        platformName: device.manufacturer,
      );
      _emit(
        TvConnectionSnapshot(
          status: TvConnectionStatus.error,
          device: device,
          errorMessage: err.message,
          recoveryHint: err.recoveryHint,
        ),
      );
      throw err;
    }

    await disconnect(clearSnapshot: false);
    _emit(
      TvConnectionSnapshot(
        status: TvConnectionStatus.connecting,
        device: device,
      ),
    );

    final token = await secureStorage.getAuthToken(device.id);
    TvDevice target = device;

    try {
      await _establishAdapterConnection(
        target,
        token: token,
        preferSecure: preferSecure,
      );
    } on PairingRequiredException catch (e) {
      _emit(
        TvConnectionSnapshot(
          status: TvConnectionStatus.pairingRequired,
          device: target,
          errorMessage: e.message,
          recoveryHint: e.recoveryHint,
        ),
      );
      rethrow;
    } on TvConnectionException catch (e) {
      // Handle dynamic DHCP IP address change for saved TVs: scan briefly to see
      // if the same physical TV (UDN/MAC) moved to a new LAN IP.
      if (allowIpRediscovery && target.isSaved) {
        logger.info(
          'ConnMgr',
          'Direct connection to ${target.ip} failed; checking for DHCP IP change...',
        );
        final relocated = await _tryRelocateDevice(target);
        if (relocated != null && relocated.ip != target.ip) {
          logger.info(
            'ConnMgr',
            'Relocated ${target.name} from ${target.ip} to ${relocated.ip}',
          );
          target = relocated;
          await _establishAdapterConnection(
            target,
            token: token,
            preferSecure: preferSecure,
          );
          return;
        }
      }
      _emit(
        TvConnectionSnapshot(
          status: TvConnectionStatus.error,
          device: target,
          errorMessage: e.message,
          recoveryHint: e.recoveryHint,
        ),
      );
      rethrow;
    }
  }

  Future<void> _establishAdapterConnection(
    TvDevice device, {
    required String? token,
    required bool preferSecure,
  }) async {
    final adapter = adapterFactory.createAdapter(device);
    try {
      await adapter.connect(authToken: token, preferSecure: preferSecure);
      await attachConnectedAdapter(adapter, issuedToken: token);
    } catch (_) {
      await adapter.dispose();
      rethrow;
    }
  }

  /// Adopts an already-connected adapter (e.g., right after pairing completes).
  Future<void> attachConnectedAdapter(
    TvProtocolAdapter adapter, {
    String? issuedToken,
  }) async {
    if (_activeAdapter != null && _activeAdapter != adapter) {
      await _teardownActiveAdapter();
    }
    _activeAdapter = adapter;

    final connectedDevice = adapter.device.copyWith(
      isSaved: true,
      isPaired: true,
      lastConnected: DateTime.now(),
      lastSeen: DateTime.now(),
    );

    if (issuedToken != null && issuedToken.isNotEmpty) {
      await secureStorage.saveAuthToken(connectedDevice.id, issuedToken);
    }
    await storageService.saveDevice(connectedDevice);
    await storageService.setLastConnectedDeviceId(connectedDevice.id);

    _telemetrySub = adapter.telemetryStream.listen((delta) {
      final prev = _snapshot.telemetry;
      _emit(
        _snapshot.copyWith(
          telemetry: prev.copyWith(
            isPoweredOn: delta.isPoweredOn,
            volumeLevel: delta.volumeLevel,
            maxVolume: delta.maxVolume,
            isMuted: delta.isMuted,
            activeAppName: delta.activeAppName,
            latencyMs: delta.latencyMs,
            lastUpdated: delta.lastUpdated ?? DateTime.now(),
          ),
        ),
      );
    });

    _unexpectedDisconnectSub = adapter.unexpectedDisconnectStream.listen((msg) {
      unawaited(_handleUnexpectedDisconnect(msg));
    });

    _emit(
      TvConnectionSnapshot(
        status: TvConnectionStatus.connected,
        device: connectedDevice,
        telemetry: _snapshot.telemetry,
      ),
    );
    _startHeartbeat();
    unawaited(adapter.measureLatencyMs());
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(AppConstants.heartbeatInterval, (_) async {
      final adapter = _activeAdapter;
      if (adapter == null || !adapter.isConnected) return;
      final latency = await adapter.measureLatencyMs();
      if (latency == null && _snapshot.isConnected) {
        logger.warn('ConnMgr', 'Heartbeat probe missed for ${adapter.device.ip}');
      }
    });
  }

  Future<void> _handleUnexpectedDisconnect(String reason) async {
    logger.warn('ConnMgr', 'Unexpected disconnect: $reason');
    final previousDevice = _snapshot.device;
    await _teardownActiveAdapter();
    _emit(
      TvConnectionSnapshot(
        status: TvConnectionStatus.disconnected,
        device: previousDevice,
        errorMessage: reason,
        recoveryHint: 'Tap Reconnect once both devices are on the same Wi-Fi network.',
      ),
    );
  }

  /// Attempts to reconnect to the last saved TV on startup when enabled.
  Future<bool> tryAutoReconnectLastDevice({bool preferSecure = true}) async {
    final lastDevice = await storageService.getLastConnectedDevice();
    if (lastDevice == null) return false;
    final netStatus = await networkInfoProvider.getStatus();
    if (!netStatus.isWifiConnected && netStatus.localIp == null) {
      return false;
    }
    try {
      logger.info(
        'ConnMgr',
        'Auto-reconnecting to last TV: ${lastDevice.name} (${lastDevice.ip})',
      );
      await connect(lastDevice, preferSecure: preferSecure);
      return true;
    } catch (e) {
      logger.info('ConnMgr', 'Auto-reconnect did not complete: $e');
      return false;
    }
  }

  Future<TvDevice?> _tryRelocateDevice(TvDevice target) async {
    try {
      List<TvDevice> latest = const <TvDevice>[];
      await for (final list in discoveryService.scanNetwork(
        timeout: const Duration(seconds: 4),
      )) {
        latest = list;
        for (final found in list) {
          if (target.matchesPhysicalDevice(found)) {
            return found.copyWith(id: target.id, isSaved: true);
          }
        }
      }
      for (final found in latest) {
        if (found.name.toLowerCase() == target.name.toLowerCase() &&
            found.platform == target.platform) {
          return found.copyWith(id: target.id, isSaved: true);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> disconnect({bool clearSnapshot = true}) async {
    await _teardownActiveAdapter();
    if (clearSnapshot) {
      _emit(const TvConnectionSnapshot(status: TvConnectionStatus.disconnected));
    }
  }

  Future<void> _teardownActiveAdapter() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    await _telemetrySub?.cancel();
    _telemetrySub = null;
    await _unexpectedDisconnectSub?.cancel();
    _unexpectedDisconnectSub = null;
    final old = _activeAdapter;
    _activeAdapter = null;
    if (old != null) {
      await old.dispose();
    }
  }

  Future<void> dispose() async {
    await _connectivitySub?.cancel();
    await _teardownActiveAdapter();
    await _stateController.close();
  }
}
