# PocketBridge MVP Technical Specification & Implementation Plan

- **Companion Protocol Spec:** [protocol-v1.md](file:///Users/abhinaykumar/Developer/PocketBridge/docs/protocol-v1.md)
- **Target Release:** MVP v0.1 — Bidirectional, Wireless, Trusted Local File Transfer (Android ↔ macOS)
- **Platforms:** macOS 14.0+ (Swift / SwiftUI) & Android API 28–36 (Kotlin / Jetpack Compose)

---

## 1. System Architecture Overview

Both apps implement symmetric client and server capabilities adhering strictly to [protocol-v1.md](file:///Users/abhinaykumar/Developer/PocketBridge/docs/protocol-v1.md). Neither app shares runtime code; shared correctness is enforced by identical protocol contracts and conformance test vectors.

```mermaid
flowchart LR
    subgraph Android["Android App (Kotlin + Jetpack Compose)"]
        A_UI["Compose UI & Share Sheet"]
        A_NSD["NsdDiscoveryManager (NSD + MulticastLock)"]
        A_ENG["TransferCoordinator"]
        A_CLI["OkHttp mTLS Streaming Client"]
        A_SRV["Ktor Netty mTLS Server (ForegroundService)"]
        A_FS["SAF / MediaStore File Manager"]
        A_SEC["Identity & TrustedDevice Store (Keystore + DataStore)"]

        A_UI --> A_ENG
        A_ENG --> A_NSD
        A_ENG --> A_CLI
        A_ENG --> A_SRV
        A_SRV --> A_FS
        A_CLI --> A_SEC
        A_SRV --> A_SEC
    end

    subgraph macOS["macOS App (Swift + SwiftUI)"]
        M_UI["MenuBarExtra & DropZone UI"]
        M_BON["BonjourManager (NWBrowser + DNSServiceRegister)"]
        M_ENG["TransferEngine (Swift Actor)"]
        M_SRV["Hummingbird 2 mTLS Server (SwiftNIO SSL)"]
        M_CLI["SwiftNIO NIOSSL mTLS Client (PinnedHTTPClient)"]
        M_FS["Staging & Atomic File Mover"]
        M_SEC["Keychain Identity & JSON Trust Store"]

        M_UI --> M_ENG
        M_ENG --> M_BON
        M_ENG --> M_SRV
        M_ENG --> M_CLI
        M_SRV --> M_FS
        M_SRV --> M_SEC
        M_CLI --> M_SEC
    end

    A_NSD -. "mDNS (_pocketbridge._tcp.)" .- M_BON
    A_CLI == "HTTPS / TLS 1.3 mTLS (Android -> Mac)" ==> M_SRV
    M_CLI == "HTTPS / TLS 1.3 mTLS (Mac -> Android)" ==> A_SRV
```

### Key Architectural Decisions

| Area | Decision | Rationale |
| :--- | :--- | :--- |
| **Authentication** | **mTLS with pinned self-signed ECDSA P-256 X.509 certs** + receiver-issued `X-Transfer-Token` | Eliminates session token refresh bugs, binds every request cryptographically to the paired device via TLS 1.3 `CertificateVerify`, and works identically in both directions. |
| **macOS Embedded Server** | **Hummingbird 2 + `HummingbirdTLS` (`swift-nio-ssl`)** | Native Swift Concurrency (`AsyncSequence<ByteBuffer>` streaming for bounded RAM), RFC 9112 HTTP/1.1 compliance, custom TLS peer-cert verification callback, and builds via SwiftPM + Xcode. |
| **macOS HTTP Client** | **SwiftNIO + `NIOSSL` (`PinnedHTTPClient`)** | Reuses the same BoringSSL stack as the server, accepts raw in-memory/JSON key material without requiring a Keychain `SecIdentity` object, enforces exact DER fingerprint pinning via `customVerificationCallback`, and supports streaming request bodies in Slice 3. |
| **Android Embedded Server** | **Ktor (`ktor-server-netty`)** with `SslProvider.JDK` (Conscrypt) | Coroutine-native `ByteReadChannel` streaming in 64 KiB chunks, clean routing & middleware, runs reliably inside an Android `ForegroundService`. |
| **Android HTTP Client** | **OkHttp 5.x** + custom streaming `RequestBody` | Mature TLS 1.3 / mTLS (`SSLSocketFactory` + custom `X509TrustManager`), rock-solid HTTP/1.1 streaming from SAF `ContentResolver` `InputStream`s, exact byte progress callbacks. |
| **Persistence (MVP)** | **Keychain / Keystore + JSON / Preferences DataStore** (no SQLite/Room/SwiftData) | Matches MVP simplicity goal; stores only local identity, paired devices, and preferences while defining clean repository interfaces so Phase 2 transfer history plugs in later. |
| **Checksum Strategy** | **Single-pass streaming SHA-256 + `POST .../verify` commit** | Avoids reading a 1 GB+ file from flash twice and eliminates upfront hashing delay before showing the receiver approval prompt. |

---

## 2. Monorepo Structure & Local Environment Setup

### 2.1 Repository Layout

```text
PocketBridge/
├── README.md
├── .gitignore
├── docs/
│   ├── protocol-v1.md                  # Normative protocol specification
│   ├── mvp-technical-spec.md           # This architecture & execution plan
│   └── test-vectors.json               # Shared SAS, sanitizer, & JSON fixtures
├── macos/
│   ├── Package.swift                   # PocketBridgeCore, PocketBridgeMac, pb-devserver
│   ├── Sources/
│   │   ├── PocketBridgeCore/
│   │   │   ├── Crypto/                 # ECDSA P-256 + X.509 cert gen, SHA-256, SAS
│   │   │   ├── Protocol/               # Codable DTOs, Error codes, FilenameSanitizer
│   │   │   ├── Storage/                # IdentityStore, TrustedDeviceStore, PreferencesStore (+ FileStagingManager in Slice 2)
│   │   │   ├── Server/                 # Hummingbird 2 mTLS server & route handlers
│   │   │   ├── Client/                 # SwiftNIO/NIOSSL PinnedHTTPClient & PairingClient
│   │   │   ├── Discovery/              # BonjourAdvertiser (dnssd) & PocketBridgeNode
│   │   │   └── Engine/                 # PairingSessionManager, NetworkInterfaces (+ TransferEngine in Slice 2)
│   │   ├── PocketBridgeMac/            # SwiftUI menu bar app (SwiftPM executable)
│   │   └── pb-devserver/               # Headless dev server for interop & Bonjour testing
│   ├── Tests/
│   │   └── PocketBridgeCoreTests/      # Swift Testing suite (unit + loopback mTLS)
│   └── Resources/                      # Info.plist, PocketBridgeMac.entitlements
├── android/
│   ├── settings.gradle.kts
│   ├── build.gradle.kts
│   ├── gradle/libs.versions.toml       # Centralized version catalog
│   ├── core-protocol/                  # Pure JVM Kotlin module (DTOs, SAS, sanitizer)
│   ├── core-network/                   # Pure JVM Kotlin module (Crypto, PKCS#12, OkHttp mTLS client, CLI)
│   └── app/                            # Android Compose app (Keystore, NSD, CameraX/ML Kit; server/FGS in Slices 2–3)
└── scripts/
    ├── build-mac-app.sh                # Bundles ad-hoc signed build/PocketBridge.app
    └── interop-pair.sh                 # Swift server <-> Kotlin client mTLS pairing check
```

### 2.2 Local Toolchain Baseline & Phase 0 Prerequisites

Verified on this machine (`arm64` Apple Silicon, **macOS 27.3**, **Swift 6.4.4** Command Line Tools, **Homebrew** installed):

| Component | Current Status | Required for MVP | Install Action |
| :--- | :--- | :--- | :--- |
| **Swift 6.4 CLT** | Installed | Build & test `PocketBridgeCore` via `swift test` immediately | Ready |
| **Xcode** | Not installed | Build/sign `PocketBridgeMac.app`, Keychain entitlements, SwiftUI previews | Install Xcode from Mac App Store, then run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` |
| **JDK 21** | Not installed | Gradle & Android builds | `brew install openjdk@21` and symlink into `/Library/Java/JavaVirtualMachines/` |
| **Android Studio + SDK (API 35) + `adb`** | Not installed | Build, deploy, and debug Android app on physical devices / emulator | `brew install --cask android-studio` (or `brew install --cask android-commandlinetools` + `sdkmanager "platforms;android-35" "build-tools;35.0.0" "platform-tools"`) |

> **Fast Start Advantage:** Because `PocketBridgeCore` is structured as a standalone SwiftPM package, you can build and run protocol, crypto, sanitizer, and loopback mTLS transfer tests with `swift test` **immediately** using the already-installed Swift 6.4 Command Line Tools while Xcode and Android Studio finish installing.

---

## 3. macOS App Specification (`macos/`)

### 3.1 Target & Dependencies

- **Deployment Target:** macOS 14.0+ (Apple Silicon & Intel universal binary).
- **Swift Language Mode:** Swift 6 (strict concurrency checking enabled; network & transfer state isolated in `actor`s).
- **Testing Framework:** **Swift Testing** (`import Testing`, `@Test`, `#expect`) — works with Swift 6.4 Command Line Tools without requiring full Xcode (`XCTest` is not bundled in CLT).
- **SwiftPM Dependencies (`Package.swift`):**
  - `hummingbird-project/hummingbird` (`2.29+`) + `HummingbirdTLS` — embedded HTTP/1.1 streaming TLS server.
  - `apple/swift-nio-ssl` (`2.39+`) — BoringSSL mTLS for both server and `PinnedHTTPClient`.
  - `apple/swift-crypto` (`3.x`–`5.x`) + `apple/swift-certificates` (`1.23+`) + `apple/swift-asn1` (`1.x`) — ECDSA P-256 keypair & X.509 v3 self-signed certificate generation.
  - Built-in Apple frameworks: `SwiftUI`, `Network`, `Security`, `CoreImage` (QR rendering), `UserNotifications`, `UniformTypeIdentifiers`, `AppKit` (menu bar / drag-and-drop / wake notifications).

### 3.2 Module Responsibilities

| Module | Key Types | Responsibilities |
| :--- | :--- | :--- |
| `Crypto` | `DeviceIdentity`, `CertificateGenerator`, `SASCalculator` | Generate ECDSA P-256 private key + 5-year X.509 v3 DER cert; compute `sha256:` DER fingerprint; compute 6-digit SAS matching §4.2 of [protocol-v1.md](file:///Users/abhinaykumar/Developer/PocketBridge/docs/protocol-v1.md). |
| `Security` | `IdentityStore`, `KeychainIdentityStore`, `FileIdentityStore`, `InMemoryIdentityStore` | Persist device identity (`deviceId`, PKCS#8 private key PEM, DER cert) as a single JSON item in macOS Login Keychain (or `0600` file in `$POCKETBRIDGE_HOME` for `pb-devserver`, or in-memory for tests). Never log key material. |
| `Protocol` | `ProtocolDTOs`, `ProtocolError`, `FilenameSanitizer` | `Codable` structs matching Protocol v1 JSON contracts; normative filename sanitizer & collision resolver. |
| `Discovery` | `BonjourAdvertiser`, `BonjourBrowser` | **Advertiser:** Uses `DNSServiceRegister` (`dnssd`) after Hummingbird binds to port `0` so the exact bound port and TXT records (`v`, `id`, `p`, `n`, `fp`) are published without opening a conflicting socket. **Browser:** Uses `NWBrowser` (`_pocketbridge._tcp.`) + `NWEndpoint` resolution to track online paired Android devices and their preferred IPv4/IPv6 addresses. |
| `Server` | `PocketBridgeServer`, `MTLSAuthMiddleware`, `PairingRoutes`, `TransferRoutes` | Listens on dynamically bound LAN port with `NIOSSL` requesting client cert. Custom TLS callback validates cert signature/validity and attaches `peerFingerprint` to connection metadata. Middleware enforces §2.4 authorization matrix. `PUT` handler streams `request.body` (`AsyncSequence<ByteBuffer>`) in 64 KiB chunks to staging file while updating `CryptoKit.SHA256`. |
| `Client` | `PinnedHTTPClient`, `PairingClient` | SwiftNIO `ClientBootstrap` + `NIOSSLClientHandler` client presenting the local device certificate and pinning the exact peer DER SHA-256 fingerprint via `customVerificationCallback` (avoids needing a Keychain `SecIdentity`, reuses the same BoringSSL stack as the server). Slice 3 extends this with streaming file uploads. |
| `Storage` | `FileStagingManager`, `TrustedDeviceStore`, `PreferencesStore` | Checks free volume space (`volumeAvailableCapacityForImportantUsageKey`), manages `<destDir>/.pocketbridge-staging/<transferId>/<fileId>.part`, performs canonical path containment assertion + atomic `FileManager.moveItem` + optional `com.apple.quarantine` xattr, and sweeps orphaned staging folders after 300s idle or on startup. |
| `Engine` | `TransferEngine`, `PairingSessionManager` | Swift `actor`s owning transfer state machines, approval continuations (with 120s timeout), progress throttling (emit UI updates max every 100 ms to prevent SwiftUI main-thread churn), cancellation, and reconnect/retry orchestration. |
| `UI` | `MenuBarPopoverView`, `DropZoneView`, `PairingQRView`, `IncomingApprovalWindow`, `SettingsView` | `MenuBarExtra(.window)` hosting online devices, drag-and-drop target (`onDrop(of: [.fileURL])`), active transfer progress with cancel button, QR pairing modal + SAS confirmation sheet, incoming transfer approval sheet/notification, and destination folder picker (persisting a macOS security-scoped bookmark). |

### 3.3 macOS Info.plist, Entitlements & System Lifecycle

- **`Info.plist` keys (mandatory on macOS 15+ Sequoia and newer):**
  - `NSLocalNetworkUsageDescription`: `"PocketBridge discovers and transfers files with your paired Android devices on your local Wi-Fi network."`
  - `NSBonjourServices`: `["_pocketbridge._tcp"]`
  - `LSUIElement`: `true` (menu-bar-first app; opens clean floating panels/windows for Pairing, Incoming Approval, and Settings without cluttering the Dock).
- **Entitlements (`PocketBridgeMac.entitlements`):**
  - If App Sandbox is enabled: `com.apple.security.network.server`, `com.apple.security.network.client`, `com.apple.security.files.downloads.read-write`, `com.apple.security.files.user-selected.read-write`, `com.apple.security.files.bookmarks.app-scope`.
  - MVP distribution recommendation: Start with **Hardened Runtime + Developer ID / local ad-hoc signing** (non-sandboxed or sandboxed with above entitlements; verify security-scoped bookmark persistence if sandboxed).
- **Sleep / Wake & Network Change Handling:**
  - Observe `NSWorkspace.didWakeNotification` and `NWPathMonitor` (`pathUpdateHandler`): when Wi-Fi changes or Mac wakes from sleep, verify listener socket health, re-register Bonjour TXT/port if needed, and clear stale peer IP caches so `BonjourBrowser` re-resolves Android's fresh IP.

---

## 4. Android App Specification (`android/`)

### 4.1 Target & Dependencies

- **SDK Versions:** `minSdk = 28` (Android 9), `targetSdk = 36`, `compileSdk = 37.2` (required by Compose BOM `2026.12.00`, `core-ktx 1.20.0`, `lifecycle 2.11.1`, `okhttp 5.5.1`).
- **Build System:** Gradle 9.9.4 + **AGP 9.5.3** (uses AGP 9 built-in Kotlin — do not apply `org.jetbrains.kotlin.android` in `:app`).
- **Language & UI:** Kotlin 2.5.0, Coroutines + Flow, Jetpack Compose (Material 3, BOM `2026.12.00`).
- **Dependencies (`libs.versions.toml`):**
  - `io.ktor:ktor-server-core`, `ktor-server-netty`, `ktor-server-content-negotiation`, `ktor-serialization-kotlinx-json` — embedded mTLS HTTPS server (added in Slice 3).
  - `com.squareup.okhttp3:okhttp:5.5.1` — mTLS streaming HTTP client.
  - `org.jetbrains.kotlinx:kotlinx-serialization-json` — JSON serialization (`ignoreUnknownKeys = true`).
  - `org.bouncycastle:bcpkix-jdk18on` — ECDSA P-256 self-signed X.509 v3 certificate generation.
  - `androidx.datastore:datastore-preferences` — lightweight local persistence (paired devices JSON & settings).
  - `androidx.camera:camera-camera2`, `camera-lifecycle`, `camera-view` + `com.google.mlkit:barcode-scanning` (or `com.google.zxing:core` for zero-Play-Services dependency — **recommendation: ZXing or bundled ML Kit barcode-scanning**; bundled `com.google.mlkit:barcode-scanning` works completely offline with zero network calls and superior low-light QR detection).
  - `androidx.documentfile:documentfile` — SAF directory handling.
  - `org.junit.jupiter:junit-jupiter` + `kotlinx-coroutines-test` — unit and integration testing.

### 4.2 Module Responsibilities

| Module | Key Classes | Responsibilities |
| :--- | :--- | :--- |
| `:core-protocol` *(Pure JVM)* | `ProtocolModels`, `ProtocolError`, `SasCalculator`, `FilenameSanitizer`, `TransferStateMachine` | Zero Android dependencies; runs fast JVM unit tests against `docs/test-vectors.json`. |
| `:core-network` *(Pure JVM)* | `IdentityGenerator`, `Pkcs12Codec`, `PinnedTrustManager`, `PocketBridgeHttp`, `PairingClient`, `cli.Main` | Pure JVM module (runs directly on macOS for cross-platform interop CLI tests). Generates ECDSA P-256 keypair + 5-year X.509 v3 cert (via BouncyCastle, no `setProvider("BC")`), encodes/decodes PKCS#12, builds pinned mTLS `OkHttpClient`s, and implements pairing client + CLI. |
| `:app` | `AndroidIdentityStore`, `TrustedDeviceRepository`, `NsdDiscoveryManager` | Encrypts the `.p12` identity at rest using an **AndroidKeyStore AES-256-GCM master key** (`filesDir/device-identity.p12.enc`). Manages `NsdManager` discovery (`_pocketbridge._tcp.`) with `WifiManager.MulticastLock`, `registerServiceInfoCallback` on API 34+, and a serialized coroutine `Mutex` around `resolveService` on API 28–33. |
| `:app` | `TransferForegroundService` | Runs while actively sending, receiving, or in "Ready to Receive" mode. Holds `FOREGROUND_SERVICE_TYPE_DATA_SYNC`, shows live progress / cancel notification action, and acquires a scoped `PowerManager.PARTIAL_WAKE_LOCK` + `WifiManager.WifiLock` **only** while bytes are actively transferring (released immediately on finish/cancel/timeout). |
| `:app` | `ShareReceiveActivity` | Registered in `AndroidManifest.xml` for `ACTION_SEND` (`*/*`) and `ACTION_SEND_MULTIPLE` (`*/*`). Extracts `EXTRA_STREAM` URIs (and `ClipData`), resolves display name & size via `OpenableColumns` (fallback to `AssetFileDescriptor.length` if size is null), presents compact device picker sheet, and hands off to `TransferForegroundService`. |
| `:app` | `AndroidFileStorage` | Stages incoming transfers to `getExternalFilesDir("staging")/<transferId>/<fileId>.part` (ensures 1 GB+ capacity off internal cache quota). After `verify` succeeds: (a) if default `Downloads/PocketBridge`, writes via `MediaStore.Downloads` with `IS_PENDING = 1` → atomic flip to `0`; (b) if custom SAF folder (`ACTION_OPEN_DOCUMENT_TREE` persisted URI), writes via `DocumentFile.createFile` + `ContentResolver.openOutputStream`, deleting incomplete doc on error. Cleans staging dir immediately after move. |
| `:app` | Compose UI Screens | `HomeScreen` (paired devices + online status + "Send Files" / "Ready to Receive" toggle + active transfer cards), `QrPairScreen` (CameraX preview + manual IP fallback + SAS waiting dialog), `IncomingTransferDialog` (approve/reject + save folder indicator), `SettingsScreen` (device name, save location SAF picker, pause receiving, unpair devices). |

### 4.3 Android Permissions & Manifest Requirements

| Permission | Type | Why Needed |
| :--- | :--- | :--- |
| `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE` | Normal | Local LAN HTTPS client/server & Wi-Fi state monitoring. |
| `CHANGE_WIFI_MULTICAST_STATE` | Normal | Required for `WifiManager.MulticastLock` so mDNS packets aren't filtered by Wi-Fi firmware. |
| `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC` | Normal (Android 14+) | Keeps active uploads/downloads and the receiving HTTPS server alive when screen turns off or user switches apps. |
| `WAKE_LOCK` | Normal | Scoped `PARTIAL_WAKE_LOCK` during active transfer streams only. |
| `CAMERA` | Runtime (optional) | Scanning Mac's pairing QR code (app still supports manual IP fallback if denied). |
| `POST_NOTIFICATIONS` | Runtime (API 33+) | Foreground service progress & incoming transfer approval notifications. |

> **Zero Broad Storage Permissions:** PocketBridge does **not** request `READ_EXTERNAL_STORAGE`, `WRITE_EXTERNAL_STORAGE`, or `MANAGE_EXTERNAL_STORAGE`. Outgoing files use Android's System File Picker / Share Sheet grants; incoming files use `MediaStore.Downloads` (API 29+) or a user-selected SAF tree URI. (On API 28 fallback, default to user-picked SAF tree URI to avoid legacy storage permission flows.)

---

## 5. Persistence & Data Schemas (MVP — No Database)

Consistent with the product strategy, **no SQLite/Room/SwiftData database** is introduced in MVP. State is limited to three small, atomic persistence files/stores:

### 5.1 Local Device Identity
- **macOS:** Single Login Keychain generic-password item (`service: com.pocketbridge.identity`, `account: local-device`) storing JSON `{deviceId, privateKeyPEM, certDER}`; dev server and tests override via `FileIdentityStore` (`0600` file under `$POCKETBRIDGE_HOME`) or `InMemoryIdentityStore`.
- **Android:** `device-identity.p12.enc` in `context.filesDir` encrypted with AES-256-GCM key stored in `AndroidKeyStore` (`alias: pocketbridge_identity_master`); `deviceId` in Preferences DataStore.

### 5.2 Trusted Devices Schema (`trusted-devices.json` / DataStore JSON)

Atomic write-to-temp-then-rename on every mutation.

```json
{
  "schemaVersion": 1,
  "devices": [
    {
      "deviceId": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
      "name": "Pixel 9 Pro",
      "platform": "android",
      "certFingerprint": "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "pairedAt": "2026-12-19T03:35:00Z",
      "lastSeenAt": "2026-12-19T04:10:00Z",
      "lastKnownHost": "192.168.1.57",
      "lastKnownPort": 54812
    }
  ]
}
```

### 5.3 Preferences Schema (`preferences.json` / DataStore)

```json
{
  "schemaVersion": 1,
  "displayName": "Abhinay's MacBook Pro",
  "receivingPaused": false,
  "destinationUriOrBookmark": "<macOS base64 security-scoped bookmark or Android SAF tree URI>",
  "setQuarantineAttribute": true
}
```

### 5.4 Phase 2 Extensibility Seam
Both platforms define a `TransferEventRecorder` protocol/interface with a `NoOpTransferEventRecorder` implementation in MVP. In Phase 2 (Transfer History & Clipboard Sync), Room (Android) and SwiftData/GRDB (macOS) plug directly into this boundary without changing `TransferEngine` or protocol code.

---

## 6. Reliability, Memory & Security Hardening

### 6.1 Streaming Memory Budget (1 GiB+ File Target)

| Stage | Buffer Size | Peak Transfer Memory Overhead |
| :--- | :--- | :--- |
| Sender file read + SHA-256 update | `64 KiB` | ~256 KiB (chunk + socket send buffer) |
| TLS record framing | `16 KiB` | ~64 KiB |
| Receiver HTTP body chunk + SHA-256 + disk write | `64 KiB` | ~256 KiB |
| **Total per active stream** | **Bounded** | **< 10 MiB** (verified via 1 GiB stress test on both platforms) |

### 6.2 Real-World Failure & Edge-Case Playbook

| Scenario | System Behavior |
| :--- | :--- |
| **Wi-Fi drops briefly / IP changes mid-transfer** | Sender catches `IOException` / `URLError`, enters `reconnecting` state (60s grace window, exponential backoff `1s, 2s, 4s, 8s, 15s`), triggers fresh mDNS resolution, calls `GET /v1/transfers/{id}`, checks `bytesReceived`, and resumes via `X-Upload-Offset` (or restarts unfinished file from 0). |
| **Phone screen turns off mid-transfer** | `TransferForegroundService` + scoped `PARTIAL_WAKE_LOCK` & `WifiLock` keep CPU and Wi-Fi radio active until the transfer finishes or fails, then release locks immediately. |
| **Mac wakes from sleep** | `NSWorkspace.didWakeNotification` verifies Hummingbird listener liveness, refreshes Bonjour advertisement, and clears stale IP caches. |
| **Receiver app is closed / Receiving is paused** | Connect/discovery fails cleanly or returns `403 PB_RECEIVING_PAUSED`. Sender displays actionable message (*"Open PocketBridge on Pixel 9 Pro and ensure both devices are on the same Wi-Fi"*) with **Retry** button. |
| **User cancels mid-upload (either side)** | Socket is aborted immediately; receiver deletes `<staging>/<transferId>/*.part`; already-verified files in the batch remain untouched; UI shows exact completed vs cancelled counts. |
| **Receiver disk fills up** | Pre-flight `POST /v1/transfers` rejects upfront with `507 PB_INSUFFICIENT_STORAGE` (including 256 MiB safety margin). If disk fills mid-stream due to other apps, receiver catches `ENOSPC`, deletes `.part`, returns `507`, and fails cleanly without corrupt files. |
| **mDNS blocked on corporate/hotel Wi-Fi** | User opens "Reconnect via IP" / scans refreshed QR code on Mac; client updates `lastKnownHost:port` and connects directly over mTLS with full cert pinning. |

### 6.3 Security Checklist Traceability

| Strategy Requirement | Concrete Implementation | Verification Test |
| :--- | :--- | :--- |
| Require pairing before accepting transfers | mTLS middleware rejects unknown `peerFingerprint` with `401 PB_UNTRUSTED_DEVICE` before reading body. | Unpaired client `POST /v1/transfers` → `401`. |
| Authenticate every transfer request | mTLS `CertificateVerify` + `X-Device-Id` binding + `X-Transfer-Token` on `PUT` and `verify`. | Wrong/missing `X-Transfer-Token` → `401`. |
| Encrypt network traffic | TLS 1.3 required across all endpoints (no plaintext HTTP fallback). | Plain HTTP `curl http://...` rejected by TLS listener. |
| Require explicit approval for incoming files | `transferToken` is only generated after user taps **Approve**; `PUT` while `pending_approval` → `409`. | Upload before approval → `409 PB_TRANSFER_NOT_APPROVED`. |
| Prevent path traversal | §7 sanitizer strips `/` & `\`, drops `..`, neutralizes dotfiles, plus macOS canonical parent-dir assertion. | `../../.zshrc`, `C:\evil.sh` → sanitized inside destination only. |
| Sanitize filenames | NFC normalization, control & bidi override strip, forbidden char replacement, 200-byte cap. | Automated vector suite (§9.2 of [protocol-v1.md](file:///Users/abhinaykumar/Developer/PocketBridge/docs/protocol-v1.md)). |
| Set file-size & transfer limits | Max 500 files/transfer, 10 GiB/file, strict streaming byte ceiling (`413 PB_SIZE_MISMATCH`). | Stream sending `size + 1` bytes aborted & `.part` deleted. |
| Consider network trust | Ephemeral port, LAN-only address advertisement, mTLS gate on all paired APIs, **Pause Receiving** kill switch. | Paused server stops listener/mDNS or returns `403`. |
| Expire pairing sessions & revoke devices | 180s QR TTL, single-use claim lock, 5-attempt lockout, local unpair + best-effort `DELETE /v1/pair`. | Expired token → `401`; 6th bad attempt → `429`; unpaired peer → `401`. |
| Never log secrets or file contents | Structured logger redacts `pairingToken`, `transferToken`, private keys, and never logs payload bytes. | Log audit test on pairing & transfer flows. |

---

## 7. Vertical-Slice Implementation Plan

Following strategy §11, build **Android → Mac end-to-end first**, verify reliability and integrity, and **then** implement the reverse direction (`Mac → Android`).

### Phase 0 — Environment & Repository Foundation *(Days 1–2)*
- [x] Install JDK 21, Gradle 9.9.4, and Android SDK CLI tools (`platforms;android-36`, `platforms;android-37.2`, `build-tools;36.0.0`, `build-tools;37.0.0`, `platform-tools`). *(Xcode remains optional until Developer ID signing/notarization.)*
- [x] Initialize Git repo, `.gitignore`, `docs/test-vectors.json`.
- [x] Scaffold `macos/Package.swift` (`PocketBridgeCore`, `PocketBridgeMac`, `pb-devserver`) and `android/` Gradle multi-module skeleton (`:core-protocol`, `:core-network`, `:app`).
- **DoD:** `swift test` and `./gradlew :core-protocol:test` both run green in CI/local shell.

### Slice 1 — Shared Protocol, Crypto, Discovery & QR Pairing *(Weeks 1–2)*
- [x] Implement `ProtocolDTOs`, `FilenameSanitizer`, and `SASCalculator` on both platforms; assert 100% pass on `docs/test-vectors.json` (including SAS `613037`).
- [x] Implement ECDSA P-256 + self-signed X.509 v3 cert generation & secure storage (macOS Keychain / file store, Android Keystore-encrypted `.p12`).
- [x] Stand up Hummingbird 2 mTLS server on macOS (`GET /v1/health`, `POST/GET/DELETE /v1/pair`, `GET /v1/device`, `DELETE /v1/pair`) + `DNSServiceRegister` Bonjour advertiser.
- [x] Build macOS minimal `MenuBarExtra` with **Pair New Device** QR modal, "Copy Pairing Link" fallback, & SAS approval sheet.
- [x] Build Android `NsdDiscoveryManager` (`MulticastLock` + serialized resolve) + CameraX/ML Kit QR scanner + "Paste pairing link" fallback + `pocketbridge://pair` deep link + OkHttp mTLS pairing client.
- **DoD:** Verified via Swift loopback tests + Swift↔Kotlin interop script (`scripts/interop-pair.sh`); physical Android device over home Wi-Fi ready for manual verification.

### Slice 2 — Vertical Slice 1: Android → Mac Streaming File Transfer *(Weeks 3–4)*
- [ ] Implement macOS `POST /v1/transfers`, `GET /v1/transfers/{id}`, streaming `PUT .../files/{fileId}`, `POST .../verify`, and `DELETE /v1/transfers/{id}`.
- [ ] Implement macOS `FileStagingManager` (disk space check, 64 KiB streaming writes, incremental SHA-256, collision-safe atomic move, orphan cleanup, `com.apple.quarantine`).
- [ ] Build macOS incoming approval notification/sheet + live transfer progress & cancel button in menu bar popover.
- [ ] Implement Android `StreamingUriRequestBody` + `TransferCoordinator` (multi-file selection via system picker, approval polling, sequential streaming upload, single-pass SHA-256, verify call, cancellation) inside `TransferForegroundService`.
- **DoD:** Android sends 1 MB, 100 MB, and 1 GB files (plus a 10-file mixed batch) to Mac. Receiver prompts approval, shows live progress, verifies SHA-256, atomically saves files, keeps RAM overhead < 10 MiB, and cleanly deletes `.part` files when cancelled mid-upload.

### Slice 3 — Reverse Direction: Mac → Android + Native Workflows *(Week 5)*
- [ ] Implement Android `PocketBridgeKtorServer` (`ktor-server-netty` + Conscrypt mTLS) inside `TransferForegroundService` + NSD service advertisement (`_pocketbridge._tcp.`).
- [ ] Implement Android `AndroidFileStorage` (private staging → verify → `MediaStore.Downloads` `IS_PENDING` atomic flip or user-picked SAF tree folder) + incoming transfer approval UI.
- [ ] Implement macOS `BonjourBrowser` (`NWBrowser`) + `PocketBridgeClient` (`URLSession` + `HashingInputStream` single-pass uploader).
- [ ] Wire **Android Share Sheet** (`ShareReceiveActivity` handling `ACTION_SEND` & `ACTION_SEND_MULTIPLE` from Gallery, Files, Chrome, etc.).
- [ ] Wire **macOS Menu Bar Drag-and-Drop** (`DropZoneView` accepting dropped Finder files + standard file picker).
- **DoD:** Both Journey 1 (Android Share Sheet → Mac) and Journey 2 (Mac Menu Bar drag-and-drop → Android chosen folder) work cleanly end-to-end.

### Slice 4 — Reliability, Reconnect, Resume & Security Hardening *(Week 6)*
- [ ] Implement `X-Upload-Offset` byte-range resume on both servers and clients (`GET /v1/transfers/{id}` → resume from `bytesReceived` on reconnect).
- [ ] Implement mDNS re-resolution + 60s exponential backoff reconnection loop on Wi-Fi blip / IP change.
- [ ] Wire macOS wake/network-path recovery (`NSWorkspace.didWakeNotification` + `NWPathMonitor`) and Android `PARTIAL_WAKE_LOCK` + `WifiLock` lifecycle auditing.
- [ ] Implement **Pause Receiving**, **Unpair Device** (local + `DELETE /v1/pair`), and manual `IP:Port` reconnect fallback.
- [ ] Execute automated security test suite (unpaired upload rejection, unapproved upload rejection, corrupted checksum rejection, path traversal payloads, oversized stream abort, pairing rate-limit lockout).
- **DoD:** All 10 MVP acceptance criteria from the product strategy pass automated and manual matrix testing.

### Slice 5 — Native UX Polish & Beta Validation *(Weeks 7–8)*
- [ ] Polish macOS menu bar iconography (animated progress / badge / idle states), Finder "Reveal in Finder" completion action, and onboarding walkthrough.
- [ ] Polish Android Material 3 layouts, dynamic color, clear empty/offline states, and Android 13/14 notification permission onboarding.
- [ ] Run full physical-device acceptance matrix across **at least 2 different Android devices** (e.g., Pixel + Samsung/OnePlus) and macOS:

| Test Case | 1 MB | 100 MB | 1 GB | Multi-file (20 files) | 0-Byte File |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Android → Mac (happy path + SHA-256 match) | ☐ | ☐ | ☐ | ☐ | ☐ |
| Mac → Android (happy path + SHA-256 match) | ☐ | ☐ | ☐ | ☐ | ☐ |
| Wi-Fi toggle off/on mid-transfer (resume/recover) | ☐ | ☐ | ☐ | ☐ | — |
| Cancel mid-transfer (sender side & receiver side) | ☐ | ☐ | ☐ | ☐ | — |
| Phone screen lock / Mac background during 1 GB | — | — | ☐ | — | — |
| Duplicate filenames & path-traversal names | ☐ | — | — | ☐ | — |
| Receiver app closed / paused / unpaired device | ☐ | — | — | — | — |

- [ ] Distribute beta builds to 5–10 Android–Mac users, collect friction points, and fix UX/reliability gaps before starting Phase 2 (Clipboard & Link Sync).
