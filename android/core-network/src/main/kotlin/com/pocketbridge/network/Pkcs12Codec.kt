package com.pocketbridge.network

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.security.KeyStore
import java.security.PrivateKey
import java.security.cert.X509Certificate

object Pkcs12Codec {
    private const val KEY_ALIAS = "device"

    fun encode(identity: LocalIdentity, password: CharArray): ByteArray {
        val keyStore = toKeyStore(identity, password)
        val out = ByteArrayOutputStream()
        keyStore.store(out, password)
        return out.toByteArray()
    }

    fun decode(bytes: ByteArray, deviceId: String, password: CharArray): LocalIdentity {
        val keyStore = KeyStore.getInstance("PKCS12")
        ByteArrayInputStream(bytes).use { input ->
            keyStore.load(input, password)
        }
        val privateKey = keyStore.getKey(KEY_ALIAS, password) as? PrivateKey
            ?: error("PKCS12 keystore missing private key alias '$KEY_ALIAS'")
        val certificate = keyStore.getCertificate(KEY_ALIAS) as? X509Certificate
            ?: error("PKCS12 keystore missing certificate alias '$KEY_ALIAS'")
        return LocalIdentity(
            deviceId = deviceId.lowercase(),
            privateKey = privateKey,
            certificate = certificate,
        )
    }

    fun toKeyStore(identity: LocalIdentity, password: CharArray): KeyStore {
        val keyStore = KeyStore.getInstance("PKCS12")
        keyStore.load(null, password)
        keyStore.setKeyEntry(
            KEY_ALIAS,
            identity.privateKey,
            password,
            arrayOf(identity.certificate),
        )
        return keyStore
    }
}
