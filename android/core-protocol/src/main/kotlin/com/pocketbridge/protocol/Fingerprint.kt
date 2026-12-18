package com.pocketbridge.protocol

import java.security.MessageDigest
import java.util.Base64

object Fingerprint {
    const val PREFIX = "sha256:"

    fun compute(derBytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(derBytes)
        return PREFIX + digest.toHexLower()
    }

    fun isValid(fingerprint: String): Boolean = hexPart(fingerprint) != null

    /** Returns the 64-character lowercase hex digest if [fingerprint] matches `^sha256:[0-9a-f]{64}$`. */
    fun hexPart(fingerprint: String): String? {
        if (!fingerprint.startsWith(PREFIX)) return null
        val hex = fingerprint.substring(PREFIX.length)
        if (hex.length != 64) return null
        for (c in hex) {
            if (c !in '0'..'9' && c !in 'a'..'f') return null
        }
        return hex
    }

    fun shortHint(fingerprint: String, length: Int = 16): String? =
        hexPart(fingerprint)?.take(length)
}

fun ByteArray.toHexLower(): String {
    val chars = CharArray(size * 2)
    val alphabet = "0123456789abcdef"
    for (i in indices) {
        val v = this[i].toInt() and 0xFF
        chars[i * 2] = alphabet[v ushr 4]
        chars[i * 2 + 1] = alphabet[v and 0x0F]
    }
    return String(chars)
}

object ConstantTime {
    fun equals(lhs: String, rhs: String): Boolean =
        equals(lhs.toByteArray(Charsets.UTF_8), rhs.toByteArray(Charsets.UTF_8))

    fun equals(lhs: ByteArray, rhs: ByteArray): Boolean {
        var diff = if (lhs.size == rhs.size) 0 else 1
        val maxLen = maxOf(lhs.size, rhs.size)
        for (i in 0 until maxLen) {
            val a = if (i < lhs.size) lhs[i].toInt() and 0xFF else 0
            val b = if (i < rhs.size) rhs[i].toInt() and 0xFF else 0
            diff = diff or (a xor b)
        }
        return diff == 0
    }
}

object Base64Url {
    fun encode(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun decode(value: String): ByteArray? {
        if (value.isEmpty()) return null
        for (c in value) {
            val ok = (c in 'A'..'Z') || (c in 'a'..'z') || (c in '0'..'9') || c == '-' || c == '_'
            if (!ok) return null
        }
        if (value.length % 4 == 1) return null
        return try {
            Base64.getUrlDecoder().decode(value)
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}
