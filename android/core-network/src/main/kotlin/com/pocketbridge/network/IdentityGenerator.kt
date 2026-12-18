package com.pocketbridge.network

import com.pocketbridge.protocol.Fingerprint
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.Calendar
import java.util.Date
import java.util.TimeZone
import java.util.UUID
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.asn1.x509.BasicConstraints
import org.bouncycastle.asn1.x509.ExtendedKeyUsage
import org.bouncycastle.asn1.x509.Extension
import org.bouncycastle.asn1.x509.GeneralName
import org.bouncycastle.asn1.x509.GeneralNames
import org.bouncycastle.asn1.x509.KeyPurposeId
import org.bouncycastle.asn1.x509.KeyUsage
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder

data class LocalIdentity(
    val deviceId: String,
    val privateKey: PrivateKey,
    val certificate: X509Certificate,
) {
    fun fingerprint(): String = Fingerprint.compute(certificate.encoded)
}

object IdentityGenerator {
    private val secureRandom = SecureRandom()

    /** Generates an ECDSA P-256 identity with a self-signed X.509 v3 certificate per Protocol v1 §2.2. */
    fun generate(
        deviceId: String = UUID.randomUUID().toString().lowercase(),
        now: Date = Date(),
    ): LocalIdentity {
        val normalizedId = deviceId.lowercase()
        val keyPairGenerator = KeyPairGenerator.getInstance("EC")
        keyPairGenerator.initialize(ECGenParameterSpec("secp256r1"), secureRandom)
        val keyPair = keyPairGenerator.generateKeyPair()

        // Positive random 128-bit serial number (MSB cleared, guaranteed non-zero).
        val serialBytes = ByteArray(16)
        secureRandom.nextBytes(serialBytes)
        serialBytes[0] = (serialBytes[0].toInt() and 0x7F).toByte()
        if (serialBytes.all { it == 0.toByte() }) {
            serialBytes[15] = 1
        }
        val serial = BigInteger(1, serialBytes)

        val subject = X500Name("CN=PocketBridge-$normalizedId")
        val utc = TimeZone.getTimeZone("UTC")
        val notBefore = Date(now.time - 300_000L)
        val notAfter = Calendar.getInstance(utc).apply {
            time = now
            add(Calendar.YEAR, 5)
        }.time

        val builder = JcaX509v3CertificateBuilder(
            subject,
            serial,
            notBefore,
            notAfter,
            subject,
            keyPair.public,
        )
        builder.addExtension(Extension.basicConstraints, true, BasicConstraints(false))
        builder.addExtension(Extension.keyUsage, true, KeyUsage(KeyUsage.digitalSignature))
        builder.addExtension(
            Extension.extendedKeyUsage,
            false,
            ExtendedKeyUsage(
                arrayOf(
                    KeyPurposeId.id_kp_serverAuth,
                    KeyPurposeId.id_kp_clientAuth,
                ),
            ),
        )
        builder.addExtension(
            Extension.subjectAlternativeName,
            false,
            GeneralNames(
                GeneralName(
                    GeneralName.uniformResourceIdentifier,
                    "urn:pocketbridge:device:$normalizedId",
                ),
            ),
        )

        // Do NOT call setProvider("BC"): Android's bundled BC provider is stripped.
        val signer = JcaContentSignerBuilder("SHA256withECDSA").build(keyPair.private)
        val holder = builder.build(signer)
        val certificate = JcaX509CertificateConverter().getCertificate(holder)

        return LocalIdentity(
            deviceId = normalizedId,
            privateKey = keyPair.private,
            certificate = certificate,
        )
    }
}
