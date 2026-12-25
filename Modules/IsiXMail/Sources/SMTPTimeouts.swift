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

/// How long a delivery waits on one port before it gives it up, and what the
/// silence of a server that was not heard yet means there.
public struct SMTPTimeouts: Equatable, Sendable {
    /// For the TCP connection to open.
    public var opening: TimeInterval = 10
    /// For the greeting, before the server is taken for one that waits for a
    /// TLS handshake.
    public var silenceBeforeTLS: TimeInterval = 1
    /// For the greeting, where silence does not mean TLS. A server may look up
    /// the client's name, or make senders of spam wait, before it greets.
    public var greeting: TimeInterval = 30
    /// For each line of the server after that, and for a TLS handshake.
    public var reply: TimeInterval = 60
    /// For the server to take the message, once it was sent to its end.
    public var acceptance: TimeInterval = 300
    /// The ports on which a server always greets first, in plain text: a
    /// handshake started there would only break the conversation.
    public var plainTextPorts: Set<Int> = [25, 587]

    public init() {}

    /// Whether a silent server on this port may be waiting for a TLS
    /// handshake, as on port 465 and any port of a server's own.
    public func mayAwaitTLS(onPort port: Int) -> Bool {
        !plainTextPorts.contains(port)
    }

    /// How long to wait for the greeting on this port.
    public func greeting(onPort port: Int, tlsMode: SMTPTLSMode) -> TimeInterval {
        tlsMode != .none && mayAwaitTLS(onPort: port) ? silenceBeforeTLS : greeting
    }
}
