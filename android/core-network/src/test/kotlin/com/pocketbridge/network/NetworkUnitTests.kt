package com.pocketbridge.network

import com.pocketbridge.protocol.Fingerprint
import java.security.cert.CertificateException
import java.util.UUID
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertDoesNotThrow
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class NetworkUnitTests {
    @Test
    fun generatedCertificateMatchesProtocolProfile() {
        val deviceId = UUID.randomUUID().toString().lowercase()
        val identity = IdentityGenerator.generate(deviceId = deviceId)
        val fp = identity.fingerprint()
        assertTrue(Fingerprint.isValid(fp), "Invalid fingerprint: $fp")

        val cert = identity.certificate
        assertEquals(3, cert.version)
        assertEquals(cert.subjectX500Principal, cert.issuerX500Principal)
        assertEquals(-1, cert.basicConstraints, "Expected non-CA BasicConstraints (-1)")
        assertTrue(cert.keyUsage[0], "Expected digitalSignature keyUsage")

        val eku = cert.extendedKeyUsage
        assertTrue(eku.contains("1.3.6.1.5.5.7.3.1"), "Missing serverAuth EKU")
        assertTrue(eku.contains("1.3.6.1.5.5.7.3.2"), "Missing clientAuth EKU")

        val expectedSan = "urn:pocketbridge:device:$deviceId"
        val sans = cert.subjectAlternativeNames.map { it[1].toString() }
        assertTrue(sans.contains(expectedSan), "Missing SAN $expectedSan in $sans")

        val lifespanDays = (cert.notAfter.time - cert.notBefore.time) / 86_400_000.0
        assertTrue(lifespanDays in 1824.0..1828.0, "Unexpected lifespanDays=$lifespanDays")
    }

    @Test
    fun pkcs12CodecRoundTripPreservesIdentity() {
        val original = IdentityGenerator.generate()
        val password = "test-password".toCharArray()
        val encoded = Pkcs12Codec.encode(original, password)
        val restored = Pkcs12Codec.decode(encoded, original.deviceId, password)

        assertEquals(original.deviceId, restored.deviceId)
        assertEquals(original.fingerprint(), restored.fingerprint())
        assertArrayEquals(original.certificate.encoded, restored.certificate.encoded)
    }

    @Test
    fun pinnedTrustManagerAcceptsExactMatchAndRejectsMismatchOrChain() {
        val identityA = IdentityGenerator.generate()
        val identityB = IdentityGenerator.generate()
        val trustManager = PinnedTrustManager(identityA.fingerprint())

        assertDoesNotThrow {
            trustManager.checkServerTrusted(arrayOf(identityA.certificate), "ECDHE_ECDSA")
        }
        assertThrows(CertificateException::class.java) {
            trustManager.checkServerTrusted(arrayOf(identityB.certificate), "ECDHE_ECDSA")
        }
        assertThrows(CertificateException::class.java) {
            trustManager.checkServerTrusted(arrayOf(identityA.certificate, identityB.certificate), "ECDHE_ECDSA")
        }
        assertThrows(CertificateException::class.java) {
            trustManager.checkServerTrusted(emptyArray(), "ECDHE_ECDSA")
        }
    }
}
