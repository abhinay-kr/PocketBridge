#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/build/PocketBridge.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"

echo "Building PocketBridgeMac (release)..."
swift build -c release --package-path "$ROOT_DIR/macos" --product PocketBridgeMac

BIN_DIR="$(swift build -c release --package-path "$ROOT_DIR/macos" --show-bin-path)"
BIN_PATH="$BIN_DIR/PocketBridgeMac"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: built binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
cp "$BIN_PATH" "$MACOS_DIR/PocketBridgeMac"
chmod +x "$MACOS_DIR/PocketBridgeMac"
cp "$ROOT_DIR/macos/Resources/Info.plist" "$CONTENTS/Info.plist"

echo "Ad-hoc signing $APP_DIR..."
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Built $APP_DIR"
