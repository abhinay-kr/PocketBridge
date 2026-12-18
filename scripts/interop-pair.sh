#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21}"

TMP_DIR="$(mktemp -d)"
SERVER_HOME="$TMP_DIR/pb-home"
SERVER_LOG="$TMP_DIR/server.log"
CLIENT_LOG="$TMP_DIR/client.log"
mkdir -p "$SERVER_HOME"

SERVER_PID=""
cleanup() {
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "Building pb-devserver..."
swift build --package-path "$ROOT_DIR/macos" --product pb-devserver

echo "Starting pb-devserver on 127.0.0.1 (--auto-approve --no-bonjour)..."
POCKETBRIDGE_HOME="$SERVER_HOME" "$ROOT_DIR/macos/.build/debug/pb-devserver" \
  --host 127.0.0.1 --auto-approve --no-bonjour >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!

PAIRING_URI=""
for _ in $(seq 1 200); do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "FAIL: pb-devserver exited prematurely" >&2
    cat "$SERVER_LOG" >&2
    exit 1
  fi
  if grep -q '^PAIRING_URI=' "$SERVER_LOG"; then
    PAIRING_URI="$(grep '^PAIRING_URI=' "$SERVER_LOG" | head -n 1 | cut -d= -f2-)"
    break
  fi
  sleep 0.1
done

if [[ -z "$PAIRING_URI" ]]; then
  echo "FAIL: timed out waiting for PAIRING_URI from pb-devserver" >&2
  cat "$SERVER_LOG" >&2
  exit 1
fi

echo "Running Kotlin :core-network interop client..."
if ! "$ROOT_DIR/android/gradlew" -p "$ROOT_DIR/android" -q :core-network:run --args="pair $PAIRING_URI" >"$CLIENT_LOG" 2>&1; then
  echo "FAIL: Kotlin interop client exited non-zero" >&2
  echo "--- SERVER LOG ---" >&2
  cat "$SERVER_LOG" >&2
  echo "--- CLIENT LOG ---" >&2
  cat "$CLIENT_LOG" >&2
  exit 1
fi

# Give server event loop a moment to flush APPROVED=
sleep 0.3

SERVER_SAS="$(grep '^SAS=' "$SERVER_LOG" | head -n 1 | cut -d= -f2- || true)"
CLIENT_SAS="$(grep '^SAS=' "$CLIENT_LOG" | head -n 1 | cut -d= -f2- || true)"

fail() {
  echo "FAIL: $1" >&2
  echo "--- SERVER LOG ---" >&2
  cat "$SERVER_LOG" >&2
  echo "--- CLIENT LOG ---" >&2
  cat "$CLIENT_LOG" >&2
  exit 1
}

[[ -n "$SERVER_SAS" ]] || fail "missing server SAS"
[[ "$SERVER_SAS" == "$CLIENT_SAS" ]] || fail "SAS mismatch: server='$SERVER_SAS' client='$CLIENT_SAS'"
grep -q '^PAIRED=' "$CLIENT_LOG" || fail "missing PAIRED= in client log"
grep -q '^DEVICE_OK ' "$CLIENT_LOG" || fail "missing DEVICE_OK in client log"
grep -q '^UNPAIRED_REJECTED_OK$' "$CLIENT_LOG" || fail "missing UNPAIRED_REJECTED_OK in client log"
grep -q '^PIN_MISMATCH_REJECTED_OK$' "$CLIENT_LOG" || fail "missing PIN_MISMATCH_REJECTED_OK in client log"
grep -q '^APPROVED=' "$SERVER_LOG" || fail "missing APPROVED= in server log"

echo "Server SAS: $SERVER_SAS | Client SAS: $CLIENT_SAS"
cat "$CLIENT_LOG"
echo "INTEROP PASS"
