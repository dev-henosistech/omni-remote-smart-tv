import 'package:flutter/services.dart';

import '../core/errors/tv_exceptions.dart';
import '../core/logging/app_logger.dart';
import '../models/remote_command.dart';
import '../models/tv_app.dart';
import '../models/tv_capability.dart';
import '../models/tv_device.dart';
import '../models/tv_input_source.dart';
import 'network/network_communication_service.dart';
import 'protocols/tv_protocol_adapter.dart';
import 'tv_connection_manager.dart';

/// Dispatches verified remote control commands, touchpad pointer/swipe actions,
/// keyboard text input, Wake-on-LAN power-on, and TV app launches to the active
/// [TvProtocolAdapter] with optional haptic feedback.
class RemoteCommandService {
  RemoteCommandService({
    required this.connectionManager,
    required this.networkService,
    required this.logger,
  });

  final TvConnectionManager connectionManager;
  final NetworkCommunicationService networkService;
  final AppLogger logger;

  bool hapticsEnabled = true;

  TvProtocolAdapter _requireAdapter() {
    final adapter = connectionManager.activeAdapter;
    if (adapter == null || !adapter.isConnected) {
      throw const TvConnectionException(
        'No Smart TV is currently connected.',
        recoveryHint: 'Select and connect to a TV on the Discovery screen first.',
      );
    }
    return adapter;
  }

  Future<void> _haptic({bool heavy = false}) async {
    if (!hapticsEnabled) return;
    try {
      if (heavy) {
        await HapticFeedback.mediumImpact();
      } else {
        await HapticFeedback.lightImpact();
      }
    } catch (_) {}
  }

  bool supports(TvCapability capability) {
    return connectionManager.activeCapabilities.contains(capability);
  }

  Future<void> sendCommand(
    RemoteCommand command, {
    bool isLongPress = false,
  }) async {
    // Allow Wake-on-LAN Power On even if the TV is asleep and socket is closed.
    if (command == RemoteCommand.powerOn &&
        (connectionManager.activeAdapter == null ||
            !connectionManager.activeAdapter!.isConnected)) {
      final device = connectionManager.snapshot.device;
      if (device != null && device.hasValidMac) {
        await _haptic(heavy: true);
        await networkService.sendWakeOnLan(device.macAddress!);
        return;
      }
    }

    final adapter = _requireAdapter();
    await _haptic(
      heavy:
          command == RemoteCommand.powerToggle ||
          command == RemoteCommand.powerOff ||
          command == RemoteCommand.select ||
          isLongPress,
    );
    await adapter.sendCommand(command, isLongPress: isLongPress);
  }

  Future<void> sendWakeOnLanForDevice(TvDevice device) async {
    if (!device.hasValidMac) {
      throw const TvException(
        'No MAC address is stored for this TV. Wake-on-LAN requires a valid MAC address.',
        code: 'MISSING_MAC',
      );
    }
    await _haptic(heavy: true);
    await networkService.sendWakeOnLan(device.macAddress!);
  }

  Future<void> sendText(String text, {bool submitAfter = false}) async {
    final adapter = _requireAdapter();
    if (!adapter.capabilities.contains(TvCapability.textInput)) {
      throw UnsupportedFeatureException(
        '${adapter.device.platform.displayName} does not support text input over the local network.',
        featureName: 'Text Input',
        platformName: adapter.device.platform.displayName,
      );
    }
    await _haptic();
    await adapter.sendText(text, submitAfter: submitAfter);
  }

  Future<void> sendPointerMove(double dx, double dy) async {
    final adapter = _requireAdapter();
    if (!adapter.capabilities.contains(TvCapability.touchpadPointer)) {
      throw UnsupportedFeatureException(
        '${adapter.device.platform.displayName} does not support cursor pointer movement. Use Swipe mode instead.',
        featureName: 'Pointer Mode',
        platformName: adapter.device.platform.displayName,
      );
    }
    await adapter.sendPointerMove(dx, dy);
  }

  Future<void> sendPointerClick() async {
    final adapter = _requireAdapter();
    await _haptic(heavy: true);
    await adapter.sendPointerClick();
  }

  Future<void> sendScroll(double dx, double dy) async {
    final adapter = _requireAdapter();
    if (adapter.capabilities.contains(TvCapability.twoFingerScroll)) {
      await adapter.sendScroll(dx, dy);
      return;
    }
    // Graceful fallback: map strong vertical/horizontal two-finger scroll
    // to D-pad navigation steps on platforms without native scroll sockets.
    if (dy.abs() >= dx.abs()) {
      await adapter.sendCommand(
        dy < 0 ? RemoteCommand.dpadDown : RemoteCommand.dpadUp,
      );
    } else {
      await adapter.sendCommand(
        dx < 0 ? RemoteCommand.dpadRight : RemoteCommand.dpadLeft,
      );
    }
  }

  Future<void> setVolume(int level) async {
    final adapter = _requireAdapter();
    if (!adapter.capabilities.contains(TvCapability.volumeAbsolute)) {
      throw UnsupportedFeatureException(
        '${adapter.device.platform.displayName} does not support setting an exact volume level.',
        featureName: 'Direct Volume Slider',
        platformName: adapter.device.platform.displayName,
      );
    }
    await adapter.setVolume(level);
  }

  Future<List<TvInputSource>> fetchInputSources() async {
    final adapter = _requireAdapter();
    return adapter.fetchInputSources();
  }

  Future<void> selectInputSource(String inputId) async {
    final adapter = _requireAdapter();
    await _haptic(heavy: true);
    await adapter.selectInputSource(inputId);
  }

  Future<List<TvApp>> fetchInstalledApps() async {
    final adapter = _requireAdapter();
    return adapter.fetchInstalledApps();
  }

  Future<void> launchApp(String appId) async {
    final adapter = _requireAdapter();
    if (!adapter.capabilities.contains(TvCapability.launchApps)) {
      throw UnsupportedFeatureException(
        '${adapter.device.platform.displayName} does not support remote app launching.',
        featureName: 'Launch Apps',
        platformName: adapter.device.platform.displayName,
      );
    }
    await _haptic(heavy: true);
    await adapter.launchApp(appId);
  }
}
