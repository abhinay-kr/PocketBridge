# PocketBridge Protocol v1 Specification

- **Status:** Draft v1.0 (MVP Baseline)
- **Protocol Version:** `1` (URL prefix `/v1`, mDNS `v=1`, QR `v=1`)
- **Scope:** Local-network device discovery, QR-bootstrapped trusted pairing, mutual TLS (mTLS) transport, and bidirectional streaming file transfer between Android and macOS.
- **Design Rule:** This document is the single source of truth for both the macOS (Swift) and Android (Kotlin) implementations. Neither app shares runtime code; interoperability is guaranteed strictly by conformance to this specification.

---

## 1. Design Principles & Non-Goals

1. **Symmetric Roles:** Both Android and macOS implement the **same** server and client protocol surfaces. Either device can initiate or receive a transfer.
2. **mTLS Over Custom Bearer Sessions:** Every device holds a persistent self-signed X.509 certificate. After QR pairing pins peer fingerprints, all paired traffic uses **mutual TLS 1.3** (`CertificateVerify` + exact fingerprint pinning). Transfers additionally carry a receiver-issued `X-Transfer-Token` to bind uploads to an approved session.
3. **Zero-Trust LAN Assumption:** mDNS/Bonjour is treated solely as an unauthenticated address locator. No sensitive user data is broadcast in TXT records, and no transfer is accepted without pinned mTLS identity + explicit user approval.
4. **Bounded-Memory Streaming:** File bytes are never buffered wholly in RAM. Uploads stream in 64 KiB chunks directly to staging storage, compute SHA-256 on the fly in a single read pass, and are atomically promoted only after checksum verification.
5. **Versioned From Day One:** Breaking changes bump the major prefix (`/v2`). Additive optional JSON fields MUST be ignored by older v1 clients (`unknownKeys` tolerated).

---

## 2. Device Identity & Cryptography

### 2.1 Persistent Device Identity

On first launch, each installation generates and persists:

| Field | Format | Requirements |
| :--- | :--- | :--- |
| `deviceId` | UUIDv4 (lowercase, hyphenated) | Stable across restarts; regenerated only on app reset/reinstall. |
| `privateKey` | ECDSA P-256 (`secp256r1` / `prime256v1`) | Generated via CSPRNG; stored in macOS Keychain or Android Keystore-encrypted storage. |
| `certificate` | Self-signed X.509 v3 (DER) | Signed by `privateKey`; valid for 5 years. |
| `certFingerprint` | `sha256:<64 lowercase hex chars>` | `SHA-256` over the raw **DER-encoded X.509 certificate** bytes. |
| `displayName` | UTF-8 string (1–48 bytes) | Defaults to device hostname/model; user-editable. |
| `platform` | `"macos"` \| `"android"` | Lowercase enum string. |

> **Why ECDSA P-256 (not Ed25519)?** ECDSA P-256 has universal, first-class TLS 1.3 client/server certificate support across Apple `Security.framework`/`URLSession`, `swift-nio-ssl` (BoringSSL), Android `Conscrypt`, and `OkHttp`.

### 2.2 X.509 Certificate Profile

Every generated self-signed device certificate MUST include:

- **Version:** v3 (`2`)
- **Serial Number:** Random positive 128-bit integer
- **Subject & Issuer:** `CN=PocketBridge-<deviceId>`
- **NotBefore:** `now - 5 minutes` (clock-skew tolerance)
- **NotAfter:** `now + 5 years`
- **Basic Constraints:** `CA=FALSE` (critical)
- **Key Usage:** `digitalSignature` (critical)
- **Extended Key Usage:** `serverAuth`, `clientAuth` (same identity serves both server and client roles)
- **Subject Alternative Name (SAN):** `URI:urn:pocketbridge:device:<deviceId>`

> **Important:** IP addresses are intentionally omitted from SAN because LAN IPs change frequently. Hostname/IP validation MUST be disabled at the X.509 CA-chain layer and replaced strictly by **exact DER certificate fingerprint pinning** (see §2.3).

### 2.3 TLS & mTLS Transport Requirements

