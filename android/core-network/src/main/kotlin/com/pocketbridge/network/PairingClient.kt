package com.pocketbridge.network

import com.pocketbridge.protocol.DeviceInfoResponse
import com.pocketbridge.protocol.DevicePlatform
import com.pocketbridge.protocol.ErrorEnvelope
import com.pocketbridge.protocol.HealthResponse
import com.pocketbridge.protocol.PairRequest
import com.pocketbridge.protocol.PairResponse
import com.pocketbridge.protocol.PairStatusResponse
import com.pocketbridge.protocol.PairingStatus
import com.pocketbridge.protocol.PocketBridgeConstants
import com.pocketbridge.protocol.PocketBridgeException
import com.pocketbridge.protocol.PocketBridgeJson
import com.pocketbridge.protocol.ProtocolErrorCode
import com.pocketbridge.protocol.QrPairingPayload
import com.pocketbridge.protocol.SasCalculator
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

data class PairSessionResult(
    val host: String,
    val port: Int,
    val response: PairResponse,
)

class SasMismatchException(message: String) : Exception(message)

class FingerprintMismatchException(message: String) : Exception(message)

class PairingClient {
    private val jsonMediaType = "application/json; charset=utf-8".toMediaType()

    suspend fun health(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
    ): HealthResponse = withContext(Dispatchers.IO) {
        val client = PocketBridgeHttp.clientFor(identity, expectedFingerprint)
        val request = Request.Builder()
            .url(buildUrl(host, port, "/v1/health"))
            .get()
            .build()
        client.newCall(request).execute().use { response ->
            decodeResponse(response, expectedCode = 200)
        }
    }

    suspend fun pair(
        payload: QrPairingPayload,
        identity: LocalIdentity,
        name: String,
        platform: DevicePlatform = DevicePlatform.ANDROID,
        listenPort: Int = 0,
    ): PairSessionResult = withContext(Dispatchers.IO) {
        val clampedName = name.trim().take(48).ifEmpty { "Android Device" }
        val body = PocketBridgeJson.encodeToString(
            PairRequest(
                pairingToken = payload.tok,
                deviceId = identity.deviceId,
                name = clampedName,
                platform = platform,
                certFingerprint = identity.fingerprint(),
                listenPort = listenPort,
            ),
        )
        val client = PocketBridgeHttp.clientFor(identity, payload.fp)

        var lastIOException: IOException? = null
        for (host in payload.addrs) {
            val request = Request.Builder()
                .url(buildUrl(host, payload.port, "/v1/pair"))
                .header("X-Protocol-Version", PocketBridgeConstants.PROTOCOL_VERSION.toString())
                .post(body.toRequestBody(jsonMediaType))
                .build()
            val pairResp: PairResponse = try {
                client.newCall(request).execute().use { response ->
                    decodeResponse(response, expectedCode = 202)
                }
            } catch (e: IOException) {
                lastIOException = e
                continue
            }
            val expectedSas = SasCalculator.compute(
                hostFingerprint = payload.fp,
                clientFingerprint = identity.fingerprint(),
                pairingToken = payload.tok,
            )
            if (pairResp.sas != expectedSas) {
                throw SasMismatchException("Server SAS did not match locally derived SAS")
            }
            return@withContext PairSessionResult(host = host, port = payload.port, response = pairResp)
        }
        throw lastIOException ?: IOException("No reachable address in pairing payload")
    }

    suspend fun pollStatus(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
        requestId: String,
        pairingToken: String,
    ): PairStatusResponse = withContext(Dispatchers.IO) {
        val client = PocketBridgeHttp.clientFor(identity, expectedFingerprint)
        val request = Request.Builder()
            .url(buildUrl(host, port, "/v1/pair/$requestId"))
            .header("X-Pairing-Token", pairingToken)
            .header("X-Protocol-Version", PocketBridgeConstants.PROTOCOL_VERSION.toString())
            .get()
            .build()
        client.newCall(request).execute().use { response ->
            decodeResponse(response, expectedCode = 200)
        }
    }

