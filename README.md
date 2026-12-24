# OmniRemote — Local Network Smart TV Remote Control App

**OmniRemote** is a cross-platform mobile application (Android & iOS, built with Flutter & Dart) that discovers, pairs with, and controls Smart TVs directly over your local Wi-Fi network without relying on external cloud servers.

## Key Features

- **Automatic Local Network Discovery**: Concurrent **SSDP/UPnP** (`239.255.255.250:1900` + UPnP XML description resolution) and **mDNS/Bonjour** (`224.0.0.251:5353` RFC 6762/6763) discovery, backed by an Android `WifiManager.MulticastLock` native platform channel.
- **Manual IP Verification**: Probes documented local TV ports to verify the TV brand and model before connecting — never assumes an arbitrary IP grants control.
- **Real Platform-Specific TV Protocols**:
  - **Android TV / Google TV**: Remote Protocol v2 over mutual TLS (`6467` pairing + `6466` remote), pure-Dart RSA-2048 X.509 client certificate generation, 6-character hex PIN SHA-256 verification, protobuf wire framing, live volume/power telemetry, keycodes, and deep-link app launching.
  - **Samsung Smart TV (Tizen 2016+)**: SmartView WebSocket (`wss://:8002` with token auth & `ws://:8001`), REST `/api/v2/` device metadata, on-screen Allow pairing, remote keys, base64 `SendInputString`, installed apps enumeration & launch, and Wake-on-LAN.
  - **LG Smart TV (webOS)**: SSAP WebSocket (`wss://:3001` & `ws://:3000`), PIN & on-screen Prompt pairing (`client-key` storage), audio/channel/media/launcher/IME services, and the dedicated webOS **Pointer Input Socket** for native cursor movement, tap-click, D-Pad, and two-finger scrolling.
  - **Roku TV / Players**: External Control Protocol (`http://<ip>:8060`) for XML device info, installed apps & active app, keypresses, `Lit_` character input, and app launching.
  - **Sony Bravia**: Local JSON-RPC (`/sony/system`, `/sony/audio`, `/sony/appControl`, `/sony/accessControl`) and IRCC-IP SOAP (`/sony/IRCC`) with both 4-digit PIN cookie auth and Pre-Shared Key (`X-Auth-PSK`).
- **Secure Credential Storage**: Pairing tokens, client keys, cookies, and the Android TV X.509 private key are stored encrypted via Android Keystore (`EncryptedSharedPreferences`) and iOS Keychain (`flutter_secure_storage`).
- **Dynamic DHCP IP Handling**: Reconciles saved TVs by UDN / MAC address when your router assigns a new IP address and supports automatic reconnection to the last connected TV.
- **10 Complete Dark-Mode Screens**:
  1. Splash Screen
  2. Device Discovery Screen (+ Manual IP Entry)
  3. Device Pairing Screen (PIN, TV Approval, PSK)
  4. Connected Device Dashboard (Live telemetry, latency, capability matrix)
  5. Remote Control Screen (Power, Volume, Channels, D-Pad, Media, Extra controls)
  6. Touchpad Screen (Swipe D-Pad, Native Cursor, Tap, 2-Finger Scroll, Long Press)
  7. Keyboard Screen (Text send, Live typing, YouTube search, Masked Password/Wi-Fi entry)
  8. Application Shortcuts Screen (Installed apps, Favorites, Streaming shortcuts)
  9. Settings Screen (Haptics, Auto-reconnect, Sensitivity, TLS preference, Live Protocol Logs)
  10. Saved Devices Screen (Previously connected TVs, Wake-on-LAN MAC config, Reconnect/Forget)

## Architecture

```text
lib/
├── core/
│   ├── constants/        # Ports, multicast groups, timeouts, storage keys
│   ├── errors/           # Structured TvException hierarchy
│   ├── logging/          # In-memory ring-buffer AppLogger for diagnostics UI
│   ├── theme/            # Obsidian dark-mode theme
│   └── utils/            # Android MulticastLock, LocalNetworkInfoProvider, X509CertGenerator
├── models/               # TvDevice, TvPlatform, TvCapability, TvApp, RemoteCommand, PairingSession, AppSettings
├── services/
│   ├── storage/          # SecureTokenStorage (Keystore/Keychain) & DeviceStorageService
│   ├── network/          # NetworkCommunicationService (HTTP/WS/mTLS/WoL), SsdpDiscovery, MdnsDiscovery, DeviceDiscoveryService
│   ├── protocols/        # TvProtocolAdapter + Android TV v2, Samsung Tizen, LG webOS, Roku ECP, Sony Bravia adapters
│   ├── tv_connection_manager.dart
│   ├── pairing_service.dart
│   └── remote_command_service.dart
├── state/                # AppController reactive state layer
└── ui/
    ├── widgets/          # RemoteButton, DpadWidget, ConnectionBanner, DeviceCard
    └── screens/          # All 10 application screens
```

## Setup & Installation

### Prerequisites

- Flutter SDK `>= 3.24` (tested with Flutter `3.50.0` / Dart `3.14.0`)
- Android SDK (API 34+) for Android builds, or Xcode 15+ (macOS) for iOS builds
- A physical mobile phone connected to the same Wi-Fi network as your Smart TV (emulators are typically NAT-isolated from your home LAN multicast domain)

### 1. Install Dependencies

```bash
cd smart_tv_remote
flutter pub get
```

### 2. Run on a Physical Android Device

```bash
flutter devices
flutter run -d <android-device-id>
```

To build a release or debug APK:

```bash
flutter build apk --debug
# or
flutter build apk --release
```

### 3. Run on a Physical iOS Device (macOS)

```bash
cd ios && pod install && cd ..
flutter run -d <ios-device-id>
```

> **iOS Local Network Prompt**: On first launch, iOS displays a Local Network permission alert (backed by `NSLocalNetworkUsageDescription` and `NSBonjourServices` in `ios/Runner/Info.plist`). Tap **Allow** so SSDP/mDNS discovery can reach your TV.

### 4. Android Permissions Included

`android/app/src/main/AndroidManifest.xml` configures:
- `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`
- `CHANGE_WIFI_MULTICAST_STATE` (used with native `WifiManager.MulticastLock` in `MainActivity.kt`)
- `NEARBY_WIFI_DEVICES` (`neverForLocation`, Android 13+)
- `VIBRATE` (haptic feedback)
- `network_security_config.xml` permitting local LAN cleartext TV APIs (Roku HTTP `:8060`, UPnP XML, LG `:3000`, Samsung `:8001`, Sony `:80`)

## Further Documentation

- [Supported Smart TV Brands, Protocols & Limitations](docs/SUPPORTED_PLATFORMS.md)
- [Testing & Verification Guide](docs/TESTING.md)
