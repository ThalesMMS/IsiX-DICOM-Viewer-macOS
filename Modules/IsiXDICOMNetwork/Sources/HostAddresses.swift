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
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let address = current.pointee.ai_addr,
               getnameinfo(address, current.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
            entry = current.pointee.ai_next
        }
        return addresses
    }
}
