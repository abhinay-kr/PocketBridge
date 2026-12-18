# PocketBridge

A native, local-first connectivity bridge between Android and macOS.
MVP v0.1 focuses on reliable, wireless, mutually authenticated (mTLS) two-way file transfer over local Wi-Fi — starting with Phase 0 (foundation) and Slice 1 (device identity, Bonjour/NSD discovery, QR-bootstrapped pairing).

## Documentation

- [Protocol v1 Specification](docs/protocol-v1.md) — normative wire protocol, mTLS profile, mDNS TXT records, pairing handshake, and API contracts.
- [MVP Technical Specification](docs/mvp-technical-spec.md) — architecture, module layout, persistence schemas, and vertical-slice plan.
- [Shared Test Vectors](docs/test-vectors.json) — cross-platform conformance vectors for SAS derivation, filename sanitization, and empty-file SHA-256.

## Repository Layout

```text
PocketBridge/
├── docs/                                # Specs & shared test vectors
├── macos/
│   ├── Package.swift                    # PocketBridgeCore, PocketBridgeMac, pb-devserver
│   ├── Sources/PocketBridgeCore/        # Crypto, Protocol, Storage, Server, Client, Engine, Discovery
│   ├── Sources/PocketBridgeMac/         # SwiftUI menu bar app
│   ├── Sources/pb-devserver/            # Headless dev server for interop & Bonjour testing
│   ├── Tests/PocketBridgeCoreTests/     # Swift Testing suite
│   └── Resources/                       # Info.plist & entitlements template
├── android/
│   ├── core-protocol/                   # Pure Kotlin/JVM protocol DTOs, SAS, sanitizer
│   ├── core-network/                    # Pure Kotlin/JVM crypto, OkHttp mTLS client, CLI
│   └── app/                             # Android Compose app (Keystore, NSD, CameraX/ML Kit)
└── scripts/
    ├── build-mac-app.sh                 # Bundles build/PocketBridge.app (ad-hoc signed)
    └── interop-pair.sh                  # Swift server <-> Kotlin client mTLS pairing test
```

## Prerequisites

- **macOS:** Swift 6.4+ Command Line Tools (Xcode optional for Developer ID signing/notarization).
- **Android / Interop CLI:** JDK 21 (Homebrew `openjdk@21`, passed via `JAVA_HOME`), Android SDK (`platform-tools`, `platforms;android-37.2`, `build-tools;37.0.0`).

```bash
export JAVA_HOME=/opt/homebrew/opt/openjdk@21
export ANDROID_HOME="$HOME/Library/Android/sdk"
```

## Running Tests & Builds

### Swift (`PocketBridgeCore`)

```bash
swift build --package-path macos
swift test --package-path macos
```

### Android & Kotlin JVM

```bash
cd android
JAVA_HOME=/opt/homebrew/opt/openjdk@21 ./gradlew :core-protocol:test :core-network:test :app:assembleDebug
```

### Cross-Platform Interop Test (Swift server ↔ Kotlin client)

```bash
./scripts/interop-pair.sh
```

### Build & Launch the macOS Menu Bar App

```bash
./scripts/build-mac-app.sh
open build/PocketBridge.app
```
