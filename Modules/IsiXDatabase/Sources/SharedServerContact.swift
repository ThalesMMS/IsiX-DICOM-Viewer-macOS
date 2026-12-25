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

/// Whether the server of a shared database still answers the updates of its
/// index, and what the list says when it does not.
///
/// The list of a shared database is a copy that stays on screen, and opens the
/// images already fetched, whatever becomes of the server. One update that
/// fails is a passing trouble of the network; from the second in a row on, the
/// list says since when it is as it was.
public struct SharedServerContact: Sendable, Equatable {
    /// How an update of the index ended.
    public enum Update: Sendable, Equatable {
        case succeeded(Date)
        case failed(reason: String)
        /// Not asked for, as a viewer reads the index: it says nothing of the server.
        case heldBack
    }

    /// What the list shows.
    public struct Notice: Sendable, Equatable {
        public let text: String
        public let reason: String
    }

    /// The failures in a row after which the list says so.
    public static let failuresToTell = 2

    private var failures = 0
    private var reason = ""
    private var lastContact: Date?

    public init() {}

    /// Takes note of `update`; whether what the list shows changes with it.
    public mutating func record(_ update: Update) -> Bool {
        let former = self
        switch update {
        case .succeeded(let date):
            (failures, reason, lastContact) = (0, "", date)
        case .failed(let reason):
            (failures, self.reason) = (failures + 1, reason)
        case .heldBack:
            break
        }
        return isLost != former.isLost || (isLost && reason != former.reason)
    }

    private var isLost: Bool { failures >= Self.failuresToTell && lastContact != nil }

    /// Nil while the server answers. The time is that of the last update that
    /// succeeded, with its day when it was not today.
    public func notice(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> Notice? {
        guard isLost, let lastContact else { return nil }
        let formatter = DateFormatter()
        (formatter.calendar, formatter.timeZone, formatter.locale) = (calendar, calendar.timeZone, locale)
        formatter.timeStyle = .short
        formatter.dateStyle = calendar.isDate(lastContact, inSameDayAs: now) ? .none : .short
        let text = String(format: NSLocalizedString("NO CONTACT WITH THE SERVER SINCE %@: this list may be out of date. / ", comment: "Before the description of the list of a shared database, whose updates fail; followed by the time, or the date and time, of the last one that succeeded"),
                          formatter.string(from: lastContact))
        return Notice(text: text, reason: reason)
    }

    /// Where a server entered by its name is now, when that is no longer
    /// `current`: the first of the addresses its name has. Nil when it still
    /// has that one, or when the name was not found.
    public static func newAddress(current: String?, resolved: [String]) -> String? {
        guard let first = resolved.first, !resolved.contains(where: { $0 == current }) else { return nil }
        return first
    }
}
