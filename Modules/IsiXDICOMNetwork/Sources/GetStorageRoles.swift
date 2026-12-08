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

/// How a C-GET proposes the Storage presentation contexts its images come back on.
///
/// A C-GET receives its C-STORE sub-operations on the association it asked
/// on, so for each Storage class this end is the one that stores. The
/// standard has the requestor say so with an SCP/SCU Role Selection item of
/// SCU 0 and SCP 1. Some nodes refuse a context proposed that way, and with
/// it every context the images could arrive on, while they accept the same
/// context proposed with both roles or with no role item at all, answer with
/// the default roles and send the images all the same. The forms are tried in
/// this order, each on an association of its own.
///
/// The raw values are the ones the DCMTK adapter's association parameters take.
public enum GetStorageRoles: Int, Sendable, CaseIterable {
    /// Role selection with SCU 0 and SCP 1: what the standard asks of a C-GET.
    case storageSCP = 0
    /// Role selection with SCU 1 and SCP 1.
    case bothRoles = 1
    /// No role selection item: the default roles.
    case unstated = 2

    /// The order the forms are tried in when nothing is known of the node.
    public static let standardOrder: [GetStorageRoles] = [.storageSCP, .bothRoles, .unstated]

    /// How the log names the form. Fixed text: nothing of a node or a request.
    public var logName: String {
        switch self {
        case .storageSCP: return "in the SCP role"
        case .bothRoles: return "in both roles"
        case .unstated: return "without role selection"
        }
    }

    /// What a retrieve that failed says when the node refused the Storage
    /// contexts in every form.
    public static let refusedInEveryFormReason =
        "The node accepted the association and refused every Storage presentation context of the C-GET, "
        + "proposed in the SCP role, in both roles and without role selection: it has no context to send the images on"
}

/// What a node answered to the association of a C-GET, as far as the roles
/// of its Storage contexts are concerned.
public enum GetStorageNegotiation: Sendable, Equatable {
    /// No association: rejected, unreachable, a TLS failure, given up. The
    /// roles are not what it failed on.
    case notAssociated
    /// Associated without the presentation context of the C-GET service
    /// itself: the node does not offer the service this way.
    case serviceRefused
    /// Associated with the service and not one Storage context: nothing could
    /// arrive on this association.
    case storageRefused
    /// At least one Storage context was accepted.
    case storageAccepted

    public init(associated: Bool, serviceAccepted: Bool, acceptedStorageContexts: Int) {
        if !associated {
            self = .notAssociated
        } else if !serviceAccepted {
            self = .serviceRefused
        } else {
            self = acceptedStorageContexts > 0 ? .storageAccepted : .storageRefused
        }
    }
}

/// The associations one C-GET asks for, one form of the Storage contexts each,
/// until a form is accepted or all were refused.
public struct GetStorageRoleAttempts: Sendable, Equatable {
    /// The forms in the order this C-GET tries them: the one the node last
    /// accepted first, when there is one, then the others in the standard
    /// order, so a node that stops accepting it is asked the standard way again.
    public let order: [GetStorageRoles]
    private var position = 0

    public init(remembered: GetStorageRoles? = nil) {
        if let remembered {
            order = [remembered] + GetStorageRoles.standardOrder.filter { $0 != remembered }
        } else {
            order = GetStorageRoles.standardOrder
        }
    }

    /// The form of the association to ask for now.
    public var current: GetStorageRoles { order[position] }

    /// Whether a form is left to try if this one is refused.
    public var anotherFollows: Bool { position + 1 < order.count }

    /// Takes what the association asked with `current` was answered. True when
    /// a new association is to be asked for, with the form `current` then is:
    /// only when the node associated, accepted the service and refused every
    /// Storage context, and a form is left. A rejected association, a refused
    /// service and an association with a Storage context end the attempts.
    public mutating func advance(after negotiation: GetStorageNegotiation) -> Bool {
        guard negotiation == .storageRefused, anotherFollows else { return false }
        position += 1
        return true
    }