    suspend fun pollUntilTerminal(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
        requestId: String,
        pairingToken: String,
        timeoutMs: Long = 180_000L,
    ): PairStatusResponse {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (true) {
            val status = pollStatus(
                host = host,
                port = port,
                identity = identity,
                expectedFingerprint = expectedFingerprint,
                requestId = requestId,
                pairingToken = pairingToken,
            )
            if (status.status != PairingStatus.PENDING_APPROVAL) {
                if (status.status == PairingStatus.APPROVED &&
                    status.device?.certFingerprint != expectedFingerprint
                ) {
                    throw FingerprintMismatchException(
                        "Approved device certificate fingerprint does not match pinned QR fingerprint",
                    )
                }
                return status
            }
            if (System.currentTimeMillis() >= deadline) {
                return PairStatusResponse(requestId = requestId, status = PairingStatus.EXPIRED)
            }
            delay(500L)
        }
    }

    suspend fun cancelPair(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
        requestId: String,
        pairingToken: String,
    ) = withContext(Dispatchers.IO) {
        val client = PocketBridgeHttp.clientFor(identity, expectedFingerprint)
        val request = Request.Builder()
            .url(buildUrl(host, port, "/v1/pair/$requestId"))
            .header("X-Pairing-Token", pairingToken)
            .header("X-Protocol-Version", PocketBridgeConstants.PROTOCOL_VERSION.toString())
            .delete()
            .build()
        client.newCall(request).execute().use { response ->
            if (response.code != 204) {
                throw parseError(response)
            }
        }
    }

    suspend fun getDevice(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
    ): DeviceInfoResponse = withContext(Dispatchers.IO) {
        val client = PocketBridgeHttp.clientFor(identity, expectedFingerprint)
        val request = Request.Builder()
            .url(buildUrl(host, port, "/v1/device"))
            .header("X-Device-Id", identity.deviceId)
            .header("X-Protocol-Version", PocketBridgeConstants.PROTOCOL_VERSION.toString())
            .get()
            .build()
        client.newCall(request).execute().use { response ->
            decodeResponse(response, expectedCode = 200)
        }
    }

    suspend fun unpair(
        host: String,
        port: Int,
        identity: LocalIdentity,
        expectedFingerprint: String,
    ) = withContext(Dispatchers.IO) {
        val client = PocketBridgeHttp.clientFor(identity, expectedFingerprint)
        val request = Request.Builder()
            .url(buildUrl(host, port, "/v1/pair"))
            .header("X-Device-Id", identity.deviceId)
            .header("X-Protocol-Version", PocketBridgeConstants.PROTOCOL_VERSION.toString())
            .delete()
            .build()
        client.newCall(request).execute().use { response ->
            if (response.code != 204) {
                throw parseError(response)
            }
        }
    }

    private fun buildUrl(host: String, port: Int, path: String): String {
        val formattedHost = if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
        return "https://$formattedHost:$port$path"
    }

    private inline fun <reified T> decodeResponse(response: Response, expectedCode: Int): T {
        if (response.code != expectedCode) {
            throw parseError(response)
        }
        val body = response.body.string()
        return PocketBridgeJson.decodeFromString(body)
    }

    private fun parseError(response: Response): PocketBridgeException {
        val raw = try {
            response.body.string()
        } catch (_: Exception) {
            ""
        }
        val parsed = try {
            PocketBridgeJson.decodeFromString<ErrorEnvelope>(raw)
        } catch (_: Exception) {
            null
        }
        if (parsed != null) {
            return PocketBridgeException(
                code = parsed.error.code,
                httpStatus = response.code,
                message = parsed.error.message,
                retryable = parsed.error.retryable,
            )
        }
        return PocketBridgeException(
            code = ProtocolErrorCode.INTERNAL_ERROR,
            httpStatus = response.code,
            message = "HTTP ${response.code}: unexpected response",
            retryable = response.code >= 500,
        )
    }
}
