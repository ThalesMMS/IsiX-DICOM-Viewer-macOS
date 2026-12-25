/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXDatabase
import IsiXPreferences

/// A search across the local databases the user has chosen, as the study list
/// and the web portal run it: the sources that may be asked, the studies of the
/// other databases that match the list's predicate, the names the list's
/// description gives the databases asked, and a study's name with the database
/// it comes from.
///
/// The catalogue, the opt-in flags and the identity rule are FederatedSearch's;
/// this type opens the other `DicomDatabase`s, and reads the preferences and
/// the default database of the source it is given. It holds no database and
/// may be made and used on any thread: off the main thread, the studies come
/// from a database private to that thread (a web connection's own one when
/// the portal asks).
struct FederatedStudySearch: Sendable {
    private let preferences: any PreferenceStore
    private let processGraph: ProcessGraph

    init(source: PreferencesSource) {
        self.preferences = source.preferences
        self.processGraph = source.processGraph
    }

    /// The extra local databases of the Sources list, as stored.
    private var localDatabasePaths: [[String: Any]]? {
        preferences.object(forKey: DatabasePreferences.localDatabaseSources.name) as? [[String: Any]]
    }

    /// Whether the default database is asked; it is until the user says no.
    private var includesDefaultDatabase: Bool {
        NetworkPreferences.isOn(NetworkPreferences.federatedSearchIncludesDefaultDatabase, in: preferences, whenAbsent: true)
    }

    /// The sources the user can opt into: the default database first, then
    /// the extra local databases, each with its path, name, choice and
    /// whether it is the default one.
    ///
    /// One that leads to a Horos database not adopted, as a link under another
    /// name does, is not included, and says so under `leftOutKey`: opening it
    /// converts its index, which only the person agrees to, by choosing it in
    /// the Sources list. A search asks nothing.
    func sources() -> [[String: Any]] {
        let defaultDatabase = processGraph.defaultDatabase
        return FederatedSearch.sources(fromLocalDatabasePaths: localDatabasePaths, defaultPath: defaultDatabase?.baseDirPath,
                                       defaultName: defaultDatabase?.name, defaultIncluded: includesDefaultDatabase).map { source in
            guard Self.isOn("included", in: source), !Self.isOn("isDefault", in: source),
                  DatabaseLocation.horosDataDirectory(openedAtPath: source["path"] as? String) != nil else { return source }
            return source.merging(["included": false, Self.leftOutKey: true]) { $1 }
        }
    }

    /// Of a source the user chose that a search does not open.
    private static let leftOutKey = "leftOut"

    private static func isOn(_ key: String, in source: [String: Any]) -> Bool {
        (source[key] as? NSNumber)?.boolValue ?? false
    }

    /// The paths of the sources a search may open, in their order.
    func includedPaths() -> [String] {
        sources().compactMap { Self.isOn("included", in: $0) ? $0["path"] as? String : nil }
    }

    /// The names of the sources asked besides the database at `shownPath`, in
    /// the order of the sources; those without a name are left out.
    func includedSourceNames(besides shownPath: String?) -> [String] {
        names(ofSourcesWith: "included", besides: shownPath)
    }

    /// The names of the sources the user chose that are not asked, because
    /// opening them would convert a Horos database.
    func leftOutSourceNames(besides shownPath: String?) -> [String] {
        names(ofSourcesWith: Self.leftOutKey, besides: shownPath)
    }

    private func names(ofSourcesWith key: String, besides shownPath: String?) -> [String] {
        sources().compactMap { source in
            guard Self.isOn(key, in: source),
                  FederatedSearch.pathsEqual(source["path"] as? String, shownPath) == false,
                  let name = source["name"] as? String, (name as NSString).length > 0 else { return nil }
            return name
        }
    }

    /// The studies of the sources asked, except the database at `excludedPath`,
    /// that match `predicate` and that `user` (a web portal user) may see:
    /// those its smart-album filter accepts, and those assigned to it. One
    /// patient's study is listed once per database; a source that cannot be
    /// opened or read is logged and skipped.
    func studies(matching predicate: NSPredicate, excludingDatabasePath excludedPath: String?, user: WebPortalUser?) -> [DicomStudy] {
        found(matching: predicate, excludingDatabasePath: excludedPath, user: user).studies
    }

