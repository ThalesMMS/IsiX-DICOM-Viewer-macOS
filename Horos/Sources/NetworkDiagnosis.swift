//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Why a DICOM association could not be made.
///
/// Every failure to reach a node reported the same sentence. Until this change
/// it was `0000:0001 Illegal parameter` — the association thread's real
/// condition was overwritten one line after it was read — and with that
/// corrected it is `0006:031b Failed to establish association`, which is the
/// same for a closed port, an unknown host name, a firewall dropping the
/// packets, and macOS refusing the application access to the local network.
///
/// The last of those is the one people cannot guess. Since macOS Sequoia an
/// application must be granted **Local Network** access before it can open a
/// connection to another machine on the LAN, and when it is not, the connection
/// fails as if the host were unreachable. Nothing in the DICOM condition says
/// so.
///
/// Prefer an explicit protocol condition. When it does not identify the cause,
/// a separate TCP probe supplies reachability evidence only. This runs after
/// an association has already failed.
@objc(HorosNetworkDiagnosis)
public final class NetworkDiagnosis: NSObject {
    /// Whether an address is one the Local Network privacy gate covers: the
    /// private ranges, link-local, both in IPv4 and IPv6, and mDNS names.
    @objc(isLocalNetworkAddress:)
    public static func isLocalNetworkAddress(_ address: String) -> Bool {
        let host = address.lowercased()
        if host.hasSuffix(".local") || host.hasSuffix(".local.") {
            return true
        }
        var ipv4 = in_addr(), ipv6 = in6_addr()
        let bytes: [UInt8]
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            bytes = withUnsafeBytes(of: ipv4) { Array($0) }
        } else if inet_pton(AF_INET6, String(host.prefix { $0 != "%" }), &ipv6) == 1 {   // without the zone, "%en0"
            let address = withUnsafeBytes(of: ipv6) { Array($0) }
            let isMappedIPv4 = address.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff]
            guard isMappedIPv4 else {
                // Link-local (fe80::/10) and unique local (fc00::/7).
                return (address[0] == 0xfe && address[1] & 0xc0 == 0x80) || address[0] & 0xfe == 0xfc
            }
            bytes = Array(address.suffix(4))
        } else {
            // A name we have not resolved. Assume the wider internet, so the
            // local-network advice is not given where it does not apply.
            return false
        }
        switch (bytes[0], bytes[1]) {
        case (10, _), (192, 168), (169, 254):
            return true
        case (172, 16...31):
            return true
        default:
            return false
        }
    }

    /// Whether a node is on the local network by its name or by the address the
    /// name resolves to: a name of the LAN may resolve to a public IPv6 address.
    static func isLocalNetwork(host: String, resolvedAddress: @autoclosure () -> String?) -> Bool {
        isLocalNetworkAddress(host) || resolvedAddress().map(isLocalNetworkAddress(_:)) ?? false
    }

    /// The catalogs of the log: English, the same text on every machine. The
    /// sentences the user reads come from the app's catalogs, in their
    /// language. A process without an English catalog, as a tool built from
    /// this file alone, reads the sentences as written.
    static let english = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main

    /// What the translators are told of each sentence.
    private static let translatorComment = "why a DICOM node could not be reached, in the notice of the failure"

    /// The sentence for one `connect()` outcome. `code` is `errno`, or 0 when
    /// the connection succeeded, or -1 when it timed out.
    @objc(explanationForErrno:host:port:isLocalNetwork:)
    public static func explanation(forErrno code: Int32, host: String, port: Int,
                                   isLocalNetwork: Bool) -> String {
        explanation(forErrno: code, host: host, port: port, isLocalNetwork: isLocalNetwork, in: english)
    }

    /// The same sentence, in the language of the catalogs of `bundle`. The
    /// host, the port and the system's own message stay as they are.
    static func explanation(forErrno code: Int32, host: String, port: Int, isLocalNetwork: Bool,
                            in bundle: Bundle) -> String {
        let where_ = "\(host):\(port)"
        let comment = translatorComment
        let localNetworkAdvice = isLocalNetwork
            ? " " + NSLocalizedString("On macOS Sequoia and later an application must be granted Local Network access"
                + " before it can reach another machine on the LAN; if it has been denied, the"
                + " connection fails exactly like this. System Settings ▸ Privacy & Security ▸"
                + " Local Network.", bundle: bundle, comment: comment)
            : ""

        switch code {
        case 0:
            return String(format: NSLocalizedString("The port at %@ accepted a diagnostic TCP connection. "
                + "This confirms TCP reachability only; it does not establish why the DICOM operation failed.",
                bundle: bundle, comment: comment), where_)
        case ECONNREFUSED:
            return String(format: NSLocalizedString("Nothing is listening on port %ld at %@. The host answered - it "
                + "refused the connection - so this is the port or the node being down, not a "
                + "network permission.", bundle: bundle, comment: comment), port, host)
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN:
            return String(format: NSLocalizedString("There is no route to %@.", bundle: bundle, comment: comment), host)
                + localNetworkAdvice
        case -1, ETIMEDOUT:
            return String(format: NSLocalizedString("No answer from %@ within the time allowed. Something is dropping the "
                + "packets - a firewall, or a host that is not there.", bundle: bundle, comment: comment), where_)
                + localNetworkAdvice
        case EACCES, EPERM:
            return String(format: NSLocalizedString("The system refused to let this application connect to %@.",
                                                    bundle: bundle, comment: comment), where_)
                + (isLocalNetwork ? localNetworkAdvice : "")
        case EAI_NONAME_CODE:
            return String(format: NSLocalizedString("The name %@ could not be resolved. Check the spelling, or use the "
                + "address.", bundle: bundle, comment: comment), host)
                // The names of the LAN are resolved over it, which needs the permission too.
                + localNetworkAdvice
        default:
            return String(format: NSLocalizedString("The connection to %@ failed: %@.", bundle: bundle, comment: comment),
                          where_, String(cString: strerror(code)))
                + localNetworkAdvice
        }
    }

    /// A value outside errno's range, used to mean "the name did not resolve".
    static let EAI_NONAME_CODE: Int32 = -2

    /// Try to open a TCP connection, and report why it did not work. Returns 0
    /// on success, `EAI_NONAME_CODE` when the name does not resolve, -1 on
    /// timeout, and otherwise `errno`.
    @objc(probeHost:port:timeout:)
    public static func probe(host: String, port: Int, timeout: TimeInterval) -> Int32 {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil,
                             ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let list = result else {
            return EAI_NONAME_CODE
        }
        defer { freeaddrinfo(list) }

        var last: Int32 = EAI_NONAME_CODE
        var candidate: UnsafeMutablePointer<addrinfo>? = list
        while let entry = candidate {
            let descriptor = socket(entry.pointee.ai_family, entry.pointee.ai_socktype,
                                    entry.pointee.ai_protocol)
            if descriptor >= 0 {
                var flags = fcntl(descriptor, F_GETFL, 0)
                flags |= O_NONBLOCK
                _ = fcntl(descriptor, F_SETFL, flags)

                let started = connect(descriptor, entry.pointee.ai_addr,
                                      entry.pointee.ai_addrlen)
                if started == 0 {
                    close(descriptor)
                    return 0
                }
                if errno == EINPROGRESS {
                    var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    let milliseconds = Int32(max(timeout, 0) * 1000)
                    let ready = poll(&poller, 1, milliseconds)
                    if ready > 0 {
                        var error: Int32 = 0
                        var length = socklen_t(MemoryLayout<Int32>.size)
                        getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length)
                        close(descriptor)
                        if error == 0 {
                            return 0
                        }
                        last = error
                    } else if ready == 0 {
                        close(descriptor)
                        last = -1
                    } else {
                        last = errno
                        close(descriptor)
                    }
                } else {
                    last = errno
                    close(descriptor)
                }
            } else {
                last = errno
            }
            candidate = entry.pointee.ai_next
        }
        return last
    }

    /// The address a name resolves to, so the local-network question is asked
    /// about where the connection actually goes.
    @objc(firstAddressOfHost:port:)
    public static func firstAddress(ofHost host: String, port: Int) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil,
                             ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let list = result else {
            return nil
        }
        defer { freeaddrinfo(list) }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(list.pointee.ai_addr, list.pointee.ai_addrlen,
                          &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else {
            return nil
        }
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Classify only evidence in the original protocol condition. A later TCP
    /// probe cannot establish certificate validity or an A-ASSOCIATE-RJ. The
    /// sentence is in the language of the catalogs of `bundle`.
    static func protocolExplanation(_ condition: String, in bundle: Bundle = english) -> String? {
        let text = condition.lowercased()
        let comment = translatorComment
        if text.contains("certificate verify failed") {
            return NSLocalizedString("TLS certificate verification failed. Check the peer certificate, its validity and the configured trust policy.",
                                     bundle: bundle, comment: comment)
        }
        if text.contains("secure transport layer") || text.contains("tls handshake") {
            return NSLocalizedString("The TLS connection failed. Check the configured TLS protocol, cipher suites and certificate settings.",
                                     bundle: bundle, comment: comment)
        }
        // In the vendored DUL state machine, state 5 waits for association
        // response and event 17 is ARTIM_TIMER_EXPIRED (dulfsm.h).
        let associationTimer = text.contains("0006:0303") && text.contains("state 5 event 17")
        if associationTimer || text.contains("network read timeout") || text.contains("timeout in non-blocking mode") {
            return NSLocalizedString("The peer did not complete the DICOM exchange before the timeout. Check the peer service and the configured DICOM timeout; no association rejection was confirmed.",
                                     bundle: bundle, comment: comment)
        }
        if text.contains("association rejected") {
            return NSLocalizedString("The peer rejected the DICOM association. Check the called and calling AE titles and the peer's association policy.",
                                     bundle: bundle, comment: comment)
        }
        return nil
    }

    /// The reason the notice of a failed retrieve (C-GET, C-MOVE) gives, in
    /// the language of the catalogs of `bundle`: what the condition means
    /// when it names the cause, and otherwise the toolkit's condition inside a
    /// sentence of that language. No TCP probe: the association was made.
    static func retrieveExplanation(_ condition: String, in bundle: Bundle = english) -> String {
        if let reason = protocolExplanation(condition, in: bundle) {
            return reason
        }
        let comment = "why a retrieve from a DICOM node failed, in the notice of the failure"
        if condition.lowercased().contains("peer aborted") {
            return NSLocalizedString("The peer aborted the DICOM association or closed the connection. Check the peer service and its log.",
                                     bundle: bundle, comment: comment)
        }
        return String(format: NSLocalizedString("The DICOM exchange with the node failed: %@", bundle: bundle, comment: comment),
                      condition)
    }

    /// Preserve the original condition. Probe only when it does not already
    /// identify a protocol failure, and avoid replacing it with a later result.
    @objc(explainFailureToHost:port:condition:)
    public static func explainFailure(toHost host: String, port: Int, condition: String?) -> String {
        diagnoseFailure(toHost: host, port: port, condition: condition).sentence
    }

    /// The same sentence, with what the TCP probe gave when the condition did
    /// not say the cause and the probe was made: 0, an errno, -1 for no
    /// answer in time, `EAI_NONAME_CODE` for a name that does not resolve.
    /// `localizedSentence` says it in the user's language, for the notice;
    /// `sentence`, in English, is the log's.
    static func diagnoseFailure(toHost host: String, port: Int, condition: String?)
        -> (sentence: String, localizedSentence: String, connectError: Int32?) {
        let lines = (condition ?? "")
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let flattened = lines.joined(separator: "; ")
        // The error a connection that does not block leaves while it is being
        // made is read where the connection failed: under a sentence that says
        // how it ended, it would say a connection in progress.
        let inProgress = ": " + String(cString: strerror(EINPROGRESS)).lowercased()
        let told = lines.filter { !$0.lowercased().hasSuffix(inProgress) }.joined(separator: "; ")
        let sentence: String, localized: String
        var connectError: Int32?
        if let protocolReason = protocolExplanation(flattened) {
            sentence = protocolReason
            localized = protocolExplanation(flattened, in: .main) ?? protocolReason
        } else {
            let code = probe(host: host, port: port, timeout: 2)
            let local = isLocalNetwork(host: host, resolvedAddress: firstAddress(ofHost: host, port: port))
            sentence = explanation(forErrno: code, host: host, port: port, isLocalNetwork: local)
            localized = explanation(forErrno: code, host: host, port: port, isLocalNetwork: local, in: .main)
            connectError = code
        }
        // The condition is the toolkit's, as it is in both.
        let toolkit = told.isEmpty ? "" : " (\(told))"
        return (sentence + toolkit, localized + toolkit, connectError)
    }
}
