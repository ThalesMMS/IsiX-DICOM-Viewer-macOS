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

/// What the page that edits an account of the web portal sent: which studies
/// the account loses and when it ends.
///
/// The page can come back without its studies or its date, when its
/// script did not run or when an administrator customized it. What it did not
/// send is no order to remove or to end anything.
public struct PortalAccountForm {
    public let fields: [String: String]

    /// The parameters of the request. A field sent without a value, or more
    /// than once, is as good as not sent.
    public init(_ parameters: [AnyHashable: Any]) {
        var fields: [String: String] = [:]
        for case let (name as String, value as String) in parameters { fields[name] = value }
        self.fields = fields
    }

    public func isChecked(_ name: String) -> Bool { fields[name] == "on" }

    /// The identifiers of the studies removed from the list in the page. Those
    /// it does not name stay: the account may have got them since it was shown.
    public var removedStudies: Set<String> {
        // The page's escape() encodes each identifier; the form has already
        // decoded the list they are in.
        Set((fields["removedStudies"] ?? "").components(separatedBy: ",").compactMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).removingPercentEncoding
        }.filter { !$0.isEmpty })
    }

    public enum Term: Equatable {
        /// The year, the month and the day did not all come.
        case unsaid
        case date(Date)
        /// They make no date, or one that is not in the future: the account
        /// would be deleted within a minute.
        case refused
    }

    /// When the account ends, by the menus of the page, which count the months
    /// from 0. The day the account already ends on keeps its time: the menus
    /// do not show it.
    public func term(current: Date?, now: Date = Date(), in timeZone: TimeZone = NSTimeZone.default) -> Term {
        let sent = ["year", "month", "day"].compactMap { fields["deletionDate_" + $0] }.filter { !$0.isEmpty }
        guard sent.count == 3 else { return .unsaid }
        let numbers = sent.compactMap { Int($0) }
        guard numbers.count == 3, (0..<12).contains(numbers[1]) else { return .refused }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = DateComponents(calendar: calendar, year: numbers[0], month: numbers[1] + 1, day: numbers[2])
        guard day.isValidDate, let date = calendar.date(from: day) else { return .refused }
        if let current, current > now, calendar.isDate(current, inSameDayAs: date) { return .date(current) }
        return date > now ? .date(date) : .refused
    }
}
