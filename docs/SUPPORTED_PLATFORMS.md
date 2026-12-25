# Supported Smart TV Brands, Protocols & Limitations

OmniRemote uses **documented, authorized local-network control protocols** directly over your Wi-Fi network. Each TV platform exposes a different subset of capabilities; OmniRemote explicitly declares per-platform capabilities and indicates unsupported buttons rather than faking success.

## Platform Comparison Matrix

| Brand / OS | Discovery Protocol | Control Transport & Ports | Pairing / Auth | Native Touchpad Pointer | Text Input | Installed Apps List | Power On from Standby |
|---|---|---|---|---|---|---|---|
| **Android TV / Google TV** | mDNS (`_androidtvremote2._tcp`, `_googlecast._tcp`) | Mutual TLS + Protobuf (`6467` pairing, `6466` remote) | 6-char Hex PIN (SHA-256 cert challenge) | Swipe D-Pad only | KeyEvent injection | Deep-link shortcuts | Network `KEYCODE_POWER` / WoL |
| **Samsung Smart TV (Tizen 2016+)** | SSDP + mDNS (`_samsungmsf._tcp`) + REST `:8001/api/v2/` | WebSocket (`wss://:8002` token auth, fallback `ws://:8001`) | TV On-Screen "Allow" prompt -> Token | Swipe D-Pad only | Base64 `SendInputString` | Yes (`ed.installedApp.get`) | Wake-on-LAN (MAC required) |
| **LG Smart TV (webOS)** | SSDP (`webos-second-screen:1`) + mDNS (`_lg-smart-tv._tcp`) | SSAP WebSocket (`wss://:3001` / `ws://:3000`) + Pointer Socket | 8-digit PIN or TV "Accept" prompt -> `client-key` | **Yes** (Native cursor & 2-finger scroll) | Yes (`com.webos.service.ime`) | Yes (`listLaunchPoints`) | Wake-on-LAN ("Mobile TV On") |
| **Roku TV / Streaming Players** | SSDP (`roku:ecp`) | HTTP / XML ECP (`:8060`) | None (LAN ECP; requires Network Access enabled) | Swipe D-Pad only | Yes (`Lit_<char>`) | Yes (`/query/apps`) | ECP `PowerOn` + WoL |
| **Sony Bravia (2015+)** | SSDP (`ScalarWebAPI:1`) | HTTP JSON-RPC + IRCC-IP SOAP (`:80`) | 4-digit PIN (Auth Cookie) or Pre-Shared Key | Swipe D-Pad only | Yes (`setTextForm`) | Yes (`getApplicationList`) | `setPowerStatus` + WoL |
| **Panasonic Viera Smart TV** | SSDP (`p00NetworkControl:1`) | NRC SOAP (`:55000`, classic & AES-128-CBC/HMAC-SHA256) + UPnP Volume | None on classic; 4-digit PIN (`X_DisplayPinCode` -> `X_RequestAuth`) on 2018+ encrypted models | Swipe D-Pad only | Yes (`X_SendString`) | Yes (`X_GetAppList`) | Wake-on-LAN ("Powered On by Apps") |
| **Vizio SmartCast TV** | mDNS (`_viziocast._tcp`) + SSDP | HTTPS REST API (`:7345` / `:9000`) | 4-digit PIN (`/pairing/start` -> `AUTH_TOKEN`) | Swipe D-Pad only | Not exposed by TV API | Curated shortcuts | Network Power On + WoL |
| **Philips Smart TV (JointSpace)** | SSDP + HTTP/HTTPS probe | JointSpace REST (`:1925/1/` & `:1926/6/`) | None on v1 (Android TV v2 recommended for Google TV models) | Swipe D-Pad only | Not exposed on v1 | Yes (`/applications`) | Wake-on-LAN |
| **Amazon Fire TV / Android ADB TV** *(Fire TV Stick/Cube, Toshiba/Insignia/Xiaomi Fire TV)* | SSDP + Deep LAN Scan (`:5555`) | Native ADB over Local TCP (`:5555`) with RSA-2048 auth | On-screen "Always allow from this computer" prompt (enable ADB Debugging in TV Developer Options) | Swipe D-Pad only | Yes (`input text`) | Yes (`pm list packages -3`) | Network Wake + WoL |
| **Universal UPnP / DLNA TV** *(Hisense, TCL, Xiaomi, Vu, Sharp, Toshiba, etc.)* | SSDP (`MediaRenderer:1`) | UPnP `RenderingControl:1` & `AVTransport:1` SOAP | None (standard UPnP LAN) | Not supported by UPnP | Not supported by UPnP | Not supported by UPnP | Wake-on-LAN (if MAC set) |

