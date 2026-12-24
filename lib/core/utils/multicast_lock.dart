import 'dart:io';

import 'package:flutter/services.dart';

/// Acquires/releases Android's WifiManager.MulticastLock via platform channel
/// so UDP SSDP (239.255.255.250) and mDNS (224.0.0.251) responses are not
/// filtered out by the Wi-Fi chipset. No-op on non-Android platforms.
class MulticastLock {
  static const MethodChannel _channel = MethodChannel(
    'com.omniremote.smarttv/multicast',
  );

  bool _isHeld = false;
  bool get isHeld => _isHeld;

  Future<bool> acquire() async {
    if (!Platform.isAndroid) {
      return true;
    }
    try {
      final result = await _channel.invokeMethod<bool>('acquire');
      _isHeld = result ?? false;
      return _isHeld;
    } catch (_) {
      return false;
    }
  }

  Future<void> release() async {
    if (!Platform.isAndroid || !_isHeld) return;
    try {
      await _channel.invokeMethod<bool>('release');
    } catch (_) {
      // Ignore release failures during teardown.
    } finally {
      _isHeld = false;
    }
  }
}
