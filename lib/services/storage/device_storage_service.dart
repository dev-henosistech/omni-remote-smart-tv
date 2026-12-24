import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../models/app_settings.dart';
import '../../models/tv_device.dart';
import 'secure_token_storage.dart';

/// Persists saved Smart TVs, last-connected TV reference, favorite app IDs,
/// and user preferences while delegating secrets to [SecureTokenStorage].
class DeviceStorageService {
  DeviceStorageService({
    required this.secureStorage,
    SharedPreferences? preferences,
  }) : _prefs = preferences;

  final SecureTokenStorage secureStorage;
  SharedPreferences? _prefs;

  Future<SharedPreferences> _getPrefs() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  Future<List<TvDevice>> getSavedDevices() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(AppConstants.storageKeySavedDevices);
    if (raw == null || raw.isEmpty) return <TvDevice>[];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((m) => TvDevice.fromJson(m).copyWith(isSaved: true))
          .toList();
    } catch (_) {
      return <TvDevice>[];
    }
  }

  Future<void> saveDevice(TvDevice device) async {
    final devices = await getSavedDevices();
    final normalized = device.copyWith(isSaved: true);
    final idx = devices.indexWhere((d) => d.matchesPhysicalDevice(normalized));
    if (idx >= 0) {
      // Preserve MAC address / pairing metadata if newer discovery didn't report it.
      final existing = devices[idx];
      devices[idx] = normalized.copyWith(
        id: existing.id,
        macAddress: normalized.macAddress ?? existing.macAddress,
        udn: normalized.udn ?? existing.udn,
        isPaired: normalized.isPaired || existing.isPaired,
        lastConnected: normalized.lastConnected ?? existing.lastConnected,
      );
    } else {
      devices.add(normalized);
    }
    await _persistDevices(devices);
  }

  /// Updates a saved device's IP address when DHCP assigns a new address.
  Future<TvDevice?> updateDeviceIpIfMatched(TvDevice discovered) async {
    final devices = await getSavedDevices();
    final idx = devices.indexWhere((d) => d.matchesPhysicalDevice(discovered));
    if (idx < 0) return null;

    final existing = devices[idx];
    final updated = existing.copyWith(
      ip: discovered.ip,
      port: discovered.port != 0 ? discovered.port : existing.port,
      name: discovered.name.isNotEmpty ? discovered.name : existing.name,
      macAddress: discovered.macAddress ?? existing.macAddress,
      udn: discovered.udn ?? existing.udn,
      modelName: discovered.modelName.isNotEmpty
          ? discovered.modelName
          : existing.modelName,
      lastSeen: DateTime.now(),
    );
    devices[idx] = updated;
    await _persistDevices(devices);
    return updated;
  }

  Future<void> removeSavedDevice(String deviceId) async {
    final devices = await getSavedDevices();
    devices.removeWhere((d) => d.id == deviceId);
    await _persistDevices(devices);
    await secureStorage.deleteAuthToken(deviceId);

    final lastId = await getLastConnectedDeviceId();
    if (lastId == deviceId) {
      final prefs = await _getPrefs();
      await prefs.remove(AppConstants.storageKeyLastConnectedId);
    }
  }

  Future<void> setLastConnectedDeviceId(String deviceId) async {
    final prefs = await _getPrefs();
    await prefs.setString(AppConstants.storageKeyLastConnectedId, deviceId);
  }

  Future<String?> getLastConnectedDeviceId() async {
    final prefs = await _getPrefs();
    return prefs.getString(AppConstants.storageKeyLastConnectedId);
  }

  Future<TvDevice?> getLastConnectedDevice() async {
    final id = await getLastConnectedDeviceId();
    if (id == null) return null;
    final devices = await getSavedDevices();
    for (final d in devices) {
      if (d.id == id) return d;
    }
    return null;
  }

  Future<Set<String>> getFavoriteAppIds(String deviceId) async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(AppConstants.storageKeyFavoriteApps);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final list = map[deviceId];
      if (list is List) {
        return list.map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  Future<void> toggleFavoriteApp(String deviceId, String appId) async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(AppConstants.storageKeyFavoriteApps);
    final Map<String, dynamic> map = (raw != null && raw.isNotEmpty)
        ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
        : <String, dynamic>{};

    final current = ((map[deviceId] as List?) ?? <dynamic>[])
        .map((e) => e.toString())
        .toSet();
    if (current.contains(appId)) {
      current.remove(appId);
    } else {
      current.add(appId);
    }
    map[deviceId] = current.toList();
    await prefs.setString(AppConstants.storageKeyFavoriteApps, jsonEncode(map));
  }

  Future<AppSettings> loadSettings() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(AppConstants.storageKeySettings);
    if (raw == null || raw.isEmpty) return const AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const AppSettings();
    }
  }

  Future<void> saveSettings(AppSettings settings) async {
    final prefs = await _getPrefs();
    await prefs.setString(
      AppConstants.storageKeySettings,
      jsonEncode(settings.toJson()),
    );
  }

  Future<void> _persistDevices(List<TvDevice> devices) async {
    final prefs = await _getPrefs();
    await prefs.setString(
      AppConstants.storageKeySavedDevices,
      jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
  }
}