    /// The same studies, with the databases they were read from, in the order
    /// of the sources; a database that gave none is left out. A database made
    /// for a path belongs to who asked for it: the registry of the databases
    /// by path does not retain it, and it takes its context with it when it
    /// goes. A study read from it is then left without a context: it has no
    /// database to name and its attributes cannot be read. Who keeps the
    /// studies keeps these databases for as long.
    func found(matching predicate: NSPredicate, excludingDatabasePath excludedPath: String?,
               user: WebPortalUser?) -> (studies: [DicomStudy], origins: [DicomDatabase]) {
        let listed = sources()
        for source in listed where Self.isOn(Self.leftOutKey, in: source) {
            NSLog("---- federated search: %@ is left out, as opening that Horos database would convert its index", source["path"] as? String ?? "")
        }
        var permission: NSPredicate?
        if let user, FederatedSearch.isUnrestrictedPermission(user.studyPredicate) == false {
            permission = DicomDatabase.predicate(forSmartAlbumFilter: user.studyPredicate)
        }

        var hits: [DicomStudy] = []
        var origins: [DicomDatabase] = []
        // Keys compared code unit by code unit, as the set of strings did.
        var seen = Set<NSString>()
        for sourcePath in listed.compactMap({ Self.isOn("included", in: $0) ? $0["path"] as? String : nil }) where FederatedSearch.pathsEqual(sourcePath, excludedPath) == false && !DatabaseHold.isInUseElsewhere(sourcePath) {
            if let raised = HorosObjCException.caught({
                guard let database = DicomDatabase(atPath: sourcePath) else { return }
                // A database this search is the first to open has no name
                // yet, and would name itself by its whole path in the rows:
                // it takes the name the Sources list shows it under.
                if Thread.isMainThread, database.assignedName == nil, let name = FederatedSearch.name(ofSourceAtPath: sourcePath, in: listed) {
                    database.name = name
                }
                // On a web connection's thread, its database of that path,
                // inside its queue; the studies go back to the connection.
                let reading: DicomDatabase? = Thread.isMainThread ? database
                    : (WebPortalConnection.threadFederatedDatabase(atPath: sourcePath)
                       ?? database.privateQueueIndependentDatabase() as? DicomDatabase)
                let hitsBefore = hits.count
                for case let study as DicomStudy in reading?.objects(forEntity: reading?.studyEntity(), predicate: predicate) ?? [] {
                    if let permission, permission.evaluate(with: study) == false, Self.isAssigned(study, to: user) == false {
                        continue
                    }
                    let key = FederatedSearch.identityKey(patientUID: study.patientUID, studyUID: study.studyInstanceUID,
                                                          originPath: database.baseDirPath) as NSString
                    if seen.insert(key).inserted {
                        hits.append(study)
                    }
                }
                // The database whose context the studies are of.
                if hits.count > hitsBefore, let reading {
                    origins.append(reading)
                }
            }) {
                BrowserObjC.log(raised, stack: false, "+[BrowserController federatedStudiesMatchingPredicate:excludingDatabasePath:applyingUser:]")
            }
        }
        return (hits, origins)
    }

    /// Whether `study` is one of the studies assigned to `user`: the same
    /// study of a patient whose identifier starts with the assigned one's.
    private static func isAssigned(_ study: DicomStudy, to user: WebPortalUser?) -> Bool {
        for case let assigned as WebPortalStudy in user?.studies ?? [] {
            if BrowserObjC.literallyEqual(assigned.studyInstanceUID, study.studyInstanceUID),
               let patientUID = study.patientUID, let assignedPatientUID = assigned.patientUID,
               (patientUID as NSString).range(of: assignedPatientUID, options: [.caseInsensitive, .diacriticInsensitive]).location == 0 {
                return true
            }
        }
        return false
    }

