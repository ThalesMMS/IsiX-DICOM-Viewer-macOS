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

/// What a retrieve of several studies knows of the nodes that refused the
/// Storage contexts of a C-GET in every form.
///
/// The refusal is of how the node is set up, not of the study asked for: the
/// next study of the same node (the same address, port and called AE title)
/// is answered the same way, at the cost of one association for each form
/// and of a notice of its own. The batch asks such a node once. The studies
/// that follow from it are not asked for, and one notice, the one of the
/// refusal, says how many of the batch did not come.
///
/// Any other failure leaves the batch as it was: the next study is asked.
///
/// One for each batch, shared by its retrieves, and of no other: the next
/// retrieve asks the node again, which may have been set up otherwise since.
///
/// A batch of the retrieve queue runs in turns: it yields to a retrieve put
/// ahead of it and resumes later with what had not ended. The batch is the
/// same through its turns, and so is what it knows: a memory made anew for
/// each turn forgot the notice a turn that yielded was holding, and which of
/// its retrieves the node had not sent, so that they were told as incomplete
/// with nothing said of why. A retrieve the batch names (`asksRetrieve(_:from:)`,
/// `leave(_:to:)`) is counted once, however many turns come to it.
public final class GetBatchRefusal: Sendable {
    /// A node that refused every form during the batch.
    public struct Refusal: Sendable, Equatable {
        public let node: GetStorageRoleNode
        /// What the notice of the refusal says of the node and of the answer
        /// it gave; nil when the retrieve it happened in tells no failure.
        public let notice: String?
        /// The retrieves of the batch that brought nothing from the node: the
        /// one it refused, and those not asked after it.
        public let retrieves: Int
    }

    private struct Entry {
        var notice: String?
        /// The retrieve refused, and those not asked that the batch did not name.
        var retrieves = 1
        /// The retrieves the batch named: the one refused and those not asked.
        var named: Set<ObjectIdentifier> = []

        /// The first one named is the retrieve refused, already counted.
        var count: Int { retrieves + max(named.count - 1, 0) }
    }

    private struct State {
        var refusals: [GetStorageRoleNode: Entry] = [:]
        var order: [GetStorageRoleNode] = []
    }

    private let state = Mutex(State())

    /// The credentials the nodes of the batch refused to its WADO-URI
    /// requests, through the same turns.
    public let credentials = WADORefusedCredentials()

    public init() {}

    /// Takes what the association that proposed the form `attempts` is at was
    /// answered by `node`. Only the refusal of the last form is one of every form.
    public func record(_ negotiation: GetStorageNegotiation, endOf attempts: GetStorageRoleAttempts, by node: GetStorageRoleNode) {
        guard attempts.refusedInEveryForm(after: negotiation) else { return }
        state.withLock { state in
            guard state.refusals[node] == nil else { return }
            state.refusals[node] = Entry()
            state.order.append(node)
        }
    }

    /// Whether `node` refused every form during this batch.
    public func refused(_ node: GetStorageRoleNode) -> Bool {
        state.withLock { $0.refusals[node] != nil }
    }

    /// Whether the batch asks `node` for another retrieve by C-GET. One that
    /// is not asked is counted among those the node did not send.
    public func asksRetrieve(from node: GetStorageRoleNode) -> Bool {
        state.withLock { state in
            guard state.refusals[node] != nil else { return true }
            state.refusals[node]?.retrieves += 1
            return false
        }
    }

    /// Whether the batch asks `node` for the retrieve `retrieve`, which it
    /// names so that a turn that comes to it again does not count it twice.
    public func asksRetrieve(_ retrieve: ObjectIdentifier, from node: GetStorageRoleNode) -> Bool {
        state.withLock { state in
            guard state.refusals[node] != nil else { return true }
            state.refusals[node]?.named.insert(retrieve)
            return false
        }
    }

    /// Names `retrieve` as the one `node` refused in every form. Nothing is
    /// kept of a node that refused nothing so.
    public func leave(_ retrieve: ObjectIdentifier, to node: GetStorageRoleNode) {
        state.withLock { state in
            guard state.refusals[node] != nil else { return }
            state.refusals[node]?.named.insert(retrieve)
        }
    }

    /// The node whose refusal left `retrieve` without its images, in any
    /// turn of the batch; nil for a retrieve no refusal of every form stopped.
    public func node(refusing retrieve: ObjectIdentifier) -> GetStorageRoleNode? {
        state.withLock { state in
            state.order.first { state.refusals[$0]?.named.contains(retrieve) == true }
        }
    }

    /// Keeps the notice of the refusal of `node` for the batch to give once
    /// it has ended, with the count. Answers whether it was kept: a notice of
    /// a node that refused nothing in every form is the caller's to give.
    public func hold(notice: String, of node: GetStorageRoleNode) -> Bool {
        state.withLock { state in
            guard let refusal = state.refusals[node] else { return false }
            if refusal.notice == nil { state.refusals[node]?.notice = notice }
            return true
        }
    }

    /// The nodes that refused every form, in the order they did.
    public var refusals: [Refusal] {
        state.withLock { state in
            state.order.compactMap { node in
                state.refusals[node].map { Refusal(node: node, notice: $0.notice, retrieves: $0.count) }
            }
        }
    }
}