---

## Brand-Specific Setup Requirements & Known Limitations

### 1. Android TV / Google TV
- **TV Requirements**: Ensure the built-in **Android TV Remote Service** system app is enabled and updated. Both phone and TV must be on the same subnet.
- **Pairing**: OmniRemote generates a unique RSA-2048 X.509 client certificate stored in encrypted device storage. Pairing displays a 6-character hexadecimal code on the TV screen. Once paired, future connections go directly to port `6466` without repeating the PIN.
- **Limitations**:
  - Android TV Remote Protocol v2 does not provide a local API to enumerate all installed packages; OmniRemote launches major streaming apps via `RemoteAppLinkLaunchRequest` URIs.
  - Native cursor/pointer movement is not exposed over Remote Protocol v2; Touchpad operates in Swipe D-Pad mode.
  - Entering text in apps that use custom non-IME keyboards (e.g., certain third-party search UIs) depends on the app honoring `KeyEvent` injections.

### 2. Samsung Smart TV (Tizen 2016+)
- **TV Requirements**: Enable **Settings > General > External Device Manager > Device Connection Manager > Access Notification** (set to *First Time Only*).
- **Pairing**: On first connection, select **Allow** on the Samsung TV popup using your physical remote. OmniRemote stores the returned token in Keystore/Keychain.
- **Limitations**:
  - Samsung models older than 2016 (pre-Tizen legacy encrypted port `55000`) use a different proprietary protocol and are not supported.
  - Samsung's WebSocket API does not expose remote microphone voice search or a live volume readout.
  - Powering **ON** a Samsung TV from deep standby requires Wake-on-LAN (`wifiMac` is auto-fetched from `/api/v2/` during connection, or configurable on the Saved Devices screen).

### 3. LG Smart TV (webOS)
- **TV Requirements**: Enable **LG Connect Apps** (`Settings > Network > LG Connect Apps`). For Power ON via Wake-on-LAN, enable **Mobile TV On** (`Settings > General > Mobile TV On > Turn on via Wi-Fi`).
- **Pairing**: Supports both **8-digit PIN pairing** (webOS 22+/23+) and **On-Screen Accept prompt** (older webOS). The issued `client-key` is securely stored.
- **Limitations**:
  - Voice search microphone audio streaming is proprietary to the LG Magic Remote Bluetooth profile and is not exposed via local SSAP.
  - Some newer webOS firmware versions enforce `wss://:3001` with a self-signed certificate; OmniRemote tries `wss://:3001` first and falls back to `ws://:3000`.

### 4. Roku TV & Streaming Players
- **TV Requirements**: On Roku OS 11.5+, check **Settings > System > Advanced system settings > Control by mobile apps > Network access** and set it to **Default** or **Permissive** (if set to *Disabled*, Roku returns HTTP `403 Forbidden`).
- **Limitations**:
  - Roku ECP does not provide a TV Guide or Subtitles toggle key on all models; unsupported keys throw a clear notice.
  - Volume/Power commands are supported on Roku TVs and HDMI-CEC-enabled players, not on standalone boxes without CEC volume control.

### 5. Sony Bravia
- **TV Requirements**: Enable **Settings > Network & Internet > Home Network > IP Control**. Set **Authentication** to *Normal and Pre-Shared Key* (for either 4-digit PIN pairing or PSK entry) and enable **Remote Start** for Wake-on-LAN.
- **Limitations**:
  - Newer Sony Google TV models also expose Android TV Remote Protocol v2 (`_androidtvremote2._tcp`), which can be used alongside or instead of Sony IRCC-IP.

---

## General Local-Network Limitations

1. **Same Wi-Fi Subnet Required**: Discovery relies on link-local UDP multicast (SSDP `239.255.255.250` and mDNS `224.0.0.251`). Guest Wi-Fi networks, AP/Client Isolation, VPNs, or separate VLANs will block multicast discovery and local TCP connections.
2. **Deep Standby Power-On**: When a TV completely shuts down its Wi-Fi interface in eco/deep standby, no IP protocol or Wake-on-LAN packet can wake it until eco-mode/network standby is disabled on the TV.
3. **Unsupported Smart TVs**: Generic DLNA/UPnP renderers or brands without an open local remote-control API are detected as *Unsupported / Generic Device* and disabled gracefully rather than pretending commands work.