    /// A study's name as a federated list shows it: with the name of the
    /// database it comes from, when that is not `shown`, the database the
    /// list shows. Any other row keeps its name.
    @MainActor static func listName(_ name: Any?, of item: Any?, shown: DicomDatabase?) -> Any? {
        guard let shown, let origin = Self.origin(of: item, besides: shown) else { return name }
        return FederatedSearch.displayName(name as? String, origin: FederatedSearch.displayOrigin(name: origin.name, path: origin.baseDirPath),
                                           currentOrigin: shown.name)
    }

    /// The database `item` comes from, when it is a study of a database other
    /// than `shown`, the one the list shows: a row a search across the
    /// databases added, which no fetch on `shown` returns. Nil for any other
    /// row. The same object, then the same path as written, answer before
    /// the two paths are made canonical: the list asks for every row.
    @MainActor static func origin(of item: Any?, besides shown: DicomDatabase?) -> DicomDatabase? {
        guard let object = item as? NSManagedObject, let shown,
              let origin = object.managedObjectContext.flatMap({ DicomDatabase(for: $0) }),
              origin !== shown,
              !BrowserObjC.literallyEqual(origin.baseDirPath, shown.baseDirPath),
              !FederatedSearch.pathsEqual(origin.baseDirPath, shown.baseDirPath) else { return nil }
        return origin
    }

    /// The database a change to `item` is written in: its own when a search
    /// brought the row from another local database, else `shown`. Whether
    /// the row can be edited, and whether the change goes to a server, are
    /// questions for this one, not for the database the window shows.
    @MainActor static func database(of item: Any?, shown: DicomDatabase?) -> DicomDatabase? {
        origin(of: item, besides: shown) ?? shown
    }

    /// The server a change to `item` is also sent to: that of `shown`, when
    /// it is a shared database and the row is its own. A row a search
    /// brought from another local database is written in that database only.
    @MainActor static func server(of item: Any?, shown: DicomDatabase?) -> RemoteDicomDatabase? {
        guard let shown, !shown.isLocal(), origin(of: item, besides: shown) == nil else { return nil }
        return shown as? RemoteDicomDatabase
    }

    /// Saves `shown`, the database the window shows, then the other
    /// databases `rows` are of: what an edit in the list does, whose rows may
    /// be of several databases. Answers those that could not be saved.
    @discardableResult
    @MainActor static func save(_ shown: DicomDatabase?, andOriginsOf rows: [Any]) -> [DicomDatabase] {
        let unsaved = shown.map { $0.save(nil) ? [] : [$0] } ?? []
        return unsaved + saveOrigins(of: rows, besides: shown)
    }

    /// Saves the databases other than `shown` that `rows` are of, those that
    /// hold changes. A row a search brought from another local database is
    /// changed in that database's context. The window saved the database it
    /// shows only, after an edit in the list and before the application
    /// quits: the other one kept the change unsaved until it closed, and a
    /// quit ends the application without closing it, so the change was lost.
    /// Answers those that could not be saved.
    @discardableResult
    @MainActor static func saveOrigins(of rows: [Any], besides shown: DicomDatabase?) -> [DicomDatabase] {
        var unsaved: [DicomDatabase] = []
        for origin in FederatedListOrigins.kept(rows: rows, origin: { Self.origin(of: $0, besides: shown) })
        where origin.managedObjectContext?.hasChanges == true {
            if !origin.save(nil) { unsaved.append(origin) }
        }
        return unsaved
    }

    /// Saves the open local databases other than `shown` that hold changes,
    /// whoever holds them: the patient history lists studies of a database
    /// no row of the list is of, and a viewer that has just closed may have
    /// been the last to hold one. A database saves by itself only when it
    /// closes, and the end of the application closes none.
    @MainActor static func saveOpenDatabases(besides shown: DicomDatabase?) {
        for case let database as DicomDatabase in DicomDatabase.allDatabases() ?? []
        where database !== shown && database.isLocal() && database.managedObjectContext?.hasChanges == true {
            _ = database.save(nil)
        }
    }
}
