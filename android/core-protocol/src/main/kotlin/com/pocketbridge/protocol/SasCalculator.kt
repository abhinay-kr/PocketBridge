package com.pocketbridge.protocol

import java.security.MessageDigest

object SasCalculator {
    /** Computes the 6-digit Short Authentication String per Protocol v1 §4.2. */
    fun compute(hostFingerprint: String, clientFingerprint: String, pairingToken: String): String {
        val hostHex = Fingerprint.hexPart(hostFingerprint)
            ?: throw IllegalArgumentException("Invalid host fingerprint: $hostFingerprint")
        val clientHex = Fingerprint.hexPart(clientFingerprint)
            ?: throw IllegalArgumentException("Invalid client fingerprint: $clientFingerprint")
        val preimage = "pocketbridge-sas-v1|$hostHex|$clientHex|$pairingToken"
        val digest = MessageDigest.getInstance("SHA-256").digest(preimage.toByteArray(Charsets.UTF_8))
        val value = (
            ((digest[0].toInt() and 0xFF) shl 24) or
                ((digest[1].toInt() and 0xFF) shl 16) or
                ((digest[2].toInt() and 0xFF) shl 8) or
                (digest[3].toInt() and 0xFF)
            ) and 0x7FFF_FFFF
        val digits = (value % 1_000_000).toString()
        return digits.padStart(6, '0')
    }

    /** Formats a 6-digit SAS as `XXX-XXX` for UI display. */
    fun format(sas: String): String =
        if (sas.length == 6) "${sas.substring(0, 3)}-${sas.substring(3, 6)}" else sas
}
