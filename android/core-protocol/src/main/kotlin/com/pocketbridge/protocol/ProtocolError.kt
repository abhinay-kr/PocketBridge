package com.pocketbridge.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

@Serializable
enum class ProtocolErrorCode(val httpStatusCode: Int, val defaultRetryable: Boolean) {
    @SerialName("PB_BAD_REQUEST") BAD_REQUEST(400, false),
    @SerialName("PB_FINGERPRINT_MISMATCH") FINGERPRINT_MISMATCH(400, false),
    @SerialName("PB_UNTRUSTED_DEVICE") UNTRUSTED_DEVICE(401, false),
    @SerialName("PB_INVALID_PAIRING_TOKEN") INVALID_PAIRING_TOKEN(401, false),
    @SerialName("PB_INVALID_TRANSFER_TOKEN") INVALID_TRANSFER_TOKEN(401, false),
    @SerialName("PB_PAIRING_NOT_ACTIVE") PAIRING_NOT_ACTIVE(403, false),
    @SerialName("PB_RECEIVING_PAUSED") RECEIVING_PAUSED(403, true),
    @SerialName("PB_NOT_FOUND") NOT_FOUND(404, false),
    @SerialName("PB_PAIRING_ALREADY_CLAIMED") PAIRING_ALREADY_CLAIMED(409, false),
    @SerialName("PB_TRANSFER_NOT_APPROVED") TRANSFER_NOT_APPROVED(409, true),
    @SerialName("PB_TRANSFER_CANCELLED") TRANSFER_CANCELLED(409, false),
    @SerialName("PB_OFFSET_MISMATCH") OFFSET_MISMATCH(409, true),
    @SerialName("PB_LIMIT_EXCEEDED") LIMIT_EXCEEDED(413, false),
    @SerialName("PB_SIZE_MISMATCH") SIZE_MISMATCH(413, true),
    @SerialName("PB_CHECKSUM_MISMATCH") CHECKSUM_MISMATCH(422, true),
    @SerialName("PB_RATE_LIMITED") RATE_LIMITED(429, true),
    @SerialName("PB_INSUFFICIENT_STORAGE") INSUFFICIENT_STORAGE(507, false),
    @SerialName("PB_INTERNAL_ERROR") INTERNAL_ERROR(500, true),
}

@Serializable
data class ErrorBody(
    val code: ProtocolErrorCode,
    val message: String,
    val retryable: Boolean = false,
    val details: Map<String, JsonElement>? = null,
)

@Serializable
data class ErrorEnvelope(val error: ErrorBody)

class PocketBridgeException(
    val code: ProtocolErrorCode,
    val httpStatus: Int,
    override val message: String,
    val retryable: Boolean = code.defaultRetryable,
) : Exception(message)