    /// Whether the node refused the Storage contexts in every form: the
    /// association that proposed the last one was answered as the others
    /// were. No other C-GET to the node, set up as it is, is answered
    /// otherwise.
    public func refusedInEveryForm(after negotiation: GetStorageNegotiation) -> Bool {
        negotiation == .storageRefused && !anotherFollows
    }
}

/// What one retrieve by C-GET knows of the Storage contexts of its node.
///
/// A retrieve asks more than one C-GET: at the IMAGE level for what the study
/// is missing, at the STUDY or SERIES level when that failed, and again for
/// what a confirmed listing still misses. Each is there for a failure that
/// another request gets around. A node that refused the Storage contexts in
/// every form answers all of them the same way, each at the cost of one
/// association for each form and of a notice: the retrieve asks it nothing
/// more, and says why once.
///
/// One for each retrieve, shared by its threads.
public final class GetRetrieveRefusal: Sendable {
    private struct State {
        var refused = false
        var told = false
    }

    private let state = Mutex(State())

    public init() {}

    /// Takes what the association that proposed the form `attempts` is at was answered.
    public func record(_ negotiation: GetStorageNegotiation, endOf attempts: GetStorageRoleAttempts) {
        if attempts.refusedInEveryForm(after: negotiation) { state.withLock { $0.refused = true } }
    }

    /// Whether the node refused the Storage contexts in every form during this retrieve.
    public var refusedInEveryForm: Bool { state.withLock { $0.refused } }

    /// Whether the retrieve asks its node another C-GET: for a failure that is
    /// not of the forms, as it always did.
    public var asksAgain: Bool { !refusedInEveryForm }

    /// The refusal was said in a notice.
    public func markTold() {
        state.withLock { $0.told = $0.refused }
    }

    /// Whether the retrieve says in a notice of its own that it ended
    /// incomplete. Not after the notice of the refusal, which said why
    /// nothing arrived: the second one stood over the first with the counts
    /// alone.
    public var tellsIncompleteRetrieve: Bool { state.withLock { !$0.told } }
}

/// What identifies a node to the memory of the form it accepts: where it
/// listens and the AE title it is called by. Two titles at one address can be
/// two applications with different rules.
public struct GetStorageRoleNode: Hashable, Sendable {
    public let host: String
    public let port: Int
    public let calledAETitle: String

    /// Host names compare without case; an AE title is compared as written,
    /// without the spaces that pad it.
    public init(host: String, port: Int, calledAETitle: String) {
        self.host = host.trimmingCharacters(in: .whitespaces).lowercased()
        self.port = port
        self.calledAETitle = calledAETitle.trimmingCharacters(in: .whitespaces)
    }
}

/// The form each node last accepted, so that the next C-GET to it starts
/// there instead of being refused first.
///
/// Kept while the application runs and not stored: after a restart the first
/// C-GET to such a node finds the form again, at the cost of the associations
/// the node refuses, and the stored nodes keep their format.
public final class GetStorageRoleMemory: Sendable {
    /// The memory of the application.
    public static let process = GetStorageRoleMemory()

    private let accepted = Mutex<[GetStorageRoleNode: GetStorageRoles]>([:])

    public init() {}

    /// The form `node` last accepted; nil when none is known.
    public func roles(for node: GetStorageRoleNode) -> GetStorageRoles? {
        accepted.withLock { $0[node] }
    }

    /// The attempts of a new C-GET to `node`, starting with the form it last accepted.
    public func attempts(for node: GetStorageRoleNode) -> GetStorageRoleAttempts {
        GetStorageRoleAttempts(remembered: roles(for: node))
    }

    /// Takes what `node` answered to an association that proposed `roles`.
    /// An accepted form is remembered. The remembered form, once refused, is
    /// forgotten: the node changed, and what it accepts now is found again.
    /// An association that failed for another reason says nothing of the roles.
    public func record(_ negotiation: GetStorageNegotiation, proposing roles: GetStorageRoles, to node: GetStorageRoleNode) {
        switch negotiation {
        case .storageAccepted:
            accepted.withLock { $0[node] = roles }
        case .storageRefused:
            accepted.withLock { if $0[node] == roles { $0[node] = nil } }
        case .notAssociated, .serviceRefused:
            break
        }
    }
}
