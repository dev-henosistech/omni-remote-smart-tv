# Testing & Verification Guide

## 1. Automated Test Suite

OmniRemote includes unit tests, **real loopback wire-protocol integration tests** (testing actual HTTP, WebSocket, mutual-TLS `SecureSocket`, protobuf, JSON-RPC, SOAP, and X.509 cryptography over OS sockets), and Flutter widget tests.

Run static analysis and the entire automated test suite:

```bash
cd smart_tv_remote
flutter analyze
flutter test -r expanded
```

### What the Automated Suite Verifies

1. **`test/protocols_wire_test.dart`** (Real local sockets — no mocked transport):
   - **Roku ECP (`HttpServer`)**: XML `/query/device-info`, `/query/apps`, `/query/active-app`, `POST /keypress/VolumeUp`, `POST /keypress/Lit_*` character text input, `POST /launch/12`, and `UnsupportedFeatureException` for unsupported commands.
   - **Samsung Tizen (`HttpServer` + `WebSocketTransformer`)**: On-screen approval handshake returning `ms.channel.connect` token, `ms.remote.control` `KEY_VOLUP`, base64 `SendInputString`, `ed.installedApp.get`, and `ed.apps.launch`.
   - **LG webOS (`HttpServer` + dual `WebSocketTransformer`)**: SSAP registration + `client-key` auth, `ssap://audio/volumeUp`, `ssap://com.webos.service.ime/insertText`, `listLaunchPoints`, `system.launcher/launch`, AND secondary **Pointer Input Socket** frames (`type:button`, `type:move`, `type:click`, `type:scroll`).
   - **Android TV Remote Protocol v2 (`SecureServerSocket` mTLS)**: RSA X.509 self-signed certificate generation, complete 4-step protobuf pairing (`PairingRequest`, `PairingOption`, `PairingConfiguration`, SHA-256 hex PIN `PairingSecret`), invalid PIN rejection, and port-6466 TLS remote handshake + `RemoteKeyInject` + `RemoteAppLinkLaunchRequest`.
   - **Sony Bravia (`HttpServer`)**: 4-digit PIN `actRegister` (`401` -> HTTP Basic Auth -> `Set-Cookie`), `/sony/system`, `/sony/audio`, `/sony/appControl`, and `/sony/IRCC` SOAP envelope.
2. **`test/discovery_and_storage_test.dart`**:
   - SSDP `M-SEARCH` builder, response parser, and UPnP XML classification.
   - mDNS PTR query builder, RFC 1035 DNS answer parser, and TXT/SRV/A mapping.
   - IPv4 validation, subnet broadcast calculation, and `DeviceStorageService` DHCP IP update reconciliation + favorite apps + settings + secure token deletion.
3. **`test/widget_test.dart`**:
   - Renders and navigates across Dashboard, Remote Control, Touchpad, Keyboard, TV Applications, Settings, and Saved Smart TVs screens.

---

## 2. Testing on Real Smart TV Hardware

Because emulators run behind a virtual NAT router that isolates UDP multicast traffic, always test discovery and pairing on a **physical Android or iOS phone** connected to the same Wi-Fi SSID as your TV.

### Checklist

1. **Discovery (Automatic)**:
   - Turn on your Smart TV and ensure both phone and TV are on the same Wi-Fi (disable mobile VPNs).
   - Open **Discover Smart TVs** and tap **Scan**.
   - Confirm the TV appears with its friendly name, IP address, manufacturer, and discovery source (`SSDP / UPnP` or `mDNS / Bonjour`).
2. **Discovery (Manual IP)**:
   - Tap **Manual IP**, enter the TV's IP address (from TV Network Settings), and tap **Verify & Connect**.
   - Test an invalid or non-TV IP (e.g., your phone's own IP) and confirm OmniRemote reports an accurate failure rather than pretending to connect.
3. **Pairing & Reconnection**:
   - Pair once (6-hex PIN on Android TV, Allow popup on Samsung, PIN/Accept on LG, 4-digit PIN/PSK on Sony).
   - Test rejecting the pairing dialog or entering a wrong PIN — verify clear error display and retry flow.
   - Force-close the app and relaunch — verify **Auto-Reconnect** reconnects without prompting for pairing again.
4. **Remote Control & Media**:
   - Verify Power, Volume Up/Down/Mute, Channel Up/Down, D-Pad Up/Down/Left/Right/OK, Back, Home, Menu, Play/Pause/Rewind/FF.
   - Verify unsupported buttons for your TV brand appear disabled with clear tooltips.
5. **Touchpad & Keyboard**:
   - Swipe in all 4 directions and tap to select. On LG webOS, switch to **Cursor** mode and test pointer movement + 2-finger scroll.
   - Open YouTube search on your TV, type a search query in the **Keyboard** tab, and tap **Send + Enter**.
   - Toggle **Password / Wi-Fi Entry Mode** and verify typed text is masked and omitted from recent history.
6. **Applications & Favorites**:
   - Open **Apps**, tap YouTube or Netflix to launch, and star an app to verify it persists under **Favorite Apps**.
7. **Network Edge Cases**:
   - Toggle phone Wi-Fi OFF while connected -> confirm graceful disconnection banner.
   - Open **Settings > Inspect Protocol & Network Logs** to review timestamped SSDP, mDNS, TLS, WebSocket, and HTTP diagnostic events.
