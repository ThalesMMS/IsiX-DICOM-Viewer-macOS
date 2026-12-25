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

/// The day of birth behind the instant a study stores.
///
/// A date of birth is a day, with no time zone. A study stores it as an
/// instant: midnight of that day where the computer was when the file was
/// read. Every reader formats the instant where the computer is now, and a
/// plugin of the former SDKs reads the stored instant itself, so the form
/// stays. Once the computer is further west than it was, the same instant is
/// the evening before, and the list, the age, a query sent to a server and
/// the identifier of the patient made again from it all have the wrong day.
///
/// So a database remembers the time zone its dates of birth read right in,
/// and when it opens in another one, each date that reads as another day is
/// stored again as midnight of its own day where the computer is now.
public enum StoredBirthDate {

    /// The instant to store in place of `stored`; nil when it reads as its
    /// own day in `current`, or when its day cannot be told.
    ///
    /// - Parameters:
    ///   - stored: the instant the study has.
    ///   - identifierDay: the day of birth the study's patient identifier
    ///     ends with, as YYYYMMDD, when the preferences make it part of it.
    ///   - writtenIn: the time zone the database's dates read right in; nil
    ///     for a database that has not recorded one.
    ///   - current: the time zone of the computer now.
    public static func instant(replacing stored: Date, identifierDay: String?, writtenIn: TimeZone?, current: TimeZone) -> Date? {
        guard let day = day(of: stored, identifierDay: identifierDay, writtenIn: writtenIn),
              text(of: stored, in: current) != day else { return nil }
        return midnight(of: day, in: current)
    }

    /// The day of birth, as YYYYMMDD: the day the instant is in the time zone
    /// the database recorded. Without one, the day the patient identifier
    /// keeps, when the instant is midnight of that day somewhere: time zones
    /// run from twelve hours behind Greenwich to fourteen ahead. An
    /// identifier whose day is further from the instant was made from other
    /// data, and tells nothing.
    public static func day(of stored: Date, identifierDay: String?, writtenIn: TimeZone?) -> String? {
        if let writtenIn { return text(of: stored, in: writtenIn) }
        guard let kept = identifierDay, let greenwich = midnight(of: kept, in: .gmt) else { return nil }
        let offset = stored.timeIntervalSince(greenwich)
        return offset >= -14 * 3600 && offset <= 12 * 3600 ? kept : nil
    }

    /// The day of birth, as YYYYMMDD, that `stored` tells two studies of one
    /// patient by, whichever time zones they were imported in: the day it is
    /// midnight of in `current`, or else the one the study's patient identifier
    /// keeps, when it is that day somewhere, and at last the day it reads as.
    public static func day(of stored: Date, identifierDay: String?, readIn current: TimeZone) -> String {
        let read = text(of: stored, in: current)
        if midnight(of: read, in: current) == stored { return read }
        return day(of: stored, identifierDay: identifierDay, writtenIn: nil) ?? read
    }

    /// The day `instant` is in `zone`, as YYYYMMDD.
    public static func text(of instant: Date, in zone: TimeZone) -> String {
        let day = calendar(in: zone).dateComponents([.year, .month, .day], from: instant)
        return String(format: "%04d%02d%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// The first instant of the day `day` (YYYYMMDD) in `zone`; nil for a
    /// text that is not a day of the calendar.
    public static func midnight(of day: String, in zone: TimeZone) -> Date? {
        guard day.utf8.count == 8, let number = Int(day), number > 0 else { return nil }
        let components = DateComponents(year: number / 10000, month: number / 100 % 100, day: number % 100)
        guard let instant = calendar(in: zone).date(from: components), text(of: instant, in: zone) == day else { return nil }
        return instant
    }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
