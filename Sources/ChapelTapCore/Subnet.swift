import Foundation

/// IPv4 subnet arithmetic for the LAN scan. Deliberately conservative: the
/// scan is a guest on someone else's network, so it stays inside the local
/// subnet and refuses to enumerate huge ranges.
public enum Subnet {

    /// Hard cap on hosts probed in one scan (a /22). Larger networks should
    /// use a manually entered preset instead of a sweep.
    public static let maxHosts = 1022

    public static func parseIPv4(_ string: String) -> UInt32? {
        let parts = string.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let octet = UInt32(part), octet <= 255,
                  String(octet) == part || part == "0"
            else { return nil }
            value = (value << 8) | octet
        }
        return value
    }

    public static func formatIPv4(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String((value >> UInt32($0)) & 0xFF) }
            .joined(separator: ".")
    }

    public static func isPrivate(_ value: UInt32) -> Bool {
        let a = value >> 24
        let b = (value >> 16) & 0xFF
        switch a {
        case 10: return true
        case 172: return (16...31).contains(b)
        case 192: return b == 168
        default: return false
        }
    }

    /// All usable host addresses in the subnet containing `address` under
    /// `netmask`, excluding the network address, broadcast address, and the
    /// address itself. Returns nil for non-private or oversized subnets.
    public static func hosts(address: String, netmask: String) -> [String]? {
        guard let ip = parseIPv4(address),
              let mask = parseIPv4(netmask),
              isPrivate(ip)
        else { return nil }

        let network = ip & mask
        let broadcast = network | ~mask
        let count = Int(broadcast - network) - 1
        guard count > 0, count <= maxHosts else { return nil }

        var result: [String] = []
        result.reserveCapacity(count)
        var current = network + 1
        while current < broadcast {
            if current != ip {
                result.append(formatIPv4(current))
            }
            current += 1
        }
        return result
    }

    /// Hosts to probe for a local interface. A home or building network
    /// is often a /16 or /20, far beyond the scan cap; rather than skip
    /// it entirely, narrow to the /24 containing this Mac, which is
    /// where a same-network camera almost always lives. Anything wider
    /// belongs in an explicitly named extra range.
    public static func hostsForInterface(address: String, netmask: String) -> [String]? {
        if let hosts = hosts(address: address, netmask: netmask) {
            return hosts
        }
        guard let ip = parseIPv4(address), isPrivate(ip) else { return nil }
        let network = formatIPv4(ip & 0xFFFF_FF00)
        return hosts(cidr: "\(network)/24")?.filter { $0 != address }
    }

    /// All usable host addresses in a CIDR range such as
    /// "192.168.50.0/24". Buildings often put cameras on a different
    /// subnet or VLAN than the Wi-Fi a laptop joins, so the scan accepts
    /// extra ranges the user names explicitly. Same guardrails as the
    /// local-subnet scan: private addresses only, capped host count.
    /// Returns nil for malformed, non-private, or oversized ranges.
    public static func hosts(cidr: String) -> [String]? {
        let parts = cidr.trimmingCharacters(in: .whitespaces)
            .split(separator: "/")
        guard parts.count == 2,
              let ip = parseIPv4(String(parts[0])),
              let prefix = Int(parts[1]),
              (0...32).contains(prefix),
              isPrivate(ip)
        else { return nil }

        let mask: UInt32 = prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)
        let network = ip & mask
        let broadcast = network | ~mask
        let count = Int(broadcast - network) - 1
        guard count > 0, count <= maxHosts else { return nil }

        var result: [String] = []
        result.reserveCapacity(count)
        var current = network + 1
        while current < broadcast {
            result.append(formatIPv4(current))
            current += 1
        }
        return result
    }

    /// Parse a comma- or space-separated list of CIDR ranges, as typed
    /// into Settings. Invalid entries are dropped, not fatal.
    public static func parseRangeList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map(String.init)
            .filter { hosts(cidr: $0) != nil }
    }

    /// Prefix length for display, e.g. 24 for 255.255.255.0.
    public static func prefixLength(netmask: String) -> Int? {
        guard let mask = parseIPv4(netmask) else { return nil }
        return mask.nonzeroBitCount
    }
}
