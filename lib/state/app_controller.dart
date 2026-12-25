import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/errors/tv_exceptions.dart';
import '../core/logging/app_logger.dart';
import '../core/utils/network_info.dart';
import '../models/app_settings.dart';
import '../models/connection_state.dart';
import '../models/pairing_session.dart';
import '../models/remote_command.dart';
import '../models/tv_app.dart';
import '../models/tv_capability.dart';
import '../models/tv_device.dart';
import '../models/tv_input_source.dart';
import '../models/tv_platform.dart';
import '../services/network/device_discovery_service.dart';
import '../services/network/network_communication_service.dart';
import '../services/pairing_service.dart';
import '../services/protocols/protocol_adapter_factory.dart';
import '../services/remote_command_service.dart';
import '../services/storage/device_storage_service.dart';
import '../services/storage/secure_token_storage.dart';
import '../services/tv_connection_manager.dart';

/// Top-level reactive state controller coordinating discovery, saved devices,
/// pairing, live connection state, installed TV apps, settings, and diagnostics.
class AppController extends ChangeNotifier {
  AppController({
    required this.logger,
    required this.networkInfoProvider,
    required this.networkService,
    required this.secureStorage,
    required this.storageService,
    required this.discoveryService,
    required this.connectionManager,
    required this.pairingService,
    required this.commandService,
  }) {
    _connSub = connectionManager.stateStream.listen((snap) {
      _connection = snap;
      if (snap.isConnected && snap.device != null) {
        unawaited(loadSavedDevices());
        unawaited(loadInstalledApps());
      }
      notifyListeners();
    });

    _pairingSub = pairingService.sessionStream.listen((session) {
      _pairingSession = session;
      notifyListeners();
    });
  }

  /// Creates the full production dependency graph.
  factory AppController.createProduction() {
    final logger = AppLogger();
    final networkInfo = LocalNetworkInfoProvider();
    final netService = NetworkCommunicationService(logger: logger);
    final secure = SecureTokenStorage();
    final storage = DeviceStorageService(secureStorage: secure);
    final discovery = DeviceDiscoveryService(
      networkService: netService,
      storageService: storage,
      networkInfoProvider: networkInfo,
      logger: logger,
    );
    final factory = ProtocolAdapterFactory(
      networkService: netService,
      secureStorage: secure,
      logger: logger,
    );
    final connMgr = TvConnectionManager(
      adapterFactory: factory,
      discoveryService: discovery,
      storageService: storage,
      secureStorage: secure,
      networkInfoProvider: networkInfo,
      logger: logger,
    );
    final pairing = PairingService(
      adapterFactory: factory,
      connectionManager: connMgr,
      secureStorage: secure,
      logger: logger,
    );
    final command = RemoteCommandService(
      connectionManager: connMgr,
      networkService: netService,
      logger: logger,
    );

    return AppController(
      logger: logger,
      networkInfoProvider: networkInfo,
      networkService: netService,
      secureStorage: secure,
      storageService: storage,
      discoveryService: discovery,
      connectionManager: connMgr,
      pairingService: pairing,
      commandService: command,
    );
  }

  final AppLogger logger;
  final LocalNetworkInfoProvider networkInfoProvider;
  final NetworkCommunicationService networkService;
  final SecureTokenStorage secureStorage;
  final DeviceStorageService storageService;
  final DeviceDiscoveryService discoveryService;
  final TvConnectionManager connectionManager;
  final PairingService pairingService;
  final RemoteCommandService commandService;

  StreamSubscription<TvConnectionSnapshot>? _connSub;
  StreamSubscription<PairingSession?>? _pairingSub;
  StreamSubscription<List<TvDevice>>? _scanSub;
  StreamSubscription<({List<TvDevice> devices, double progress})>? _deepScanSub;

  LocalNetworkStatus _networkStatus = const LocalNetworkStatus(
    isWifiConnected: false,
  );
  TvConnectionSnapshot _connection = const TvConnectionSnapshot();
  PairingSession? _pairingSession;
  AppSettings _settings = const AppSettings();
  List<TvDevice> _discoveredDevices = const <TvDevice>[];
  List<TvDevice> _savedDevices = const <TvDevice>[];
  List<TvApp> _installedApps = const <TvApp>[];
  Set<String> _favoriteAppIds = const <String>{};
  bool _isScanning = false;
  bool _isDeepScanning = false;
  double _deepScanProgress = 0;
  bool _isLoadingApps = false;
  String? _lastError;
  String? _lastActionBanner;
  bool _initialized = false;

