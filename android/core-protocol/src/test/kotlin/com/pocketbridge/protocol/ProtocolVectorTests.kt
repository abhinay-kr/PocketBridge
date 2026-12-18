package com.pocketbridge.protocol

import java.io.File
import java.security.MessageDigest
import kotlinx.serialization.Serializable
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

@Serializable
private data class TestVectors(
    val sasVectors: List<SasVector>,
    val filenameSanitizationVectors: List<SanitizerVector>,
    val emptyFileSha256: String,
) {
    @Serializable
    data class SasVector(
        val hostFingerprint: String,
        val clientFingerprint: String,
        val pairingToken: String,
        val expectedDigestHex: String,
        val expectedSas: String,
        val expectedFormattedSas: String,
    )

    @Serializable
    data class SanitizerVector(
        val fileId: String,
        val input: String,
        val expected: String,
    )
}

class ProtocolVectorTests {
    private fun loadVectors(): TestVectors {
        val path = System.getProperty("pb.testVectors")
            ?: File("../docs/test-vectors.json").absolutePath
        val json = File(path).readText(Charsets.UTF_8)
        return PocketBridgeJson.decodeFromString(json)
    }

    @Test
    fun sasConformanceVectors() {
        val vectors = loadVectors()
        assertTrue(vectors.sasVectors.isNotEmpty())
        for (v in vectors.sasVectors) {
            val sas = SasCalculator.compute(v.hostFingerprint, v.clientFingerprint, v.pairingToken)
            assertEquals(v.expectedSas, sas)
            assertEquals(v.expectedFormattedSas, SasCalculator.format(sas))
        }
    }

    @Test
    fun filenameSanitizationVectors() {
        val vectors = loadVectors()
        assertEquals(9, vectors.filenameSanitizationVectors.size)
        for (v in vectors.filenameSanitizationVectors) {
            assertEquals(v.expected, FilenameSanitizer.sanitize(v.input, v.fileId), "input=${v.input}")
        }
    }

    @Test
    fun filenameTruncationPreservesExtensionAndUtf8Boundaries() {
        val ascii = FilenameSanitizer.sanitize("${"a".repeat(250)}.pdf", "f1")
        assertTrue(ascii.toByteArray(Charsets.UTF_8).size <= 200)
        assertTrue(ascii.endsWith(".pdf"))

        val utf8 = FilenameSanitizer.sanitize("${"é".repeat(150)}.txt", "f2")
        assertTrue(utf8.toByteArray(Charsets.UTF_8).size <= 200)
        assertTrue(utf8.endsWith(".txt"))
    }

    @Test
    fun collisionResolverAppendsNumericSuffix() {
        val existing = setOf("a.txt", "a (1).txt")
        assertEquals("b.txt", CollisionResolver.uniqueName("b.txt", existing))
        assertEquals("a (2).txt", CollisionResolver.uniqueName("a.txt", existing))
        assertEquals("README (1)", CollisionResolver.uniqueName("README", setOf("README")))
    }

    @Test
    fun emptyFileSha256Vector() {
        val vectors = loadVectors()
        val hex = MessageDigest.getInstance("SHA-256").digest(ByteArray(0)).toHexLower()
        assertEquals(vectors.emptyFileSha256, hex)
    }

    @Test
    fun qrPayloadRoundTripUsesBase64Url() {
        val payload = QrPairingPayload(
            id = "550e8400-e29b-41d4-a716-446655440000",
            n = "Test Mac",
            p = DevicePlatform.MACOS,
            addrs = listOf("192.168.1.42"),
            port = 54433,
            fp = "sha256:" + "ab".repeat(32),
            tok = "47DEQpj8HBSa-_TImW-5JCeuQeRkm5NMpJWZG3hSuFU",
            exp = 1_797_635_180L,
        )
        val uri = payload.toUri()
        assertTrue(uri.startsWith("pocketbridge://pair/v1?d="))
        val dParam = uri.removePrefix("pocketbridge://pair/v1?d=")
        assertFalse(dParam.contains('+'))
        assertFalse(dParam.contains('/'))
        assertFalse(dParam.contains('='))
        assertEquals(payload, QrPairingPayload.parseUri(uri))
    }

    @Test
    fun jsonEncodesDefaultFieldsForCrossPlatformInterop() {
        val pairReqJson = PocketBridgeJson.encodeToString(
            PairRequest.serializer(),
            PairRequest(
                pairingToken = "tok",
                deviceId = "550e8400-e29b-41d4-a716-446655440000",
                name = "Pixel",
                platform = DevicePlatform.ANDROID,
                certFingerprint = "sha256:" + "ab".repeat(32),
            ),
        )
        assertTrue(pairReqJson.contains("\"listenPort\":0"), "Expected listenPort:0 in $pairReqJson")

        val qrJson = PocketBridgeJson.encodeToString(
            QrPairingPayload.serializer(),
            QrPairingPayload(
                id = "550e8400-e29b-41d4-a716-446655440000",
                n = "Test Mac",
                p = DevicePlatform.MACOS,
                addrs = listOf("127.0.0.1"),
                port = 54433,
                fp = "sha256:" + "ab".repeat(32),
                tok = "tok",
                exp = 1_797_635_180L,
            ),
        )
        assertTrue(qrJson.contains("\"v\":1"), "Expected v:1 in $qrJson")
    }
}
