//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The numeric addresses of a host, compared to tell whether a node of the
/// list is the peer of an association.
public enum HostAddresses {

    /// The bytes of a numeric address: 4 for IPv4, 16 for IPv6. An
    /// IPv4-mapped IPv6 address (::ffff:a.b.c.d), which is how a listener that
    /// takes IPv6 and IPv4 on one socket reads an IPv4 peer, gives its IPv4
    /// address. Brackets and a zone ("%en0") are left out. Nil for text that
    /// is not a numeric address, such as a host name.
    public static func numeric(_ text: String) -> [UInt8]? {
        var address = text.trimmingCharacters(in: .whitespaces)
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        if let zone = address.firstIndex(of: "%") { address = String(address[..<zone]) }
        var version4 = in_addr()
        if inet_pton(AF_INET, address, &version4) == 1 {
            return withUnsafeBytes(of: &version4) { Array($0) }
        }
        var version6 = in6_addr()
        guard inet_pton(AF_INET6, address, &version6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &version6) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
            return Array(bytes[12...])
        }
        return bytes
    }

    /// The numeric addresses `host` stands for: itself when it is one,
    /// otherwise those `resolve` gives for the name. None for an empty host,
    /// and for a name that does not resolve.
    public static func numericAddresses(of host: String, resolve: (String) -> [String]) -> Set<[UInt8]> {
        if let address = numeric(host) { return [address] }
        let name = host.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return [] }
        return Set(resolve(name).compactMap(numeric))
    }

    /// Whether the peer at the numeric address `peer` is this Mac: a loopback
    /// address, or one of `interfaces`, the numeric addresses its interfaces
    /// hold. A connection cannot come from elsewhere with one of them: the
    /// answer to it would never leave this Mac. That holds for an IPv6
    /// link-local address only on its own interface: fe80::1 is the loopback
    /// interface's on every Mac, and any computer of the network may have it
    /// on its own, so its zone ("%en0") must be the same too.
    public static func isThisMac(_ peer: String, interfaces: () -> [String] = interfaceAddresses) -> Bool {
        guard let address = numeric(peer) else { return false }
        if address.count == 4 ? address[0] == 127 : address == Array(repeating: 0, count: 15) + [1] { return true }
        let isLinkLocal = address.count == 16 && address[0] == 0xfe && address[1] & 0xc0 == 0x80
        return interfaces().contains { numeric($0) == address && (!isLinkLocal || zone(of: $0) == zone(of: peer)) }
    }

    private static func zone(of address: String) -> Substring? {
        address.firstIndex(of: "%").map { address[$0...] }
    }

    /// The numeric addresses, as text, the interfaces of this Mac hold now: a
    /// new one, from DHCP or a VPN, counts as soon as it is there.
    public static func interfaceAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
            guard let address = entry.pointee.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
            return numericText(address, length: socklen_t(address.pointee.sa_len))
        }
    }

    /// The numeric text of a socket address, an IPv6 link-local one with its zone.
    private static func numericText(_ address: UnsafePointer<sockaddr>, length: socklen_t) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The numeric addresses, as text, the system resolves the host name
    /// `name` to; none when it does not resolve. It waits for the name
    /// service, so it is asked only when an address must be compared.
    public static func resolve(_ name: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            if let address = current.pointee.ai_addr, let text = numericText(address, length: current.pointee.ai_addrlen) {
                addresses.append(text)
            }
            entry = current.pointee.ai_next
        }
        return addresses
    }
}