  LocalNetworkStatus get networkStatus => _networkStatus;
  TvConnectionSnapshot get connection => _connection;
  PairingSession? get pairingSession => _pairingSession;
  AppSettings get settings => _settings;
  List<TvDevice> get discoveredDevices => _discoveredDevices;
  List<TvDevice> get savedDevices => _savedDevices;
  List<TvApp> get installedApps => _installedApps;
  Set<String> get favoriteAppIds => _favoriteAppIds;
  bool get isScanning => _isScanning;
  bool get isDeepScanning => _isDeepScanning;
  double get deepScanProgress => _deepScanProgress;
  bool get isLoadingApps => _isLoadingApps;
  String? get lastError => _lastError;
  String? get lastActionBanner => _lastActionBanner;
  bool get isInitialized => _initialized;

  Set<TvCapability> get activeCapabilities =>
      connectionManager.activeCapabilities;

  bool supports(TvCapability capability) =>
      activeCapabilities.contains(capability);

  /// Bootstraps settings, saved devices, local Wi-Fi status, and optional
  /// auto-reconnection to the last connected Smart TV.
  Future<void> initialize() async {
    if (_initialized) return;
    _settings = await storageService.loadSettings();
    logger.verboseEnabled = _settings.verboseLogging;
    commandService.hapticsEnabled = _settings.hapticFeedback;

    await refreshNetworkStatus();
    await loadSavedDevices();
    _initialized = true;
    notifyListeners();

    if (_settings.autoReconnect) {
      unawaited(
        connectionManager.tryAutoReconnectLastDevice(
          preferSecure: _settings.preferSecureConnections,
        ),
      );
    }
  }

  Future<void> refreshNetworkStatus() async {
    _networkStatus = await networkInfoProvider.getStatus();
    notifyListeners();
  }

  Future<void> loadSavedDevices() async {
    _savedDevices = await storageService.getSavedDevices();
    notifyListeners();
  }

  /// Starts a real SSDP + mDNS + (on iOS) parallel LAN sweep over local Wi-Fi.
  Future<void> startDiscovery() async {
    await _scanSub?.cancel();
    await _deepScanSub?.cancel();
    _deepScanSub = null;
    await refreshNetworkStatus();
    _lastError = null;
    _isScanning = true;
    _isDeepScanning = false;
    _deepScanProgress = 0;
    _discoveredDevices = const <TvDevice>[];
    notifyListeners();

    try {
      final stream = discoveryService.scanNetwork(
        timeout: Duration(seconds: _settings.discoveryTimeoutSeconds),
        onProgress: (progress) {
          _deepScanProgress = progress;
          notifyListeners();
        },
      );
      _scanSub = stream.listen(
        (devices) {
          _discoveredDevices = devices;
          notifyListeners();
        },
        onError: (Object err) {
          _lastError = err is TvException ? err.message : err.toString();
          _isScanning = false;
          notifyListeners();
        },
        onDone: () {
          _isScanning = false;
          if (_deepScanProgress > 0) {
            _deepScanProgress = 1.0;
          }
          notifyListeners();
        },
      );
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      _isScanning = false;
      notifyListeners();
    }
  }

  Future<void> stopDiscovery() async {
    await _scanSub?.cancel();
    _scanSub = null;
    await _deepScanSub?.cancel();
    _deepScanSub = null;
    _isScanning = false;
    _isDeepScanning = false;
    _deepScanProgress = 0;
    notifyListeners();
  }

  /// Active `/24` subnet scan for routers that drop SSDP/mDNS multicast packets.
  Future<void> startDeepLanScan() async {
    await stopDiscovery();
    await refreshNetworkStatus();
    _lastError = null;
    _isDeepScanning = true;
    _deepScanProgress = 0;
    notifyListeners();

    try {
      final existingByIp = {for (final d in _discoveredDevices) d.ip: d};
      _deepScanSub = discoveryService.deepScanSubnet().listen(
        (update) {
          _deepScanProgress = update.progress;
          for (final dev in update.devices) {
            existingByIp[dev.ip] = dev;
          }
          _discoveredDevices = existingByIp.values.toList();
          notifyListeners();
        },
        onError: (Object err) {
          _lastError = err is TvException ? err.message : err.toString();
          _isDeepScanning = false;
          notifyListeners();
        },
        onDone: () {
          _isDeepScanning = false;
          _deepScanProgress = 1.0;
          notifyListeners();
        },
      );
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      _isDeepScanning = false;
      notifyListeners();
    }
  }

