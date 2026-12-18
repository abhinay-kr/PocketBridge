package com.pocketbridge.network

import java.security.SecureRandom
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import okhttp3.OkHttpClient

object PocketBridgeHttp {
    private const val IN_MEMORY_KEYSTORE_PASSWORD = "pb-in-memory-tls"

    fun clientFor(
        identity: LocalIdentity,
        expectedFingerprint: String,
        timeoutSeconds: Long = 10,
    ): OkHttpClient {
        val password = IN_MEMORY_KEYSTORE_PASSWORD.toCharArray()
        val keyStore = Pkcs12Codec.toKeyStore(identity, password)
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        kmf.init(keyStore, password)

        val trustManager = PinnedTrustManager(expectedFingerprint)
        val sslContext = SSLContext.getInstance("TLS")
        sslContext.init(kmf.keyManagers, arrayOf(trustManager), SecureRandom())

        return OkHttpClient.Builder()
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            // Safe because PinnedTrustManager enforces exact DER certificate fingerprint pinning.
            .hostnameVerifier { _, _ -> true }
            .connectTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .readTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .writeTimeout(timeoutSeconds, TimeUnit.SECONDS)
            .build()
    }
}
