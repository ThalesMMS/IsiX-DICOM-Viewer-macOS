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
import Synchronization

/// The credentials that nodes refused to WADO-URI requests, with HTTP 401,
/// during one operation.
///
/// A WADO-URI retrieve sends one request for each instance. Asked again with
/// the credential it has just refused, a node refuses it once for each
/// instance of each study, and a server that locks an account after a few
/// failures locks it. The operation asks such a node for nothing more with
/// that credential.
///
/// One for each operation, shared by its studies, and of no other: the next
/// one asks again, as the credential may have been corrected since. Kept in
/// memory only, and never logged.
public final class WADORefusedCredentials: Sendable {
    private struct Refusal: Hashable {
        let node: String
        let authorization: String?
    }

    private let refused = Mutex(Set<Refusal>())

    public init() {}

    /// `node` answered 401 to a request with `authorization`, nil for none.
    public func insert(node: String, authorization: String?) {
        refused.withLock { _ = $0.insert(Refusal(node: node, authorization: authorization)) }
    }

    /// Whether `node` refused `authorization` during this operation.
    public func contains(node: String, authorization: String?) -> Bool {
        refused.withLock { $0.contains(Refusal(node: node, authorization: authorization)) }
    }
}