  /// Probes a manually entered IP address on the local network.
  Future<TvDevice> probeManualDevice(
    String ip, {
    TvPlatform? platformHint,
  }) async {
    _lastError = null;
    notifyListeners();
    try {
      final device = await discoveryService.probeManualIp(
        ip,
        platformHint: platformHint,
      );
      final updatedList = List<TvDevice>.from(_discoveredDevices)
        ..removeWhere((d) => d.ip == device.ip)
        ..insert(0, device);
      _discoveredDevices = updatedList;
      notifyListeners();
      return device;
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// Connects to [device]. Returns `true` if connected immediately, or `false`
  /// if the UI should navigate to the Pairing Screen.
  Future<bool> connectToDevice(TvDevice device) async {
    _lastError = null;
    notifyListeners();
    try {
      await connectionManager.connect(
        device,
        preferSecure: _settings.preferSecureConnections,
      );
      return true;
    } on PairingRequiredException {
      return false;
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> disconnectDevice() async {
    await connectionManager.disconnect();
    _installedApps = const <TvApp>[];
    notifyListeners();
  }

  Future<PairingSession> startPairing(
    TvDevice device, {
    bool preferPin = true,
  }) {
    return pairingService.startPairing(device, preferPin: preferPin);
  }

  Future<PairingSession> submitPairingCredential(String credential) {
    return pairingService.submitCredential(credential);
  }

  Future<void> cancelPairing() => pairingService.cancelPairing();

  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    try {
      _lastError = null;
      await commandService.sendCommand(command, isLongPress: isLongPress);
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> sendText(String text, {bool submitAfter = false}) async {
    try {
      _lastError = null;
      await commandService.sendText(text, submitAfter: submitAfter);
    } catch (e) {
      _lastError = e is TvException ? e.message : e.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> sendPointerMove(double dx, double dy) async {
    final scaledDx = dx * _settings.touchpadSensitivity;
    final scaledDy = dy * _settings.touchpadSensitivity;
    await commandService.sendPointerMove(scaledDx, scaledDy);
  }

  Future<void> sendPointerClick() => commandService.sendPointerClick();

  Future<void> sendScroll(double dx, double dy) =>
      commandService.sendScroll(dx, dy);

  Future<void> setVolume(int level) => commandService.setVolume(level);

  Future<List<TvInputSource>> fetchInputSources() =>
      commandService.fetchInputSources();

  Future<void> selectInputSource(String inputId) =>
      commandService.selectInputSource(inputId);

  Future<void> loadInstalledApps() async {
    final dev = _connection.device;
    if (!_connection.isConnected || dev == null) return;
    _isLoadingApps = true;
    notifyListeners();
    try {
      _favoriteAppIds = await storageService.getFavoriteAppIds(dev.id);
      final fetched = await commandService.fetchInstalledApps();
      _installedApps = fetched
          .map((a) => a.copyWith(isFavorite: _favoriteAppIds.contains(a.id)))
          .toList();
    } catch (e) {
      logger.warn('Apps', 'Could not load installed apps', e);
      _installedApps = TvApp.platformQuickShortcuts(dev.platform)
          .map((a) => a.copyWith(isFavorite: _favoriteAppIds.contains(a.id)))
          .toList();
    } finally {
      _isLoadingApps = false;
      notifyListeners();
    }
  }

  Future<void> launchApp(TvApp app) async {
    await commandService.launchApp(app.id);
    _lastActionBanner = 'Launching ${app.name}...';
    notifyListeners();
  }

  Future<void> toggleFavoriteApp(TvApp app) async {
    final dev = _connection.device;
    if (dev == null) return;
    await storageService.toggleFavoriteApp(dev.id, app.id);
    _favoriteAppIds = await storageService.getFavoriteAppIds(dev.id);
    _installedApps = _installedApps
        .map((a) => a.copyWith(isFavorite: _favoriteAppIds.contains(a.id)))
        .toList();
    notifyListeners();
  }

  Future<void> updateSavedDeviceMac(TvDevice device, String macAddress) async {
    final updated = device.copyWith(macAddress: macAddress.trim());
    await storageService.saveDevice(updated);
    await loadSavedDevices();
  }

  Future<void> removeSavedDevice(String deviceId) async {
    if (_connection.device?.id == deviceId) {
      await disconnectDevice();
    }
    await storageService.removeSavedDevice(deviceId);
    await loadSavedDevices();
  }

  Future<void> sendWakeOnLan(TvDevice device) =>
      commandService.sendWakeOnLanForDevice(device);

  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    logger.verboseEnabled = next.verboseLogging;
    commandService.hapticsEnabled = next.hapticFeedback;
    await storageService.saveSettings(next);
    notifyListeners();
  }

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _deepScanSub?.cancel();
    _connSub?.cancel();
    _pairingSub?.cancel();
    unawaited(pairingService.dispose());
    unawaited(connectionManager.dispose());
    super.dispose();
  }
}
