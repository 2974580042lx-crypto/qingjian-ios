import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(CFNetwork)
import CFNetwork
#endif

/// A hostname alone does not establish that a page is public. Check every
/// address returned by DNS, both before the initial request and each redirect.
enum PublicWebAddress {
    typealias Resolver = @Sendable (String) async throws -> [String]

    /// 1.48.1: each refusal says why, in words the user and the model can act on. With a VPN or
    /// proxy app on, the stand-in addresses such apps answer with (fake-ip) are let through:
    /// the connection goes into the tunnel, not to a device on your network.
    static func validate(_ url: URL, resolver: Resolver = resolve, tunnel: Bool? = nil) async throws {
        guard WebText.isFetchable(url), let host = url.host else { throw WebPageError.notAllowed }
        let addresses: [String]
        do { addresses = try await resolver(host) } catch { throw WebPageError.unresolvable }
        try Task.checkCancellation()
        guard !addresses.isEmpty else { throw WebPageError.unresolvable }
        if addresses.allSatisfy(isPublicIPAddress) { return }
        // Every answer pointing nowhere (0.0.0.0, 127.x, ::1): the name was poisoned on the way.
        if addresses.allSatisfy(isNowhere) { throw WebPageError.poisoned }
        let throughTunnel = tunnel ?? tunnelActive()
        if throughTunnel, addresses.allSatisfy({ isPublicIPAddress($0) || isProxyStandIn($0) }) { return }
        throw throughTunnel ? WebPageError.proxyAddress : WebPageError.localAddress
    }

    /// Addresses that lead nowhere: unspecified or loopback.
    static func isNowhere(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            return b[0] == 0 || b[0] == 127
        }
        return text == "::" || text == "::1"
    }

    /// The ranges proxy apps answer with in fake-ip mode: 198.18.0.0/15 (allowed anyway),
    /// 240.0.0.0/4, the shared 100.64.0.0/10, and unique-local IPv6 (fc00::/7, e.g. fdfe:dcba:9876::).
    /// Home networks (10.x, 172.16–31.x, 192.168.x, link-local) are never among them.
    static func isProxyStandIn(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            return (b[0] == 198 && (b[1] == 18 || b[1] == 19)) || (b[0] >= 240 && b[0] < 255)
                || (b[0] == 100 && b[1] >= 64 && b[1] <= 127)
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        return b[0] & 0xFE == 0xFC
    }

    /// A VPN or proxy app is on: its tunnel shows up among the system's per-interface proxy settings.
    static func tunnelActive() -> Bool {
        #if canImport(CFNetwork)
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = settings["__SCOPED__"] as? [String: Any] else { return false }
        return scoped.keys.contains { name in
            ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) }
        }
        #else
        return false
        #endif
    }

    static func isPublicIPAddress(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            // 198.18.0.0/15 is allowed (1.48): proxies in fake-ip mode (Clash, Shadowrocket…)
            // answer every name with an address from it and carry the connection to the real
            // site, so refusing it meant no page could be read with such a proxy on.
            switch (b[0], b[1], b[2]) {
            case (0, _, _), (10, _, _), (127, _, _), (169, 254, _), (172, 16...31, _),
                 (100, 64...127, _), (192, 168, _), (192, 0, 0), (192, 0, 2),
                 (192, 88, 99), (198, 51, 100), (203, 0, 113):
                return false
            default:
                return b[0] < 224
            }
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        // Only global unicast. This also excludes loopback, link-local, ULA,
        // multicast, IPv4-mapped and NAT64 encodings of private addresses.
        guard b[0] & 0xE0 == 0x20 else { return false }
        if b[0] == 0x20 && b[1] == 0x01 {
            if b[2] < 2 { return false } // special-use 2001::/23
            if b[2] == 0x0D && b[3] == 0xB8 { return false } // documentation
        }
        if b[0] == 0x20 && b[1] == 0x02 { return false } // 6to4 embeds IPv4
        if b[0] == 0x3F && b[1] == 0xFF && b[2] < 0x10 { return false } // documentation
        return true
    }

    static func resolve(_ host: String) async throws -> [String] {
        try await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            #if canImport(Darwin)
            hints.ai_socktype = SOCK_STREAM
            #else
            hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
            #endif
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { throw WebPageError.notAllowed }
            defer { freeaddrinfo(first) }
            var addresses: [String] = []
            var next: UnsafeMutablePointer<addrinfo>? = first
            while let entry = next {
                defer { next = entry.pointee.ai_next }
                guard let address = entry.pointee.ai_addr else { continue }
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    addresses.append(String(cString: buffer))
                }
            }
            return addresses
        }.value
    }
}
