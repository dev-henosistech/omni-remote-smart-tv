import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';
import '../../models/tv_device.dart';
import '../../models/tv_platform.dart';
import '../network/network_communication_service.dart';
import '../storage/secure_token_storage.dart';
import 'android_tv_remote_v2_adapter.dart';
import 'dlna_upnp_adapter.dart';
import 'fire_tv_adb_adapter.dart';
import 'lg_webos_adapter.dart';
import 'panasonic_viera_adapter.dart';
import 'philips_jointspace_adapter.dart';
import 'roku_ecp_adapter.dart';
import 'samsung_tizen_adapter.dart';
import 'sony_bravia_adapter.dart';
import 'tv_protocol_adapter.dart';
import 'vizio_smartcast_adapter.dart';

/// Factory creating the platform-specific [TvProtocolAdapter] for a [TvDevice].
class ProtocolAdapterFactory {
  ProtocolAdapterFactory({
    required this.networkService,
    required this.secureStorage,
    required this.logger,
  });

  final NetworkCommunicationService networkService;
  final SecureTokenStorage secureStorage;
  final AppLogger logger;

  TvProtocolAdapter createAdapter(TvDevice device) {
    switch (device.platform) {
      case TvPlatform.androidTv:
        return AndroidTvRemoteV2Adapter(
          device: device,
          networkService: networkService,
          secureStorage: secureStorage,
          logger: logger,
        );
      case TvPlatform.samsungTizen:
        return SamsungTizenAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.lgWebOs:
        return LgWebOsAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.roku:
        return RokuEcpAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.sonyBravia:
        return SonyBraviaAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.panasonicViera:
        return PanasonicVieraAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.vizioSmartCast:
        return VizioSmartCastAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.philipsJointSpace:
        return PhilipsJointSpaceAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.fireTvAdb:
        return FireTvAdbAdapter(
          device: device,
          networkService: networkService,
          secureStorage: secureStorage,
          logger: logger,
        );
      case TvPlatform.dlnaUpnp:
        return DlnaUpnpAdapter(
          device: device,
          networkService: networkService,
          logger: logger,
        );
      case TvPlatform.unknown:
        throw UnsupportedFeatureException(
          '${device.name} (${device.ip}) does not expose a supported Smart TV local remote-control protocol.',
          featureName: 'TV Control Protocol',
          platformName: device.manufacturer,
        );
    }
  }
}
