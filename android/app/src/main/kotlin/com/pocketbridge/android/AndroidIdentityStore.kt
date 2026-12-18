package com.pocketbridge.android

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import com.pocketbridge.network.IdentityGenerator
import com.pocketbridge.network.LocalIdentity
import com.pocketbridge.network.Pkcs12Codec
import java.io.File
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

class AndroidIdentityStore(
    private val context: Context,
    private val dataStore: DataStore<Preferences>,
) {
    private val mutex = Mutex()
    private var cached: LocalIdentity? = null

    private val identityFile: File
        get() = File(context.filesDir, IDENTITY_FILENAME)

    suspend fun getOrCreateIdentity(): LocalIdentity = mutex.withLock {
        cached?.let { return it }
        val loaded = withContext(Dispatchers.IO) {
            val prefs = dataStore.data.first()
            val storedId = prefs[DEVICE_ID_KEY]
            val file = identityFile
            if (storedId != null && file.isFile) {
                val encrypted = file.readBytes()
                val p12Bytes = decrypt(encrypted)
                Pkcs12Codec.decode(p12Bytes, storedId, INTERNAL_P12_PASSWORD.toCharArray())
            } else {
                val newId = storedId ?: UUID.randomUUID().toString().lowercase()
                val generated = IdentityGenerator.generate(deviceId = newId)
                val p12Bytes = Pkcs12Codec.encode(generated, INTERNAL_P12_PASSWORD.toCharArray())
                val encrypted = encrypt(p12Bytes)
                writeAtomic(file, encrypted)
                dataStore.edit { editPrefs ->
                    editPrefs[DEVICE_ID_KEY] = newId
                    if (editPrefs[DISPLAY_NAME_KEY].isNullOrBlank()) {
                        editPrefs[DISPLAY_NAME_KEY] = defaultDisplayName()
                    }
                }
                generated
            }
        }
        cached = loaded
        loaded
    }

    suspend fun displayName(): String {
        val prefs = dataStore.data.first()
        return prefs[DISPLAY_NAME_KEY]?.takeIf { it.isNotBlank() } ?: defaultDisplayName()
    }

    private fun defaultDisplayName(): String =
        Build.MODEL?.trim()?.take(48)?.takeIf { it.isNotEmpty() } ?: "Android Device"

    private fun getOrCreateMasterKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = keyStore.getKey(MASTER_KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            MASTER_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun encrypt(plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(GCM_TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateMasterKey())
        val iv = cipher.iv
        require(iv.size == IV_LENGTH_BYTES) { "Unexpected GCM IV length: ${iv.size}" }
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(iv.size + ciphertext.size).apply {
            System.arraycopy(iv, 0, this, 0, iv.size)
            System.arraycopy(ciphertext, 0, this, iv.size, ciphertext.size)
        }
    }

    private fun decrypt(payload: ByteArray): ByteArray {
        require(payload.size > IV_LENGTH_BYTES) { "Corrupted encrypted identity file" }
        val iv = payload.copyOfRange(0, IV_LENGTH_BYTES)
        val ciphertext = payload.copyOfRange(IV_LENGTH_BYTES, payload.size)
        val cipher = Cipher.getInstance(GCM_TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateMasterKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ciphertext)
    }

    private fun writeAtomic(target: File, bytes: ByteArray) {
        val tmp = File(target.parentFile, ".${target.name}.tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(target)) {
            target.writeBytes(bytes)
            tmp.delete()
        }
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val MASTER_KEY_ALIAS = "pocketbridge_identity_master"
        private const val IDENTITY_FILENAME = "device-identity.p12.enc"
        private const val INTERNAL_P12_PASSWORD = "pb-keystore-p12"
        private const val GCM_TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_LENGTH_BYTES = 12
        private const val GCM_TAG_BITS = 128

        private val DEVICE_ID_KEY = stringPreferencesKey("device_id")
        private val DISPLAY_NAME_KEY = stringPreferencesKey("display_name")
    }
}
