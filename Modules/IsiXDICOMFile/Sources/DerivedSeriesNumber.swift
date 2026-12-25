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

/// The Series Number of a derived series whose writer may give none. The
/// import groups files by Series Instance UID and Series Number, so all the
/// requests that write one series need one number.
public enum DerivedSeriesNumber {
    /// `stored` has the numbers of the parts of the series the database holds.
    /// The number asked for; else, for a series named by its UID, the stored
    /// one, or one made from the UID, which the requests before the first
    /// import share; else, for a new series, one made from the time.
    public static func number(requested: Int?, seriesUID: String?, stored: [Int], now: Date, calendar: Calendar = .current) -> Int {
        if let requested { return requested }
        guard let seriesUID else {
            let time = calendar.dateComponents([.minute, .second], from: now)
            return 86532 + (time.minute ?? 0) + (time.second ?? 0)
        }
        // Several when the database split the series: the same one each time.
        return stored.min() ?? made(from: seriesUID)
    }

    /// From 90000 to 99999, above the numbers made from the time. Swift's own
    /// hash changes at each launch; this one (FNV-1a) does not.
    private static func made(from uid: String) -> Int {
        let hash = uid.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
        return 90000 + Int(hash % 10000)
    }
}
