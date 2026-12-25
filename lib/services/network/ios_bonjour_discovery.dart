import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/constants/app_constants.dart';
import '../../core/logging/app_logger.dart';
import '../../models/tv_device.dart';
import 'mdns_discovery.dart';

/// Native iOS Bonjour (mDNSResponder) discovery client backed by Swift's
/// `NetServiceBrowser` in `AppDelegate.swift`.
///
/// Unlike raw UDP multicast sockets (which iOS blocks without Apple's paid
/// `com.apple.developer.networking.multicast` entitlement), `NetServiceBrowser`
/// works on every iPhone with standard `NSLocalNetworkUsageDescription` and
/// `NSBonjourServices` entries and resolves exact friendly TV names.
class IosBonjourDiscovery {
  IosBonjourDiscovery({required this.logger});

  final AppLogger logger;

  static const MethodChannel _methodChannel = MethodChannel(
    'com.omniremote.smarttv/bonjour',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.omniremote.smarttv/bonjour_events',
  );

  Stream<TvDevice> discover({
    Duration timeout = AppConstants.defaultDiscoveryTimeout,
  }) async* {
    if (!Platform.isIOS) return;

    final controller = StreamController<TvDevice>();
    StreamSubscription<dynamic>? sub;
    final emittedKeys = <String>{};

    Future<void> run() async {
      try {
        sub = _eventChannel.receiveBroadcastStream().listen(
          (dynamic raw) {
            if (raw is! Map) return;
            final nativeErr = raw['error']?.toString();
            if (nativeErr != null && nativeErr.isNotEmpty) {
              logger.warn('iOSBonjour', nativeErr);
              return;
            }
            final name = raw['name']?.toString() ?? '';
            final type = raw['type']?.toString() ?? '';
            final ip = raw['ip']?.toString() ?? '';
            final port = (raw['port'] as num?)?.toInt();
            final hostName = raw['hostName']?.toString();
            final rawTxt = raw['txt'];
            final txt = <String, String>{};
            if (rawTxt is Map) {
              rawTxt.forEach((k, v) {
                if (k != null && v != null) {
                  txt[k.toString()] = v.toString();
                }
              });
            }
            if (ip.isEmpty || type.isEmpty) return;

            final rec = MdnsServiceRecord(
              serviceType: type.toLowerCase(),
              instanceName: name,
              hostName: hostName,
              ip: ip,
              port: port,
              txt: txt,
            );
            final device = MdnsDiscovery.recordToDevice(rec, ip);
            if (device == null) return;
            final key = '${device.platform.name}:${device.ip}';
            if (emittedKeys.add(key) && !controller.isClosed) {
              logger.info(
                'iOSBonjour',
                'Found ${device.name} (${device.platform.shortName}) at ${device.ip}',
              );
              controller.add(device);
            }
          },
          onError: (Object err) {
            logger.warn('iOSBonjour', 'Bonjour event stream error', err);
          },
        );

        await _methodChannel.invokeMethod<bool>('start');
        await Future<void>.delayed(timeout);
      } catch (e) {
        logger.warn('iOSBonjour', 'Native iOS Bonjour scan error', e);
      } finally {
        try {
          await _methodChannel.invokeMethod<bool>('stop');
        } catch (_) {}
        await sub?.cancel();
        if (!controller.isClosed) {
          await controller.close();
        }
      }
    }

    unawaited(run());
    yield* controller.stream;
  }
}