| Parameter | Requirement |
| :--- | :--- |
| **TLS Version** | TLS 1.3 required (`TLSv1.3`); fallback to TLS 1.2 prohibited unless required by an OS stack bug (Android API 28 uses Conscrypt TLS 1.3 via OkHttp/Conscrypt; if API 28 lacks default TLS 1.3 on a device, allow TLS 1.2 with `ECDHE-ECDSA-AES256-GCM-SHA384` / `ECDHE-ECDSA-CHACHA20-POLY1305` minimum). |
| **HTTP Version** | HTTP/1.1 (`Content-Length` framing for binary uploads; `Connection: keep-alive`). |
| **Server TLS Auth** | Server always presents its X.509 device certificate and **requires** a client certificate on the TLS listener (`needClientAuth = true` in Conscrypt/Netty; `.noHostnameVerification` + custom callback in `swift-nio-ssl`). Every PocketBridge client owns a device cert from launch, so this holds uniformly across all endpoints (including `GET /v1/health`, which simply skips the paired-device trust check). |
| **TLS Trust Callback** | Both client and server disable system CA chain checks and instead: (1) rely on the TLS handshake to cryptographically verify `CertificateVerify` signature proof-of-possession, (2) reject expired certs (`now < notBefore \|\| now > notAfter`) or multi-cert chains (`chain.length != 1`), and (3) extract `peerFingerprint = "sha256:" + hex(SHA256(peerCert.der))`. |
| **Client Pinning** | Before sending any HTTP request: during pairing, client pins `peerFingerprint == qr.fp`; for paired traffic, client pins `peerFingerprint == trustedDevice.certFingerprint`. Any mismatch aborts the TLS handshake immediately. |
| **Server Authorization Middleware** | For every request after TLS handshake: see §2.4 access matrix. |

### 2.4 Endpoint Authorization Matrix

