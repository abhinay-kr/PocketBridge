import Darwin
import Foundation

public enum NetworkInterfaces {
    /// Returns local non-loopback IPv4 addresses sorted with `en0` first, preferring RFC 1918 LAN addresses.
    public static func lanIPv4Addresses() -> [String] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var candidates: [(name: String, address: String, isPrivate: Bool)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else {
                continue
            }
            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = hostname.withUnsafeBufferPointer { buf in
                String(cString: buf.baseAddress!)
            }
            // Exclude link-local 169.254.x.x
            if ip.hasPrefix("169.254.") || ip.hasPrefix("127.") {
                continue
            }
            candidates.append((name: name, address: ip, isPrivate: isRFC1918(ip)))
        }

        candidates.sort { a, b in
            if (a.name == "en0") != (b.name == "en0") { return a.name == "en0" }
            if a.isPrivate != b.isPrivate { return a.isPrivate }
            if a.name != b.name { return a.name < b.name }
            return a.address < b.address
        }

        var seen = Set<String>()
        return candidates.compactMap { entry in
            seen.insert(entry.address).inserted ? entry.address : nil
        }
    }

    private static func isRFC1918(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        return false
    }
}
