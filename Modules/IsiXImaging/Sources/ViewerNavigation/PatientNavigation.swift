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

/// Where "Next Patient" and "Previous Patient" go in the study list. Found
/// before the viewers close: without a study to open, they stay.
public enum PatientNavigation {

    public enum Destination: Equatable, Sendable {
        /// The row of the list to open.
        case row(Int)
        /// No other patient with images that way.
        case endOfList
        /// The patient on screen has no study in the list.
        case notListed
    }

    /// The row that comes after (`direction` 1) or before (-1) the patient on
    /// screen.
    ///
    /// The patient's row is the most recent of its studies the viewers show,
    /// whichever window is active: a prior exam opened to compare has a row of
    /// its own far down a list by date, and is in no row of a list filtered by
    /// date. When the list has none of those shown, it is the most recent of
    /// the patient's studies there. A study without a patient identifier
    /// stands for itself only.
    ///
    /// - Parameters:
    ///   - rows: the rows of the list, in its order.
    ///   - current: the study of the active viewer.
    ///   - shown: the studies of all the viewers, of any patient.
    ///   - patientUID: the patient identifier of a row or a study; a row
    ///     without one is stepped over.
    ///   - date: the date of a row.
    ///   - opens: whether a row has something to open; asked only of the rows
    ///     of other patients, one after the other.
    public static func destination(in rows: [AnyObject], direction: Int, current: AnyObject?, shown: [AnyObject],
                                   patientUID: (AnyObject) -> String?, date: (AnyObject) -> Date?,
                                   opens: (AnyObject) -> Bool) -> Destination {
        guard let current else { return .notListed }
        let patient = patientUID(current)
        func isPatient(_ other: AnyObject) -> Bool {
            guard case .identifier(let identifier) = PatientStudyOrder.Patient(identifier: patient, name: nil) else { return false }
            return patientUID(other).map { isSame($0, identifier) } ?? false
        }
        func mostRecent(_ indices: [Int]) -> Int? {
            indices.map { (index: $0, date: date(rows[$0]) ?? .distantPast) }
                .reduce(nil as (index: Int, date: Date)?) { found, row in found.map { !($0.date < row.date) } ?? false ? found : row }?.index
        }
        let onScreen = Set(([current] + shown.filter(isPatient)).map(ObjectIdentifier.init))
        guard var index = mostRecent(rows.indices.filter { onScreen.contains(ObjectIdentifier(rows[$0])) })
            ?? mostRecent(rows.indices.filter { isPatient(rows[$0]) }) else { return .notListed }

        guard direction != 0 else { return .endOfList }
        while true {
            index += direction
            guard rows.indices.contains(index) else { return .endOfList }
            guard let other = patientUID(rows[index]), !(patient.map { isSame(other, $0) } ?? false) else { continue }
            if opens(rows[index]) { return .row(index) }
        }
    }

    private static func isSame(_ a: String, _ b: String) -> Bool {
        (a as NSString).compare(b, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}