| Endpoint | TLS Peer Cert Required? | Paired Trust Required? | Extra Auth / Headers |
| :--- | :--- | :--- | :--- |
| `GET /v1/health` | **Yes** (any valid PB cert) | No | None; returns minimal non-PII JSON. |
| `POST /v1/pair` | **Yes** | No (unpaired peer) | Valid active `pairingToken` in body; `body.certFingerprint == tlsPeerFingerprint`. |
| `GET /v1/pair/{requestId}` | **Yes** | No (same pairing peer) | `X-Pairing-Token: <token>`; `tlsPeerFingerprint == request.peerFingerprint`. |
| `DELETE /v1/pair/{requestId}` | **Yes** | No (same pairing peer) | `X-Pairing-Token: <token>`; `tlsPeerFingerprint == request.peerFingerprint`. |
| `GET /v1/device` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id: <senderDeviceId>` matching paired record. |
| `DELETE /v1/pair` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` — revokes caller from receiver's trusted list. |
| `POST /v1/transfers` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` |
| `GET /v1/transfers/{transferId}` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` (must be transfer's `senderDeviceId`). |
| `PUT /v1/transfers/{transferId}/files/{fileId}` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` + `X-Transfer-Token` (issued upon approval). |
| `POST /v1/transfers/{transferId}/files/{fileId}/verify` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` + `X-Transfer-Token`. |
| `DELETE /v1/transfers/{transferId}` | **Yes** | **Yes** (mTLS pinned) | `X-Device-Id` (optional `X-Transfer-Token` if approved). |

> **Security Invariant:** If a request fails the `Paired Trust` check, the server MUST immediately return `401 Unauthorized` with error code `PB_UNTRUSTED_DEVICE` before parsing request bodies or triggering any UI notification.

---

## 3. Local Network Discovery (mDNS / Bonjour & NSD)

### 3.1 Service Advertisement

When a device is online and receiving is enabled:

- **Service Type:** `_pocketbridge._tcp.`
- **Domain:** `local.`
- **Instance Name:** `PB-<first-8-chars-of-deviceId>` (ASCII-safe, avoids collision and avoids leaking user's full name in the raw DNS instance label; display name goes in TXT `n`).
- **Port:** Dynamically assigned high TCP port (`bind(port = 0)` on startup, or persisted preferred port with fallback to `0` if busy).
- **TXT Record Keys (strictly public, non-sensitive):**

| Key | Example | Description |
| :--- | :--- | :--- |
| `v` | `1` | Major protocol version. |
| `id` | `550e8400-e29b-41d4-a716-446655440000` | Sender's `deviceId` (UUIDv4). |
| `p` | `macos` or `android` | Platform identifier. |
| `n` | `Abhinays MacBook Pro` | Display name, UTF-8, ≤ 48 bytes. |
| `fp` | `a1b2c3d4e5f60718` | First 16 hex chars of `certFingerprint` (UI/staleness hint only; never used for trust). |

### 3.2 Address Selection & Resolution Rules

1. Clients resolve discovered services to IPv4 and IPv6 addresses.
2. **Preference order:** Private LAN IPv4 (`192.168.x.x`, `10.x.x.x`, `172.16–31.x.x`) → Global/ULA IPv6 → Link-local IPv6 (`fe80::` with interface scope ID). Loopback (`127.0.0.1`, `::1`) MUST be excluded from advertisements.
3. Clients cache the last working `(ip, port)` per paired `deviceId` so transfers can reconnect quickly even if mDNS briefly drops, while re-triggering mDNS resolution whenever a connection fails.
4. **Manual / QR Fallback:** On Wi-Fi networks that block multicast/mDNS (e.g., corporate or guest APs without client isolation), users can manually enter `IP:Port` (or re-scan a QR code showing current IP/port) to update the cached endpoint for an already-paired device, still enforced by full mTLS pinning.

---

## 4. QR-Bootstrapped Pairing Protocol

### 4.1 QR Payload Format

When the host device (typically macOS in MVP) enters **Pair New Device** mode, it creates a single-use pairing session valid for **180 seconds**:

- `pairingToken`: 32 cryptographically random bytes, base64url-encoded without padding (43 chars).
- `exp`: Unix epoch seconds (`now + 180`).
- QR code encodes a compact URI (`pocketbridge://pair/v1?d=<base64url-json>`) so both in-app scanner and OS camera deep-linking work seamlessly.

Decoded JSON inside `d`:

```json
{
  "v": 1,
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "n": "Abhinay's MacBook Pro",
  "p": "macos",
  "addrs": ["192.168.1.42"],
  "port": 54433,
  "fp": "sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
  "tok": "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU",
  "exp": 1797635180
}
```

> **Manual Fallback Format:** Alongside the QR code, the host displays its primary `IP:Port`, a 6-character pairing code (only when manual mode is enabled, or user copies/types the short token + compares the 6-digit SAS code on both screens). Because SAS verification is always performed on both screens, MITM is detected even during manual IP entry.

### 4.2 Short Authentication String (SAS) Derivation

Both devices independently derive a 6-digit visual confirmation code (`XXX-XXX`):

```text
hostFpHex   = lowercase 64-hex portion of host certFingerprint (without "sha256:")
clientFpHex = lowercase 64-hex portion of client certFingerprint (without "sha256:")
digest      = SHA-256(UTF8("pocketbridge-sas-v1|") || UTF8(hostFpHex) || UTF8("|") || UTF8(clientFpHex) || UTF8("|") || UTF8(pairingToken))
uint32Val   = BigEndianUInt32(digest[0..3]) & 0x7FFFFFFF
sas         = String.format("%06d", uint32Val % 1_000_000)   // displayed as "XXX-XXX"
```

### 4.3 Pairing Sequence Diagram

```mermaid
sequenceDiagram
    actor User
    participant Mac as Host (macOS Server)
    participant Android as Joiner (Android Client)

    User->>Mac: Click "Pair New Device"
    Mac->>Mac: Generate pairingToken (32B, TTL 180s)
    Mac-->>User: Display QR (id, addrs, port, fp, tok, exp)

    User->>Android: Scan QR with PocketBridge
    Android->>Android: Validate v=1, exp > now, fp format
    Android->>Mac: TLS 1.3 mTLS Handshake (pins Mac fp; presents Android cert)
    Android->>Mac: POST /v1/pair {pairingToken, deviceId, name, platform, certFingerprint, listenPort}
    Mac->>Mac: Verify active session, constant-time token match, body.certFingerprint == TLS peer fp
    Mac->>Mac: Lock session to requestId; compute 6-digit SAS
    Mac-->>Android: 202 Accepted {requestId, status: "pending_approval", sas, expiresAt}

    Android->>Android: Independently compute SAS & assert match
    Android-->>User: Show "Confirm on MacBook Pro — Code: 482-917"
    Mac-->>User: Show "Allow Pixel 9 Pro to pair? Code: 482-917 [Approve / Reject]"

    loop Poll every 500 ms until terminal or timeout
        Android->>Mac: GET /v1/pair/{requestId} (X-Pairing-Token + same mTLS cert)
        Mac-->>Android: 200 OK {status: "pending_approval"}
    end

    User->>Mac: Click "Approve"
    Mac->>Mac: Persist Android in trustedDevices; invalidate pairingToken
    Android->>Mac: GET /v1/pair/{requestId}
    Mac-->>Android: 200 OK {status: "approved", device: {deviceId, name, platform, certFingerprint}}
    Android->>Android: Assert device.certFingerprint == qr.fp; persist Mac in trustedDevices
    Android-->>User: Show "Paired with MacBook Pro"
```

### 4.4 Pairing Security Rules

1. **Single Active Session:** Host allows at most **one** active pairing window at a time; opening a new QR replaces any previous session.
2. **Single-Use Lock:** Once a valid `POST /v1/pair` claims the session, any subsequent `POST /v1/pair` with the same token returns `409 Conflict` (`PB_PAIRING_ALREADY_CLAIMED`).
3. **Brute-Force Protection:** After 5 failed `POST /v1/pair` attempts with an invalid token, host immediately invalidates the active pairing session and returns `429 Too Many Requests` (`PB_RATE_LIMITED`).
4. **Channel Binding:** Host MUST verify `body.certFingerprint == tlsPeerFingerprint`. If mismatched, reject with `400 Bad Request` (`PB_FINGERPRINT_MISMATCH`).
5. **Unpairing / Revocation:** Either device can remove a trusted peer locally at any time. When removing while the peer is reachable, the device SHOULD also send `DELETE /v1/pair` (best-effort, 3s timeout) so the remote device removes the reciprocal trust entry cleanly. Even if the remote device is offline, local deletion immediately revokes its ability to connect because its fingerprint is removed from `trustedDevices`.

---

## 5. HTTP/1.1 + JSON API Reference

### 5.1 Common Headers & Conventions

- **Base URL:** `https://<peer-ip>:<peer-port>/v1`
- **Content-Type:** `application/json; charset=utf-8` for control endpoints; `application/octet-stream` for binary file uploads.
- **Common Request Headers (all paired endpoints):**
  - `X-Device-Id: <caller-deviceId>` (MUST match the trusted device bound to `tlsPeerFingerprint`)
  - `X-Protocol-Version: 1`
- **Timestamps:** RFC 3339 UTC strings (`"2026-12-19T03:30:00Z"`).
- **Standard Error Envelope:** All `4xx` / `5xx` responses return:

```json
{
  "error": {
    "code": "PB_INSUFFICIENT_STORAGE",
    "message": "Not enough free disk space to accept this transfer.",
    "retryable": false,
    "details": {
      "requiredBytes": 1073741824,
      "availableBytes": 536870912
    }
  }
}
```

### 5.2 Endpoint Specifications

#### `GET /v1/health`
Lightweight reachability probe. Unpaired-safe; exposes zero user PII.

- **Response `200 OK`:**
```json
{
  "status": "ok",
  "protocolVersion": 1,
  "minSupportedVersion": 1
}
```

#### `GET /v1/device` *(mTLS Paired)*
Returns peer metadata and live capabilities/limits. Used after reconnect or to sync renamed device display names.

- **Response `200 OK`:**
```json
{
  "deviceId": "550e8400-e29b-41d4-a716-446655440000",
  "name": "Abhinay's MacBook Pro",
  "platform": "macos",
  "appVersion": "0.1.0",
  "protocolVersion": 1,
  "capabilities": {
    "maxFileSizeBytes": 10737418240,
    "maxFilesPerTransfer": 500,
    "supportsOffsetResume": true
  }
}
```

#### `POST /v1/pair` *(mTLS Unpaired + Active Pairing Token)*
Initiates a pairing request against an active pairing session.

- **Request:**
```json
{
  "pairingToken": "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU",
  "deviceId": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
  "name": "Pixel 9 Pro",
  "platform": "android",
  "certFingerprint": "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "listenPort": 54812
}
```
- **Response `202 Accepted`:**
```json
{
  "requestId": "c1a9f2d0-8e4b-4b88-9b7a-7d1e4a6f9c21",
  "status": "pending_approval",
  "sas": "482917",
  "expiresAt": "2026-12-19T03:33:00Z"
}
```
- **Errors:** `401 PB_INVALID_PAIRING_TOKEN`, `403 PB_PAIRING_NOT_ACTIVE`, `409 PB_PAIRING_ALREADY_CLAIMED`, `400 PB_FINGERPRINT_MISMATCH`, `429 PB_RATE_LIMITED`.

#### `GET /v1/pair/{requestId}` *(mTLS Same Peer + `X-Pairing-Token`)*
Polls pairing approval outcome.

- **Response `200 OK` (pending / rejected / expired):**
```json
{
  "requestId": "c1a9f2d0-8e4b-4b88-9b7a-7d1e4a6f9c21",
  "status": "pending_approval"
}
```
- **Response `200 OK` (approved):**
```json
{
  "requestId": "c1a9f2d0-8e4b-4b88-9b7a-7d1e4a6f9c21",
  "status": "approved",
  "device": {
    "deviceId": "550e8400-e29b-41d4-a716-446655440000",
    "name": "Abhinay's MacBook Pro",
    "platform": "macos",
    "certFingerprint": "sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
  }
}
```

#### `DELETE /v1/pair/{requestId}` *(mTLS Same Peer + `X-Pairing-Token`)*
Cancels an in-flight pairing request from the joiner side. Returns `204 No Content`.

#### `DELETE /v1/pair` *(mTLS Paired)*
Notifies the peer that the caller has unpaired it. Receiver removes caller's `deviceId` from `trustedDevices` and returns `204 No Content`.

---

#### `POST /v1/transfers` *(mTLS Paired)*
Creates a new multi-file transfer session and requests receiver user approval.

- **Request:**
```json
{
  "transferId": "d9428888-122b-11e1-b85c-61cd3cbb3210",
  "files": [
    {
      "fileId": "f1",
      "name": "design.pdf",
      "size": 5242880,
      "mimeType": "application/pdf"
    },
    {
      "fileId": "f2",
      "name": "demo.mp4",
      "size": 1073741824,
      "mimeType": "video/mp4"
    }
  ]
}
```
- **Validation Rules (enforced before prompting user):**
  - `transferId`: valid UUIDv4; if already exists from the same sender, treat idempotently (return existing state) or `409 PB_DUPLICATE_TRANSFER`.
  - `files`: non-empty array, length `1..500`.
  - Each `fileId`: unique within transfer, matches `^[A-Za-z0-9_-]{1,64}$`.
  - Each `size`: integer `0 <= size <= 10737418240` (10 GiB default max).
  - Total size across all files + 256 MiB headroom ≤ available destination/staging free space (else `507 PB_INSUFFICIENT_STORAGE`).
  - `name`: valid UTF-8, non-empty after sanitization (§7).
- **Response `202 Accepted`:**
```json
{
  "transferId": "d9428888-122b-11e1-b85c-61cd3cbb3210",
  "state": "pending_approval",
  "approvalExpiresAt": "2026-12-19T03:32:00Z",
  "files": [
    {
      "fileId": "f1",
      "sanitizedName": "design.pdf",
      "state": "pending",
      "bytesReceived": 0
    },
    {
      "fileId": "f2",
      "sanitizedName": "demo.mp4",
      "state": "pending",
      "bytesReceived": 0
    }
  ]
}
```

#### `GET /v1/transfers/{transferId}` *(mTLS Paired)*
Retrieves live transfer state, approval result, `transferToken` (once approved), and per-file progress/offsets.

- **Response `200 OK` (when approved):**
```json
{
  "transferId": "d9428888-122b-11e1-b85c-61cd3cbb3210",
  "state": "approved",
  "transferToken": "8xK2...base64url-32B...",
  "files": [
    {
      "fileId": "f1",
      "sanitizedName": "design.pdf",
      "state": "completed",
      "savedName": "design.pdf",
      "bytesReceived": 5242880,
      "sha256": "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    },
    {
      "fileId": "f2",
      "sanitizedName": "demo.mp4",
      "state": "receiving",
      "bytesReceived": 524288000
    }
  ]
}
```
> **Note:** `transferToken` is ONLY returned when `state` is `approved` or `in_progress`. Once `completed`, `rejected`, `cancelled`, `expired`, or `failed`, `transferToken` is omitted and invalidated.

#### `PUT /v1/transfers/{transferId}/files/{fileId}` *(mTLS Paired + `X-Transfer-Token`)*
Streams raw binary contents of a single file into receiver staging storage.

- **Required Headers:**
  - `X-Device-Id: <senderDeviceId>`
  - `X-Transfer-Token: <transferToken>`
  - `Content-Type: application/octet-stream`
  - `Content-Length: <remainingBytes>` (must equal `declaredSize - uploadOffset`)
- **Optional Header (Week 6 Resume Extension):**
  - `X-Upload-Offset: <integer >= 0>` (defaults to `0`).
    - When `X-Upload-Offset: 0` (or omitted): receiver truncates/overwrites `<staging>/<transferId>/<fileId>.part` and streams from byte 0. This makes file-level retries cleanly idempotent!
    - When `X-Upload-Offset: N > 0`: receiver checks that `<fileId>.part` currently exists with exact size `N` and appends from byte `N`. If size mismatches (or resume disabled), receiver returns `409 Conflict` with `code: "PB_OFFSET_MISMATCH"` and `details: { "expectedOffset": <actualPartSize> }`.
- **Receiver Streaming Behavior:**
  1. Verify transfer state is `approved` or `in_progress` and file state is not already `completed` (if already `completed`, return `200 OK` idempotently without rewriting!).
  2. Read request body in bounded **64 KiB** chunks directly to `<staging>/<transferId>/<fileId>.part`, updating incremental `SHA-256` (if starting at offset 0) and `bytesReceived`.
  3. Enforce strict byte ceiling: if stream delivers more bytes than `declaredSize`, abort immediately, delete `.part`, and return `413 Payload Too Large` (`PB_SIZE_MISMATCH`).
  4. If client disconnects prematurely before `declaredSize` bytes arrive: flush partial bytes (kept for resume window up to 5 minutes unless cancelled), keep file state as `interrupted`, do **NOT** move to final destination.
  5. When exact `declaredSize` bytes are written, `fsync` `.part`, set file state to `uploaded` (if resumed from `offset > 0`, compute full SHA-256 over `.part` now), and return `200 OK`:

```json
{
  "fileId": "f2",
  "state": "uploaded",
  "bytesReceived": 1073741824,
  "sha256": "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
}
```

#### `POST /v1/transfers/{transferId}/files/{fileId}/verify` *(mTLS Paired + `X-Transfer-Token`)*
Finalizes an uploaded file by verifying sender's streaming SHA-256 digest and atomically moving the file to its final user destination.

- **Request:**
```json
{
  "sha256": "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
}
```
- **Receiver Behavior:**
  1. Assert file is in state `uploaded` (or already `completed` with matching hash → idempotent `200 OK`).
  2. Constant-time compare `request.sha256` (lowercase 64-hex) against receiver's computed `sha256`.
  3. **On mismatch:** Delete `<fileId>.part`, set file state to `failed`, return `422 Unprocessable Entity` (`PB_CHECKSUM_MISMATCH`).
  4. **On match:** Resolve collision-safe final filename (§7), atomically promote `.part` to final destination, mark file `completed`, and if all files in `transferId` are now `completed`, transition transfer state to `completed` and remove empty staging directory.
- **Response `200 OK`:**
```json
{
  "fileId": "f2",
  "state": "completed",
  "savedName": "demo (1).mp4",
  "sha256": "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9",
  "transferState": "completed"
}
```

#### `DELETE /v1/transfers/{transferId}` *(mTLS Paired)*
Cancels a `pending_approval`, `approved`, or `in_progress` transfer.

- **Receiver Behavior:**
  1. Mark transfer `cancelled` and invalidate `transferToken`.
  2. Immediately abort any active `PUT` stream handler for this transfer.
  3. Delete all non-completed `.part` files and staging directory `<staging>/<transferId>/`.
  4. Leave already-`completed` files from the same batch untouched.
- **Response `200 OK`:**
```json
{
  "transferId": "d9428888-122b-11e1-b85c-61cd3cbb3210",
  "state": "cancelled",
  "completedFileIds": ["f1"],
  "cancelledFileIds": ["f2"]
}
```

---

## 6. Transfer & File State Machines

```mermaid
stateDiagram-v2
    [*] --> pending_approval: POST /v1/transfers
    pending_approval --> approved: Receiver approves
    pending_approval --> rejected: Receiver declines
    pending_approval --> expired: 120s approval timeout
    pending_approval --> cancelled: Sender DELETE

    approved --> in_progress: First PUT starts
    approved --> cancelled: Either side cancels
    approved --> expired: 300s idle timeout

    in_progress --> completed: All files verified
    in_progress --> cancelled: Either side cancels
    in_progress --> failed: Fatal error or retry window expired

    rejected --> [*]
    expired --> [*]
    cancelled --> [*]
    failed --> [*]
    completed --> [*]
```

### Per-File States
`pending` → `receiving` → (`interrupted` → `receiving` on retry/resume) → `uploaded` → `completed` | `failed` | `cancelled`.

### Timeouts & Retry Policy

| Timer | Value | Action on Expiry |
| :--- | :--- | :--- |
| Pairing QR session TTL | `180 s` | Invalidate token & close pairing prompt. |
| Transfer approval timeout | `120 s` | Transition transfer to `expired`; clear UI prompt. |
| Control API connect/read timeout | `10 s` | Retry up to 3× with mDNS re-resolution. |
| Upload stream stall timeout | `30 s` without bytes | Abort socket, trigger reconnect & retry/resume. |
| Receiver staging orphan TTL | `300 s` idle | Mark transfer `failed` and delete `<staging>/<transferId>/`. |
| Sender reconnect grace window | `60 s` (backoff: `1s, 2s, 4s, 8s, 15s`) | Re-resolve mDNS → `GET /v1/transfers/{id}` → resume/retry unfinished files. |

---

## 7. Filename Sanitization, Path Safety & Collision Rules

Both receivers MUST run this exact pipeline on every incoming `files[i].name`:

1. **Unicode Normalize:** Apply NFC normalization.
2. **Extract Basename:** Split on BOTH `/` and `\` and keep only the final non-empty path segment (eliminates `../../etc/passwd`, `C:\foo\bar`, `/abs/path`).
3. **Strip Dangerous Codepoints:** Remove ASCII control chars (`U+0000..U+001F`, `U+007F`) and Unicode bidirectional override characters (`U+202A..U+202E`, `U+2066..U+2069`).
4. **Replace Reserved Chars:** Replace `:`, `*`, `?`, `"`, `<`, `>`, `|` with `_`. Trim leading/trailing spaces and trailing dots.
5. **Neutralize Hidden & Reserved Names:**
   - If result is empty, `.`, or `..` → replace with `file_<fileId>`.
   - If result starts with `.` (e.g., `.zshrc`, `.env`) → prepend `_` (`_.zshrc`).
   - If base name (before first `.`) matches Windows/POSIX oddities (`CON`, `PRN`, `AUX`, `NUL`, `COM1..9`, `LPT1..9`) → prepend `_`.
6. **Length Cap:** Ensure UTF-8 byte length ≤ **200 bytes**, preserving the extension (last `.ext` up to 24 bytes) if truncating.
7. **Canonical Containment Check (macOS):** Resolve destination directory via `resolvingSymlinksInPath()` and assert `finalURL.deletingLastPathComponent() == resolvedDestDir` before atomic move.
8. **Collision Handling:** If `name.ext` exists in destination, test `name (1).ext`, `name (2).ext`, ..., up to `name (999).ext`; beyond 999, append `-<6-hex-random>`.
9. **Atomic Promotion:**
   - **macOS:** Staging directory MUST reside on the **same filesystem volume** as destination (e.g., `<destination>/.pocketbridge-staging/` or Application Support with atomic move/fallback copy-then-rename within destination dir) so `rename(2)` is atomic and O(1). Set `com.apple.quarantine` extended attribute on received files (optional toggle, enabled by default).
   - **Android:** Stage in app-private storage (`externalFilesDir/staging`), verify SHA-256, then write to target (`MediaStore` with `IS_PENDING=1` flipped atomically to `0`, or user-chosen SAF `DocumentFile` created only after verification and deleted if copy fails).

---

## 8. Error Code Registry

| HTTP | Code | Retryable | Meaning |
| :--- | :--- | :--- | :--- |
| `400` | `PB_BAD_REQUEST` | No | Malformed JSON, invalid UUID, invalid `fileId`, or missing required header. |
| `400` | `PB_FINGERPRINT_MISMATCH` | No | `POST /v1/pair` body fingerprint does not match mTLS client cert. |
| `401` | `PB_UNTRUSTED_DEVICE` | No | TLS peer cert fingerprint is not in `trustedDevices` or mismatches `X-Device-Id`. |
| `401` | `PB_INVALID_PAIRING_TOKEN` | No | Pairing token missing, wrong, or expired. |
| `401` | `PB_INVALID_TRANSFER_TOKEN` | No | Missing or invalid `X-Transfer-Token` for `PUT` / `verify`. |
| `403` | `PB_PAIRING_NOT_ACTIVE` | No | Receiver is not currently displaying a pairing QR session. |
| `403` | `PB_RECEIVING_PAUSED` | Yes | Receiver user has paused incoming transfers. |
| `404` | `PB_NOT_FOUND` | No | Unknown `requestId`, `transferId`, or `fileId`. |
| `409` | `PB_PAIRING_ALREADY_CLAIMED` | No | Another device already claimed the active QR pairing session. |
| `409` | `PB_TRANSFER_NOT_APPROVED` | Yes | Upload attempted while transfer is still `pending_approval`. |
| `409` | `PB_TRANSFER_CANCELLED` | No | Transfer was cancelled or rejected. |
| `409` | `PB_OFFSET_MISMATCH` | Yes | `X-Upload-Offset` does not match receiver's staged `.part` size (`details.expectedOffset` returned). |
| `413` | `PB_LIMIT_EXCEEDED` | No | File size or file count exceeds receiver limits. |
| `413` | `PB_SIZE_MISMATCH` | Yes | Uploaded byte count differed from declared `size`. |
| `422` | `PB_CHECKSUM_MISMATCH` | Yes | Sender and receiver SHA-256 digests did not match; `.part` deleted. |
| `429` | `PB_RATE_LIMITED` | Yes | Too many failed pairing attempts or concurrent active transfers. |
| `507` | `PB_INSUFFICIENT_STORAGE` | No | Receiver lacks free disk space (transfer size + 256 MiB headroom). |
| `500` | `PB_INTERNAL_ERROR` | Yes | Unexpected I/O or server error. |

---

## 9. Conformance Test Vectors

Both macOS (`XCTest` / Swift Testing) and Android (JUnit 5) test suites MUST assert identical outputs on these vectors:

### 9.1 SAS Derivation Vector
- `hostFpHex`: `9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08`
- `clientFpHex`: `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`
- `pairingToken`: `47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU`
- Preimage string: `pocketbridge-sas-v1|9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08|e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855|47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU`
- Expected SHA-256 digest: `5451482d7f05afbec081d8b6c7cc1b695608f2512656a3ff2ba1d150dc132cc0`
- Expected 6-digit SAS: `613037` (formatted in UI as `613-037`)

### 9.2 Filename Sanitization Vectors

| Input `name` | Expected `sanitizedName` |
| :--- | :--- |
| `../../etc/passwd` | `passwd` |
| `C:\Users\alice\report.pdf` | `report.pdf` |
| `.zshrc` | `_.zshrc` |
| `..` | `file_<fileId>` |
| `invoice\u202Efdp.exe` | `invoicefdp.exe` |
| `my:bad*file?.txt` | `my_bad_file_.txt` |
| `   hello.png   ` | `hello.png` |
| `""` (empty) | `file_<fileId>` |

### 9.3 Empty-File SHA-256 Vector
- Size: `0`, Body: empty
- Expected SHA-256: `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`
