import Darwin
import Foundation

/// Cleans up a typed or pasted device address.
public enum KVMAddress {
    /// The host name or IP address in `text`, or nil if there is none that works. Takes a
    /// web address such as "https://192.168.4.42:443/login" too. The device answers on
    /// port 443 only, so another port is an error. IPv6 addresses come back without brackets.
    public static func normalize(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = s.range(of: "://") {
            guard ["http", "https"].contains(s[..<scheme.lowerBound].lowercased()) else { return nil }
            s = String(s[scheme.upperBound...])
        }
        if let end = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<end]) }
        if isIPv6(s) { return s }
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let inner = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            return isIPv6(inner) && (rest.isEmpty || rest == ":443") ? inner : nil
        }
        if s.hasSuffix(":443") { s = String(s.dropLast(4)) }
        let allowed = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber || "-._".contains(c)) }
        guard !s.isEmpty, s.allSatisfy(allowed), s.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return s
    }

    static func isIPv6(_ s: String) -> Bool {
        var addr = in6_addr()
        return inet_pton(AF_INET6, s, &addr) == 1
    }
}
