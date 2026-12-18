package com.pocketbridge.protocol

import java.net.URI
import java.net.URLDecoder
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

object PocketBridgeConstants {
    const val PROTOCOL_VERSION = 1
    const val MIN_SUPPORTED_VERSION = 1
    const val APP_VERSION = "0.1.0"
    const val SERVICE_TYPE = "_pocketbridge._tcp."
    const val DEFAULT_MAX_FILE_SIZE_BYTES = 10_737_418_240L
    const val DEFAULT_MAX_FILES_PER_TRANSFER = 500
    const val PAIRING_TTL_SECONDS = 180L
}

val PocketBridgeJson: Json = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
}

@Serializable
enum class DevicePlatform {
    @SerialName("macos") MACOS,
    @SerialName("android") ANDROID,
}

@Serializable
data class HealthResponse(
    val status: String = "ok",
    val protocolVersion: Int = PocketBridgeConstants.PROTOCOL_VERSION,
    val minSupportedVersion: Int = PocketBridgeConstants.MIN_SUPPORTED_VERSION,
)

@Serializable
data class DeviceCapabilities(
    val maxFileSizeBytes: Long = PocketBridgeConstants.DEFAULT_MAX_FILE_SIZE_BYTES,
    val maxFilesPerTransfer: Int = PocketBridgeConstants.DEFAULT_MAX_FILES_PER_TRANSFER,
    val supportsOffsetResume: Boolean = false,
)

@Serializable
data class DeviceInfoResponse(
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val appVersion: String = PocketBridgeConstants.APP_VERSION,
    val protocolVersion: Int = PocketBridgeConstants.PROTOCOL_VERSION,
    val capabilities: DeviceCapabilities = DeviceCapabilities(),
)

@Serializable
data class PairRequest(
    val pairingToken: String,
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val certFingerprint: String,
    val listenPort: Int = 0,
)

@Serializable
enum class PairingStatus {
    @SerialName("pending_approval") PENDING_APPROVAL,
    @SerialName("approved") APPROVED,
    @SerialName("rejected") REJECTED,
    @SerialName("expired") EXPIRED,
    @SerialName("cancelled") CANCELLED,
}

@Serializable
data class PairResponse(
    val requestId: String,
    val status: PairingStatus,
    val sas: String,
    val expiresAt: String,
)

@Serializable
data class PairedDeviceDto(
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val certFingerprint: String,
)

@Serializable
data class PairStatusResponse(
    val requestId: String,
    val status: PairingStatus,
    val device: PairedDeviceDto? = null,
)

@Serializable
data class QrPairingPayload(
    val v: Int = PocketBridgeConstants.PROTOCOL_VERSION,
    val id: String,
    val n: String,
    val p: DevicePlatform,
    val addrs: List<String>,
    val port: Int,
    val fp: String,
    val tok: String,
    val exp: Long,
) {
    fun toUri(): String {
        val json = PocketBridgeJson.encodeToString(this)
        val encoded = Base64Url.encode(json.toByteArray(Charsets.UTF_8))
        return "pocketbridge://pair/v1?d=$encoded"
    }

    companion object {
        fun parseUri(rawUri: String): QrPairingPayload {
            val uri = try {
                URI(rawUri.trim())
            } catch (e: Exception) {
                throw IllegalArgumentException("Invalid pairing URI", e)
            }
            require(uri.scheme?.lowercase() == "pocketbridge" &&
                uri.host?.lowercase() == "pair" &&
                uri.path == "/v1"
            ) { "Unsupported pairing URI scheme or path" }

            val query = uri.rawQuery ?: throw IllegalArgumentException("Missing query string")
            val dParam = query.split('&')
                .map { part ->
                    val eq = part.indexOf('=')
                    if (eq < 0) part to "" else part.substring(0, eq) to part.substring(eq + 1)
                }
                .firstOrNull { it.first == "d" }
                ?.second
                ?.takeIf { it.isNotEmpty() }
                ?.let { URLDecoder.decode(it, "UTF-8") }
                ?: throw IllegalArgumentException("Missing 'd' parameter in pairing URI")

            val rawJson = Base64Url.decode(dParam)
                ?: throw IllegalArgumentException("Invalid base64url payload")

            val payload = PocketBridgeJson.decodeFromString<QrPairingPayload>(String(rawJson, Charsets.UTF_8))
            require(payload.v == PocketBridgeConstants.PROTOCOL_VERSION) {
                "Unsupported protocol version: ${payload.v}"
            }
            require(Fingerprint.isValid(payload.fp)) { "Invalid certificate fingerprint in QR payload" }
            require(payload.port in 1..65535) { "Invalid port in QR payload: ${payload.port}" }
            require(payload.addrs.isNotEmpty()) { "QR payload contains no addresses" }
            return payload
        }
    }
}

@Serializable
data class TrustedDevice(
    val deviceId: String,
    val name: String,
    val platform: DevicePlatform,
    val certFingerprint: String,
    val pairedAt: String,
    val lastSeenAt: String,
    val lastKnownHost: String? = null,
    val lastKnownPort: Int? = null,
)

@Serializable
data class TrustedDevicesFile(
    val schemaVersion: Int = 1,
    val devices: List<TrustedDevice> = emptyList(),
)
