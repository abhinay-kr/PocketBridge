package com.pocketbridge.network

import com.pocketbridge.protocol.ConstantTime
import com.pocketbridge.protocol.Fingerprint
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.X509TrustManager

/** TrustManager that accepts only a single valid certificate whose DER SHA-256 matches [expectedFingerprint]. */
class PinnedTrustManager(private val expectedFingerprint: String) : X509TrustManager {
    init {
        require(Fingerprint.isValid(expectedFingerprint)) {
            "Invalid expected certificate fingerprint format"
        }
    }

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        throw CertificateException("Client verification is not supported on PinnedTrustManager")
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        if (chain == null || chain.size != 1) {
            throw CertificateException("Expected exactly 1 peer certificate, got ${chain?.size ?: 0}")
        }
        val cert = chain[0]
        cert.checkValidity()
        val actual = Fingerprint.compute(cert.encoded)
        if (!ConstantTime.equals(actual, expectedFingerprint)) {
            throw CertificateException("Server certificate fingerprint mismatch")
        }
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}
