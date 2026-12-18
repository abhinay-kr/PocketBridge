import Foundation

public enum FilenameSanitizer {
    private static let reservedChars: Set<Character> = [":", "*", "?", "\"", "<", ">", "|"]
    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]
    private static let maxUTF8Bytes = 200
    private static let maxExtensionBytes = 24

    /// Sanitizes an incoming filename strictly per Protocol v1 §7 steps 1–6.
    public static func sanitize(_ name: String, fileId: String) -> String {
        // 1. Unicode NFC normalization
        let normalized = name.precomposedStringWithCanonicalMapping

        // 2. Extract basename splitting on both '/' and '\'
        let segments = normalized.split { $0 == "/" || $0 == "\\" }.map(String.init).filter { !$0.isEmpty }
        var base = segments.last ?? ""

        // 3. Strip ASCII control chars (U+0000..U+001F, U+007F) and bidi overrides (U+202A..U+202E, U+2066..U+2069)
        var filtered = ""
        filtered.reserveCapacity(base.count)
        for scalar in base.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || v == 0x7F { continue }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { continue }
            filtered.unicodeScalars.append(scalar)
        }
        base = filtered

        // 4. Replace reserved chars with '_', trim leading/trailing spaces and trailing dots
        base = String(base.map { reservedChars.contains($0) ? "_" : $0 })
        while base.hasPrefix(" ") { base.removeFirst() }
        while base.hasSuffix(" ") || base.hasSuffix(".") { base.removeLast() }

        // 5. Neutralize empty, dot-segments, dotfiles, and Windows/POSIX reserved names
        if base.isEmpty || base == "." || base == ".." {
            return "file_\(fileId)"
        }
        if base.hasPrefix(".") {
            base = "_" + base
        } else {
            let stem: Substring
            if let dotIdx = base.firstIndex(of: ".") {
                stem = base[..<dotIdx]
            } else {
                stem = base[...]
            }
            if reservedNames.contains(stem.uppercased()) {
                base = "_" + base
            }
        }

        // 6. Cap UTF-8 byte length <= 200 preserving extension (up to 24 bytes)
        return truncateUTF8(base, maxBytes: maxUTF8Bytes)
    }

    private static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
        if input.utf8.count <= maxBytes { return input }

        let ext: String
        let stem: String
        if let dotIdx = input.lastIndex(of: "."), dotIdx != input.startIndex {
            let candidateExt = String(input[dotIdx...])
            if candidateExt.utf8.count <= maxExtensionBytes {
                ext = candidateExt
                stem = String(input[..<dotIdx])
            } else {
                ext = ""
                stem = input
            }
        } else {
            ext = ""
            stem = input
        }

        let budget = max(0, maxBytes - ext.utf8.count)
        var result = ""
        var used = 0
        for ch in stem {
            let chBytes = String(ch).utf8.count
            if used + chBytes > budget { break }
            result.append(ch)
            used += chBytes
        }
        return result + ext
    }
}

public enum CollisionResolver {
    /// Returns a collision-free filename per Protocol v1 §7 step 8.
    public static func uniqueName(for filename: String, existing: Set<String>) -> String {
        if !existing.contains(filename) { return filename }

        let stem: String
        let ext: String
        if let dotIdx = filename.lastIndex(of: "."), dotIdx != filename.startIndex {
            stem = String(filename[..<dotIdx])
            ext = String(filename[dotIdx...])
        } else {
            stem = filename
            ext = ""
        }

        for index in 1...999 {
            let candidate = "\(stem) (\(index))\(ext)"
            if !existing.contains(candidate) { return candidate }
        }

        let suffix = RandomBytes.generate(count: 3)
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(stem)-\(suffix)\(ext)"
    }
}
