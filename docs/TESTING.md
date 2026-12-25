# Testing & Real-Hardware Verification Guide

OmniRemote contains **zero simulated connections or fake TV servers**. All TV discovery, pairing, authentication, and remote control commands communicate directly with real Smart TVs over your local Wi-Fi network.

## 1. Static Analysis & Pure Unit Checks

Run static analysis and non-simulated parser / crypto / UI navigation checks:

```bash
cd smart_tv_remote
flutter analyze
flutter test
```

- `test/discovery_and_storage_test.dart`: Verifies SSDP M-SEARCH formatting, UPnP XML parsing, mDNS DNS-SD packet encoding/decoding, IPv4/broadcast calculation, and RSA X.509 certificate generation.
- `test/widget_test.dart`: Verifies screen navigation across Dashboard, Remote, Touchpad, Keyboard, Apps, Settings, and Saved Devices using the production `AppController`.

## 2. Testing on Real Smart TV Hardware

Install the app on a physical **iPhone** or **Android phone** connected to the exact same Wi-Fi SSID as your Smart TV (disable VPNs and Guest Wi-Fi / AP Isolation).

### Verification Checklist

1. **Automatic Discovery**:
   - Open **Discover Smart TVs** and tap **Scan**.
   - Confirm your TV (Android TV / Google TV, Samsung, LG, Roku, Sony, Panasonic, Vizio, Philips, or UPnP/DLNA TV) appears with its real IP address, friendly name, manufacturer, and discovery method (`SSDP / UPnP` or `mDNS / Bonjour`).
2. **Manual IP Verification**:
   - Tap **Manual IP**, enter your TV's LAN IPv4 address from TV Network Settings, and tap **Verify & Connect**.
   - Confirm non-TV IPs accurately fail instead of faking a connection.
3. **Real Pairing & Token Persistence**:
   - Complete your TV's pairing prompt (6-hex PIN on Android TV, Allow dialog on Samsung, 8-digit PIN/Accept on LG, 4-digit PIN/PSK on Sony, 4-digit PIN on Vizio).
   - Restart the app and confirm reconnection works without repeating pairing.
4. **Controls, Touchpad, Keyboard & Apps**:
   - Test Power, Volume, Mute, Channels, D-Pad, Back, Home, Menu, Media Playback, Touchpad gestures, Keyboard text entry (e.g., YouTube search / Password mode), and App launching.
   - Verify unsupported buttons for your TV brand remain clearly disabled rather than faking success.
5. **Diagnostics**:
   - Open **Settings > Inspect Protocol & Network Logs** to inspect live local-network SSDP, mDNS, TLS, WebSocket, and HTTP/SOAP traffic.
