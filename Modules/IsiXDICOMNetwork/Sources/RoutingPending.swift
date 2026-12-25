//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation

// What the routing queue has yet to do for a database, as it is kept in the
// folder of that database, so that it outlives the application: the images
// that wait for the hour of a rule, and those chosen that have yet to arrive.
// Images are told by their ID in the index and rules by a reference, so the
// file holds no patient and no path.

/// Which rule something is queued for, to find it again in the preferences when
/// its hour comes, or in another run.
public struct RoutingRuleReference: Sendable, Hashable, Codable {
    var name: String?
    var destination: String?
    /// Tells rules of the same name and destination apart.
    var digest: String
    /// The rule itself, when the preferences do not hold it: a plugin gave it.
    var given: RoutingRule?
    /// Whether the autorouting queued it, which a preference turns off, rather
    /// than someone who asked for it by hand while it was off.
    public var isAutomatic: Bool

    public init(_ rule: RoutingRule, isStored: Bool = true, isAutomatic: Bool = true) {
        name = rule.name
        destination = rule.destinationName
        digest = Self.digest(of: rule)
        given = isStored ? nil : rule
        self.isAutomatic = isStored && isAutomatic
    }

    /// The rule as it is now: the same one, or the one of that name when it was
    /// edited. Nil when it was removed or renamed, or when it cannot be told
    /// which of several of that name it was.
    public func rule(in stored: [RoutingRule]) -> RoutingRule? {
        if let given { return given }
        if let same = stored.first(where: { Self.digest(of: $0) == digest }) { return same }
        let named = stored.filter { $0.name == name }
        let alike = named.filter { $0.destinationName == destination }
        if alike.count == 1 { return alike[0] }
        return named.count == 1 ? named[0] : nil
    }

    /// The same reference, to the rule as it is now.
    func updated(to rule: RoutingRule) -> RoutingRuleReference {
        given == nil ? RoutingRuleReference(rule, isAutomatic: isAutomatic) : self
    }

    /// The name, as a log line prints it.
    var loggedName: String { name ?? "(null)" }

    private static func digest(of rule: RoutingRule) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(rule) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Images that wait for the hour of a rule with a schedule.
public struct RoutingRequest: Sendable, Hashable, Codable {
    var id = UUID()
    public var rule: RoutingRuleReference
    /// The images, by their IDs in the index of their database.
    public var images: [String]
    /// When they arrived, which a delay counts from.
    public var arrival: Date
    /// When the rule is read again and applied, if it still may be.
    public var due: Date

    public init(rule: RoutingRuleReference, images: [String], arrival: Date, due: Date) {
        self.rule = rule
        self.images = images
        self.arrival = arrival
        self.due = due
    }
}

/// What waits in one database.
public struct RoutingPending: Sendable, Hashable, Codable {
    /// A `RoutingOrder`, without what is read again from the database.
    struct Order: Sendable, Hashable, Codable {
        var rule: RoutingRuleReference
        var images: [String]
        var failureRetry: Int32
        var nextTry: Date?
    }

    var version = 1
    var requests: [RoutingRequest] = []
    var orders: [Order] = []

    var isEmpty: Bool { requests.isEmpty && orders.isEmpty }
}

/// Where the queue keeps what waits in each database between two runs.
public protocol RoutingPendingStore: Sendable {
    /// What was kept for `database`; nil for nothing.
    func load(database: String) throws -> RoutingPending?
    /// Keeps `pending` in place of what was kept; nil for nothing.
    func save(_ pending: RoutingPending?, database: String) throws
}

/// The store of the application: a file in the folder of the database, beside
/// its index, whose name is the key the queue knows the database by.
public struct RoutingPendingFolder: RoutingPendingStore {
    public static let fileName = "PendingRouting.plist"

    public init() {}

    private func file(_ database: String) -> URL {
        URL(fileURLWithPath: database, isDirectory: true).appendingPathComponent(Self.fileName)
    }

    /// Whether anything is kept for `database`.
    public func holdsAny(database: String) -> Bool {
        FileManager.default.fileExists(atPath: file(database).path)
    }

    public func load(database: String) throws -> RoutingPending? {
        guard holdsAny(database: database) else { return nil }
        let pending = try PropertyListDecoder().decode(RoutingPending.self, from: Data(contentsOf: file(database)))
        guard pending.version == 1 else { throw CocoaError(.fileReadUnknown) }
        return pending
    }

    public func save(_ pending: RoutingPending?, database: String) throws {
        guard let pending else {
            if holdsAny(database: database) { try FileManager.default.removeItem(at: file(database)) }
            return
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(pending).write(to: file(database), options: .atomic)
    }
}
