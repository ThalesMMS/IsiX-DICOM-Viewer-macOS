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

/// The screens the viewers do not use, kept by the lasting identity of each
/// display: the number of a screen is the system's for a session, and another
/// screen may have it after a restart or a reconnection.
///
/// The preferences hold two values. The record, `[identity: number]`, decides.
/// The list of numbers is the older of the two and is still there for the
/// plugins that read and write it: it names, by their numbers of now, the
/// excluded screens that are connected. The record keeps the number written to
/// the list for each screen, 0 for one that is away, so that a list written by
/// somebody else (an earlier version, a plugin) is told from one that only
/// speaks of a former numbering.
@objc(IsiXViewerScreenExclusions)
public final class ViewerScreenExclusions: NSObject {

    /// The record as it should be now: its keys are the excluded screens.
    /// `stored` and `numbers` are the two values as the preferences have them,
    /// `connected` the numbers of the connected screens by their identities.
    ///
    /// A list that is not the one the record goes with is taken by the numbers
    /// of now, once: it decides for the connected screens, a number none of
    /// them has is dropped, and the screens that are away stay as they were.
    @objc(recordFromStored:numbers:connected:)
    public static func record(from stored: [String: Any]?, numbers: [Any], connected: [String: Int]) -> [String: Int] {
        var excluded = Set((stored ?? [:]).keys)
        let listed = Set(numbers.compactMap { $0 as? Int })
        if listed != Set(self.numbers(of: stored ?? [:])) {
            excluded.subtract(connected.keys)
            excluded.formUnion(connected.filter { listed.contains($0.value) }.keys)
        }
        return Dictionary(uniqueKeysWithValues: excluded.map { ($0, connected[$0] ?? 0) })
    }

    /// The list of numbers that goes with `record`.
    @objc(numbersOfRecord:)
    public static func numbers(of record: [String: Any]) -> [Int] {
        record.values.compactMap { $0 as? Int }.filter { $0 != 0 }.sorted()
    }
}
