import 'tv_platform.dart';

/// Represents an installed or launchable Smart TV application.
class TvApp {
  const TvApp({
    required this.id,
    required this.name,
    this.iconUrl,
    this.version,
    this.isFavorite = false,
    this.isRunning = false,
    this.brandColorHex,
  });

  final String id;
  final String name;
  final String? iconUrl;
  final String? version;
  final bool isFavorite;
  final bool isRunning;
  final int? brandColorHex;

  TvApp copyWith({
    String? id,
    String? name,
    String? iconUrl,
    String? version,
    bool? isFavorite,
    bool? isRunning,
    int? brandColorHex,
  }) {
    return TvApp(
      id: id ?? this.id,
      name: name ?? this.name,
      iconUrl: iconUrl ?? this.iconUrl,
      version: version ?? this.version,
      isFavorite: isFavorite ?? this.isFavorite,
      isRunning: isRunning ?? this.isRunning,
      brandColorHex: brandColorHex ?? this.brandColorHex,
    );
  }

  /// Known official app launch IDs / deep links per TV platform for quick shortcuts.
  static List<TvApp> platformQuickShortcuts(TvPlatform platform) {
    switch (platform) {
      case TvPlatform.roku:
        return const [
          TvApp(id: '837', name: 'YouTube', brandColorHex: 0xFFFF0000),
          TvApp(id: '12', name: 'Netflix', brandColorHex: 0xFFE50914),
          TvApp(id: '13', name: 'Prime Video', brandColorHex: 0xFF00A8E1),
          TvApp(id: '291097', name: 'Disney+', brandColorHex: 0xFF113CCF),
          TvApp(id: '22297', name: 'Spotify', brandColorHex: 0xFF1DB954),
          TvApp(id: '551012', name: 'Apple TV', brandColorHex: 0xFF3A3A3C),
        ];
      case TvPlatform.samsungTizen:
        return const [
          TvApp(id: '111299001912', name: 'YouTube', brandColorHex: 0xFFFF0000),
          TvApp(id: '3201907018807', name: 'Netflix', brandColorHex: 0xFFE50914),
          TvApp(
            id: '3201910019365',
            name: 'Prime Video',
            brandColorHex: 0xFF00A8E1,
          ),
          TvApp(id: '3201901017640', name: 'Disney+', brandColorHex: 0xFF113CCF),
          TvApp(id: '3201606009684', name: 'Spotify', brandColorHex: 0xFF1DB954),
          TvApp(id: '3201807016597', name: 'Apple TV', brandColorHex: 0xFF3A3A3C),
        ];
      case TvPlatform.lgWebOs:
        return const [
          TvApp(
            id: 'youtube.leanback.v4',
            name: 'YouTube',
            brandColorHex: 0xFFFF0000,
          ),
          TvApp(id: 'netflix', name: 'Netflix', brandColorHex: 0xFFE50914),
          TvApp(id: 'amazon', name: 'Prime Video', brandColorHex: 0xFF00A8E1),
          TvApp(
            id: 'com.disney.disneyplus-prod',
            name: 'Disney+',
            brandColorHex: 0xFF113CCF,
          ),
          TvApp(
            id: 'spotify-beehive',
            name: 'Spotify',
            brandColorHex: 0xFF1DB954,
          ),
          TvApp(
            id: 'com.apple.appletv',
            name: 'Apple TV',
            brandColorHex: 0xFF3A3A3C,
          ),
        ];
      case TvPlatform.androidTv:
        return const [
          TvApp(
            id: 'https://www.youtube.com',
            name: 'YouTube',
            brandColorHex: 0xFFFF0000,
          ),
          TvApp(
            id: 'https://www.netflix.com/title',
            name: 'Netflix',
            brandColorHex: 0xFFE50914,
          ),
          TvApp(
            id: 'https://app.primevideo.com',
            name: 'Prime Video',
            brandColorHex: 0xFF00A8E1,
          ),
          TvApp(
            id: 'https://www.disneyplus.com',
            name: 'Disney+',
            brandColorHex: 0xFF113CCF,
          ),
          TvApp(
            id: 'https://open.spotify.com',
            name: 'Spotify',
            brandColorHex: 0xFF1DB954,
          ),
          TvApp(
            id: 'https://tv.apple.com',
            name: 'Apple TV',
            brandColorHex: 0xFF3A3A3C,
          ),
        ];
      case TvPlatform.sonyBravia:
        return const [
          TvApp(
            id: 'com.sony.dtv.com.google.android.youtube.tv.com.google.android.apps.youtube.tv.activity.ShellActivity',
            name: 'YouTube',
            brandColorHex: 0xFFFF0000,
          ),
          TvApp(
            id: 'com.sony.dtv.com.netflix.ninja.com.netflix.ninja.MainActivity',
            name: 'Netflix',
            brandColorHex: 0xFFE50914,
          ),
          TvApp(
            id: 'com.sony.dtv.com.amazon.amazonvideo.livingroom.com.amazon.ignition.IgnitionActivity',
            name: 'Prime Video',
            brandColorHex: 0xFF00A8E1,
          ),
        ];
      case TvPlatform.panasonicViera:
        return const [
          TvApp(id: '0070000200180001', name: 'YouTube', brandColorHex: 0xFFFF0000),
          TvApp(id: '0010000200000001', name: 'Netflix', brandColorHex: 0xFFE50914),
          TvApp(
            id: '0010000100180001',
            name: 'Prime Video',
            brandColorHex: 0xFF00A8E1,
          ),
        ];
      case TvPlatform.vizioSmartCast:
        return const [
          TvApp(id: '5:1', name: 'YouTube', brandColorHex: 0xFFFF0000),
          TvApp(id: '3:1', name: 'Netflix', brandColorHex: 0xFFE50914),
          TvApp(id: '2:4', name: 'Prime Video', brandColorHex: 0xFF00A8E1),
          TvApp(id: '2:75', name: 'Disney+', brandColorHex: 0xFF113CCF),
        ];
      case TvPlatform.fireTvAdb:
        return const [
          TvApp(
            id: 'com.amazon.firetv.youtube',
            name: 'YouTube',
            brandColorHex: 0xFFFF0000,
          ),
          TvApp(
            id: 'com.netflix.ninja',
            name: 'Netflix',
            brandColorHex: 0xFFE50914,
          ),
          TvApp(
            id: 'com.amazon.avod',
            name: 'Prime Video',
            brandColorHex: 0xFF00A8E1,
          ),
          TvApp(
            id: 'com.disney.disneyplus',
            name: 'Disney+',
            brandColorHex: 0xFF113CCF,
          ),
          TvApp(
            id: 'com.spotify.tv.android',
            name: 'Spotify',
            brandColorHex: 0xFF1DB954,
          ),
        ];
      case TvPlatform.philipsJointSpace:
      case TvPlatform.dlnaUpnp:
      case TvPlatform.unknown:
        return const [];
    }
  }
}
