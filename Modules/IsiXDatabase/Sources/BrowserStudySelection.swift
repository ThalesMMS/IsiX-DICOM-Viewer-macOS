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
import IsiXContracts

/// What the database window does with a study it is asked to select.
///
/// The window lists the studies of one database. A study of another database
/// is selected by showing that database, and changing the database shown
/// closes every viewer. A selection somebody asked for - a click in the
/// window's history, a study named by XML-RPC, a `horos://` link, a plugin's
/// `-selectThisStudy:` - may do that. A selection the application makes on its
/// own may not: a viewer's series list selects the viewer's study each time it
/// is built, and the viewer of a study the window does not show (opened by a
/// plugin, by XML-RPC, from a shared database the window does not show) closed
/// itself and every other viewer when a viewer closed, images arrived or a
/// series changed.
public enum BrowserStudySelection {

    public enum Decision: Equatable, Sendable {
        /// The study is in the database shown: select its row.
        case select
        /// Show the study's database, then select its row.
        case switchDatabase
        /// The study belongs to no store any more.
        case refuseOutsideAnyDatabase
        /// The study is in another store and no database is known for it.
        case refuseUnknownDatabase
        /// The study is in another database, and the selection was not asked
        /// for: the window keeps the database it shows.
        case refuseNotShown
    }

    /// - Parameters:
    ///   - requested: somebody asked for the selection, which may then show
    ///     the study's database.
    ///   - studyStore: the persistent store coordinator of the study's context.
    ///   - shownStore: the coordinator of the context of the database shown.
    ///   - studyDatabase: the database of the study's context; asked only when
    ///     the stores differ.
    ///   - shownDatabase: the database the window shows.
    public static func decision(requested: Bool, studyStore: AnyObject?, shownStore: AnyObject?,
                                studyDatabase: () -> AnyObject?, shownDatabase: AnyObject?) -> Decision {
        guard let studyStore else { return .refuseOutsideAnyDatabase }
        var known: AnyObject?
        if showsDatabase(store: studyStore, database: { known = studyDatabase(); return known },
                         shownStore: shownStore, shownDatabase: shownDatabase) {
            return .select
        }
        guard known != nil else { return .refuseUnknownDatabase }
        return requested ? .switchDatabase : .refuseNotShown
    }

    /// Whether the entire database is listed to find a study of it that the
    /// list does not show: an album, a search, a time interval or a modality
    /// may be hiding it.
    ///
    /// The modality counts only for a selection somebody asked for. A viewer's
    /// series list selects the viewer's study each time it is built, and an MR
    /// viewer that opened or changed would take off the CT the user chose.
    public static func listsEntireDatabase(requested: Bool, album: Bool, search: Bool, timeInterval: Bool, modality: Bool) -> Bool {
        album || search || timeInterval || (modality && requested)
    }

    /// The row, among those listed, of the study `uid` of `patient`; nil when it
    /// is not listed.
    ///
    /// The UID alone does not tell a study: a node that corrected its patient
    /// keeps its UIDs, and the copy received before is listed under the former
    /// patient. Asking for the study of the node selected that copy, and a
    /// double click then opened the images of the other patient.
    ///
    /// `isStudy` answers for a row the database tells from the study asked for,
    /// or knows to be it: two local studies of one UID may share the name, or
    /// the Patient ID, which between a node and the database is no difference.
    /// It is nil for a row that only its patient tells, as with one of a node.
    public static func row<Row>(ofStudy uid: String?, patient: StudyPatientIdentity, in rows: [Row], isStudy: (Row) -> Bool? = { _ in nil },
                                studyUID: (Row) -> String?, patientOf: (Row) -> StudyPatientIdentity) -> Int? {
        guard let uid else { return nil }
        let candidates = rows.indices.filter { studyUID(rows[$0]) == uid }.map { (row: $0, isStudy: isStudy(rows[$0])) }
        if let own = candidates.first(where: { $0.isStudy == true }) { return own.row }
        return patient.choose(among: candidates.filter { $0.isStudy == nil }) { patientOf(rows[$0.row]) }?.row
    }

    /// Whether the window shows the database whose context reads `store`;
    /// what decides if a study is selected without a switch, and if an image
    /// written for a database goes to the one shown.
    /// - Parameters:
    ///   - store: the persistent store coordinator of the context.
    ///   - database: the database of the context; asked only when the stores
    ///     differ.
    ///   - shownStore: the coordinator of the context of the database shown.
    ///   - shownDatabase: the database the window shows.
    public static func showsDatabase(store: AnyObject?, database: () -> AnyObject?,
                                     shownStore: AnyObject?, shownDatabase: AnyObject?) -> Bool {
        // A private-queue copy of the database shown reads the same store.
        if let store, store === shownStore { return true }
        // A shared database replaces its store at each update and stays the
        // database shown.
        guard let database = database() else { return false }
        return database === shownDatabase
    }
}
