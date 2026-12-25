/// Application-wide constants for local network Smart TV discovery and control.
class AppConstants {
  AppConstants._();

  static const String appName = 'OmniRemote';
  static const String clientDisplayName = 'OmniRemote Mobile';
  static const String androidTvServiceName = 'com.omniremote.smarttv';

  // SSDP / UPnP constants
  static const String ssdpMulticastAddress = '239.255.255.250';
  static const int ssdpPort = 1900;

  // mDNS / Bonjour constants
  static const String mdnsMulticastAddress = '224.0.0.251';
  static const int mdnsPort = 5353;

  // Default platform ports
  static const int androidTvRemotePort = 6466;
  static const int androidTvPairingPort = 6467;
  static const int samsungWsPort = 8001;
  static const int samsungWssPort = 8002;
  static const int lgWsPort = 3000;
  static const int lgWssPort = 3001;
  static const int rokuEcpPort = 8060;
  static const int sonyBraviaPort = 80;
  static const int panasonicVieraPort = 55000;
  static const int vizioSmartCastPort = 7345;
  static const int philipsJointSpacePort = 1925;
  static const int philipsJointSpaceSecurePort = 1926;
  static const int fireTvAdbPort = 5555;
  static const int wolPort = 9;

  // Timeouts
  static const Duration defaultDiscoveryTimeout = Duration(seconds: 6);
  static const Duration defaultConnectTimeout = Duration(seconds: 8);
  static const Duration defaultCommandTimeout = Duration(seconds: 4);
  static const Duration defaultPairingTimeout = Duration(seconds: 60);
  static const Duration heartbeatInterval = Duration(seconds: 12);

  // Storage keys
  static const String storageKeySavedDevices = 'omniremote_saved_devices_v1';
  static const String storageKeyLastConnectedId = 'omniremote_last_device_id_v1';
  static const String storageKeyFavoriteApps = 'omniremote_favorite_apps_v1';
  static const String storageKeySettings = 'omniremote_settings_v1';
  static const String secureKeyPrefixToken = 'tv_token_';
  static const String secureKeyAndroidClientCert = 'android_tv_client_cert_pem_v1';
  static const String secureKeyAndroidClientKey = 'android_tv_client_key_pem_v1';
}
