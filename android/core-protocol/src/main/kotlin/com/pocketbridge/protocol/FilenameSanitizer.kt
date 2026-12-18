package com.pocketbridge.protocol

import java.security.SecureRandom
import java.text.Normalizer

object FilenameSanitizer {
    private val reservedChars = setOf(':', '*', '?', '"', '<', '>', '|')
    private val reservedNames = setOf(
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    )
    private const val MAX_UTF8_BYTES = 200
    private const val MAX_EXTENSION_BYTES = 24

    /** Sanitizes an incoming filename strictly per Protocol v1 §7 steps 1–6. */
    fun sanitize(name: String, fileId: String): String {
        // 1. Unicode NFC normalization
        val normalized = Normalizer.normalize(name, Normalizer.Form.NFC)

        // 2. Extract basename splitting on both '/' and '\'
        val segments = normalized.split('/', '\\').filter { it.isNotEmpty() }
        var base = segments.lastOrNull() ?: ""

        // 3. Strip ASCII control chars (U+0000..U+001F, U+007F) and bidi overrides (U+202A..U+202E, U+2066..U+2069)
        val sb = StringBuilder(base.length)
        var i = 0
        while (i < base.length) {
            val cp = base.codePointAt(i)
            val charCount = Character.charCount(cp)
            val skip = cp <= 0x1F || cp == 0x7F || cp in 0x202A..0x202E || cp in 0x2066..0x2069
            if (!skip) {
                sb.appendCodePoint(cp)
            }
            i += charCount
        }
        base = sb.toString()

        // 4. Replace reserved chars with '_', trim leading/trailing spaces and trailing dots
        val replaced = StringBuilder(base.length)
        for (ch in base) {
            replaced.append(if (ch in reservedChars) '_' else ch)
        }
        base = replaced.toString().trimStart(' ').trimEnd(' ', '.')

        // 5. Neutralize empty, dot-segments, dotfiles, and reserved names
        if (base.isEmpty() || base == "." || base == "..") {
            return "file_$fileId"
        }
        base = if (base.startsWith('.')) {
            "_$base"
        } else {
            val dotIdx = base.indexOf('.')
            val stem = if (dotIdx >= 0) base.substring(0, dotIdx) else base
            if (stem.uppercase() in reservedNames) "_$base" else base
        }

        // 6. Cap UTF-8 byte length <= 200 preserving extension (up to 24 bytes)
        return truncateUtf8(base, MAX_UTF8_BYTES)
    }

    private fun truncateUtf8(input: String, maxBytes: Int): String {
        if (input.toByteArray(Charsets.UTF_8).size <= maxBytes) return input

        val dotIdx = input.lastIndexOf('.')
        val (stem, ext) = if (dotIdx > 0) {
            val candidateExt = input.substring(dotIdx)
            if (candidateExt.toByteArray(Charsets.UTF_8).size <= MAX_EXTENSION_BYTES) {
                input.substring(0, dotIdx) to candidateExt
            } else {
                input to ""
            }
        } else {
            input to ""
        }

        val budget = maxOf(0, maxBytes - ext.toByteArray(Charsets.UTF_8).size)
        val out = StringBuilder()
        var used = 0
        var i = 0
        while (i < stem.length) {
            val cp = stem.codePointAt(i)
            val charCount = Character.charCount(cp)
            val chunk = String(Character.toChars(cp))
            val chunkBytes = chunk.toByteArray(Charsets.UTF_8).size
            if (used + chunkBytes > budget) break
            out.append(chunk)
            used += chunkBytes
            i += charCount
        }
        return out.toString() + ext
    }
}

object CollisionResolver {
    private val random = SecureRandom()

    fun uniqueName(filename: String, existing: Set<String>): String {
        if (filename !in existing) return filename
        val dotIdx = filename.lastIndexOf('.')
        val (stem, ext) = if (dotIdx > 0) {
            filename.substring(0, dotIdx) to filename.substring(dotIdx)
        } else {
            filename to ""
        }
        for (index in 1..999) {
            val candidate = "$stem ($index)$ext"
            if (candidate !in existing) return candidate
        }
        val bytes = ByteArray(3)
        random.nextBytes(bytes)
        return "$stem-${bytes.toHexLower()}$ext"
    }
}
