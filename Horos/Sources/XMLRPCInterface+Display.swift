/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXDatabase
import IsiXDICOMNetwork
import IsiXPreferences

/// The methods that find studies and series in the database, bring a study
/// from the PACS On-Demand nodes when it is not there, and have it opened or
/// selected: DisplayStudy, DisplaySeries, FindObject (DBWindowFind) and
/// SelectAlbum. What happens on the main thread is XMLRPCInterface+Opening.swift.
extension XMLRPCInterface {

    // MARK: The request's database

    /// Runs `body` with the database a request reads and writes: off the main
    /// thread a private-queue database, on its queue; on the main thread, the
    /// UI's. What `body` throws is the call's error, and the call then
    /// answers nil: XMLRPCMethodTable calls the `…:error:` entry points by
    /// their selectors, and the connection answers the error.
    private func onRequestDatabase(_ error: NSErrorPointer,
                                   _ body: (DicomDatabase) throws -> NSDictionary?) -> NSDictionary? {
        guard let database = Thread.isMainThread ? self.database : privateQueueDatabase(self.database) else {
            error?.pointee = nil
            return nil
        }
        var result: NSDictionary?
        var failure: Error?
        database.performBlockAndWait {
            do {
                result = try body(database)
            } catch let thrown {
                failure = thrown
            }
        }
        error?.pointee = failure as NSError?
        return result
    }

    /// The objects of `entity` in `database` that match `predicate`; a failed
    /// fetch is thrown.
    private func objects(_ entity: String, _ predicate: NSPredicate, in database: DicomDatabase) throws -> [Any]? {
        var failure: NSError?
        let found = database.objects(forEntity: entity, predicate: predicate, error: &failure, fetchLimit: 0, sortDescriptors: nil)
        if let failure { throw failure }
        return found
    }

    /// The studies of `database` that match `predicate`.
    private func studies(_ predicate: NSPredicate, in database: DicomDatabase) throws -> [Any]? {
        try objects("Study", predicate, in: database)
    }

    /// One look of a wait for a study: what matches, if the last study has a
    /// series of images.
    private func studiesWithImages(_ predicate: NSPredicate, in database: DicomDatabase) throws -> [Any]? {
        let found = try studies(predicate, in: database)
        if ((found as NSArray?)?.lastObject as? DicomStudy)?.imageSeries()?.count ?? 0 == 0 {
            return nil
        }
        return found
    }

    /// The study PACS On-Demand is retrieving, once it has a series of images:
    /// looked for every 0.3 s, importing what has arrived, for up to 20 s.
    private func studiesRetrievedOnDemand(_ predicate: NSPredicate, in database: DicomDatabase) throws -> [Any]? {
        let start = Date.timeIntervalSinceReferenceDate
        var found: [Any]?
        var failure: Error?
        repeat {
            _ = DatabaseIngest.process.importQueueNow(in: database)
            Thread.sleep(forTimeInterval: 0.3)
            // And find the study locally.
            // A failed look is looked at again: the wait keeps only the last
            // look's failure.
            do {
                found = try studiesWithImages(predicate, in: database)
                failure = nil
            } catch {
                found = nil
                failure = error
            }
        } while (found?.count ?? 0) == 0 && Date.timeIntervalSinceReferenceDate - start < 20
        if let failure { throw failure }
        return found
    }

    /// The one wait for a study whose files are still coming in, for the
    /// order to open a study that has not arrived yet and for the `then` of a
    /// Retrieve: a single loop, so both import and look at the same pace and
    /// end the same way (StudyArrivalWait). Before each look, what has
    /// arrived is imported into `database`; the wait ends when `look` answers
    /// something, after `seconds`, or when the thread is cancelled. On the
    /// queue of `database`, and never on the main thread, which it would
    /// freeze.
    func arriving<Found>(within seconds: Int, in database: DicomDatabase, _ look: () throws -> Found?) throws -> Found? {
        try StudyArrivalWait.first(within: TimeInterval(seconds), isCancelled: { Thread.current.isCancelled }) {
            _ = DatabaseIngest.process.importQueueNow(in: database)
            return try look()
        }
    }

    /// A RIS often asks to open a study it has just had the PACS send, before
    /// the files are in: the Listener pane can make the order wait for them,
    /// for up to the seconds set there. Never on the main thread.
    private func studiesArriving(for predicate: NSPredicate, in database: DicomDatabase) throws -> [Any]? {
        let seconds = PreferencesSource.process.preferences[NetworkPreferences.xmlrpcServerWaitForStudy]
        if seconds <= 0 || Thread.isMainThread {
            return nil
        }
        return try arriving(within: seconds, in: database) { try self.studiesWithImages(predicate, in: database) }
    }

    /// Asks the PACS On-Demand nodes (DICOMweb ones included) for the studies
    /// that match `keys`, and retrieves those found on an Activity thread.
    /// Answers the nodes' descriptions and whether a retrieve started.
    private func retrieveOnDemand(_ keys: [String: Any]) -> (nodes: [String], retrieving: Bool) {
        let servers = RISRequestServers.pacsOnDemandServers()
        let nodes = servers.map { String(describing: ($0["Description"] ?? NSNull()) as AnyObject) }
        let studies = QueryController.queryStudies(forFilters: keys, servers: servers, showErrors: false) ?? NSMutableArray()
        guard studies.count > 0 else { return (nodes, false) }
        let order = RetrieveOrder(interface: self, value: studies)
        startRetrieveThread(count: studies.count) { order.interface.pacsOnDemandRetrieve(order.value) }
        return (nodes, true)
    }

    /// Whether PACS On-Demand is on for these requests.
    private var retrievesOnDemand: Bool {
        let preferences = PreferencesSource.process.preferences
        return preferences[NetworkPreferences.xmlrpcWithPACSOnDemand] && preferences[NetworkPreferences.searchesComparativeStudiesOnDICOMNodes]
    }

    /// A wait window, for a request made on the main thread.
    private func waitWindow() -> WaitRendering? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            let wait = WaitRendering(NSLocalizedString("Looking for DICOM files...", comment: ""))
            wait?.showWindow(nil)
            return wait
        }
    }

    private func close(_ wait: WaitRendering?) {
        guard let wait else { return }
        MainActor.assumeIsolated { wait.close() }
    }

    /// The answer of a method that found `objects`: their attributes.
    private func elements(_ objects: [Any]) -> NSArray {
        let elements = NSMutableArray()
        for object in objects {
            elements.add(Self.dictionaryForObject(object as! NSManagedObject))
        }
        return elements
    }

    /// Opens what was found: on the main thread now, or, for a study being
    /// retrieved, once a thread has imported what has arrived.
    private func open(_ objects: [Any], downloading: Bool) {
        let objectIDs = (objects as NSArray).value(forKey: "objectID") as? NSArray
        if downloading {
            // The import waits for the database's queue: a thread of its own.
            let order = RetrieveOrder(interface: self, value: objectIDs)
            ActivityThread.startUnlisted(name: "XML-RPC open after a retrieve") { _ in
                order.interface.openWithDelay(objectsWithIDs: order.value)
            }
        } else {
            performSelector(onMainThread: #selector(openObjects(withIDs:)), with: objectIDs, waitUntilDone: false)
        }
    }

    /// Names in the log the identifiers a request is refused for: sent as a
    /// number, say, instead of text. Their values are the patient's, and stay
    /// out of it.
    private static func logUnreadable(_ names: [String], _ method: String) {
        if names.isEmpty { return }
        NSLog("--- XML-RPC %@ refused: %@ must be sent as text", method as NSString, names.joined(separator: ", ") as NSString)
    }

    // MARK: DisplayStudy

    /// Method: DisplayStudy
    ///
    /// Parameters:
    /// PatientID:  0010,0020
    /// StudyInstanceUID: 0020,000d
    /// AccessionNumber: 0008,0050
    /// StudyID:  0020,0010
    ///
    /// Example: {PatientID: "1100697", StudyID: "A10043712203"}
    /// Response: {error: "0", elements: array of elements corresponding to the request}
    @objc(DisplayStudy:error:)
    public func displayStudy(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        onRequestDatabase(error) { database in
            try self.displayStudy(paramDict, in: database)
        }
    }

    private func displayStudy(_ paramDict: NSDictionary?, in database: DicomDatabase) throws -> NSDictionary? {
        let wait = waitWindow()
        defer { close(wait) }

        var result: NSDictionary?
        var failure: Error?
        if let exception = HorosObjCException.caught({
            do {
                result = try self.findStudies(paramDict, in: database)
            } catch {
                failure = error
            }
        }) {
            Self.log(exception, stack: false, "-[XMLRPCInterface _DisplayStudy:inDatabase:error:]")
            result = nil
        }
        if let failure { throw failure }
        return result
    }

    private func findStudies(_ paramDict: NSDictionary?, in database: DicomDatabase) throws -> NSDictionary? {
        let identifiers = RISRequestRules.StudyIdentifiers { Self.parameter(paramDict, $0) }
        guard let predicate = identifiers.predicate else {
            Self.logUnreadable(identifiers.unreadable, "DisplayStudy")
            throw Self.error(withCode: 400) // Bad Request
        }

        // A failed fetch is the call's error once PACS On-Demand has had its
        // chance, as it was; a later look replaces it.
        var failure: Error?
        var found: [Any]?
        do {
            found = try studies(predicate, in: database)
        } catch {
            failure = error
        }
        var downloading = false
        // nil while PACS On-Demand is off for these requests.
        var onDemandNodes: [String]?
        let keys = identifiers.queryKeys

        if (found?.count ?? 0) == 0 && retrievesOnDemand {
            onDemandNodes = []
            if !keys.isEmpty {
                let onDemand = retrieveOnDemand(keys)
                onDemandNodes = onDemand.nodes
                if onDemand.retrieving {
                    do {
                        found = try studiesRetrievedOnDemand(predicate, in: database)
                        failure = nil
                    } catch {
                        found = nil
                        failure = error
                    }
                    downloading = true
                }
            }
        }

        if (found?.count ?? 0) == 0 && failure == nil,
           let arrived = try studiesArriving(for: predicate, in: database), !arrived.isEmpty {
            found = arrived
            downloading = true
        }

        if let failure { throw failure }
        guard let found, !found.isEmpty else {
            RISRequestAlert.report(RISRequestAlert.notInDatabase(filters: RISRequestRules.describe(filters: keys),
                                                                 onDemandNodes: onDemandNodes), code: -1)
            return Self.answer(-1)
        }

        open(found, downloading: downloading)
        return Self.answer(0, elements(found), forKey: "elements")
    }

    // MARK: DisplaySeries

    /// Method: DisplaySeries
    ///
    /// Parameters:
    /// PatientID:  0010,0020
    /// SeriesInstanceUID: 0020,000e
    ///
    /// Example: {PatientID: "1100697", SeriesInstanceUID: "1.3.12.2.1107.5.1.4.54693.30000007120706534864000001110"}
    /// Response: {error: "0", elements: array of elements corresponding to the request}
    @objc(DisplaySeries:error:)
    public func displaySeries(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        onRequestDatabase(error) { database in
            try self.displaySeries(paramDict, in: database)
        }
    }

    private func displaySeries(_ paramDict: NSDictionary?, in database: DicomDatabase) throws -> NSDictionary? {
        let identifiers = RISRequestRules.SeriesIdentifiers { Self.parameter(paramDict, $0) }
        guard let predicate = identifiers.predicate else {
            Self.logUnreadable(identifiers.unreadable, "DisplaySeries")
            throw Self.error(withCode: 400) // Bad Request
        }

        // PACS On-Demand is not supported at the series level.
        let found = try objects("Series", predicate, in: database)

        guard let found, !found.isEmpty else {
            return Self.answer(-1)
        }

        open(found, downloading: false)
        return Self.answer(0, elements(found), forKey: "elements")
    }

    // MARK: FindObject

    /// Method: DBWindowFind (FindObject)
    ///
    /// Parameters:
    /// request: SQL request, see 'Predicate Format String Syntax' from Apple documentation
    /// table: OsiriX entity name: Image, Series, Study
    /// execute: Select, Open, Delete or Nothing - you may skip this entry
    ///
    /// execute is performed at the study level: you cannot delete a single series of a study
    ///
    /// Example: {request: "name == 'OsiriX'", table: "Study", execute: "Select"}
    /// Example: {request: "(name LIKE '*OSIRIX*')", table: "Study", execute: "Open"}
    ///
    /// Response: {error: "0", elements: array of elements corresponding to the request}
    @objc(FindObject:error:)
    public func findObject(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        onRequestDatabase(error) { database in
            try self.findObject(paramDict, in: database)
        }
    }

    private func findObject(_ paramDict: NSDictionary?, in database: DicomDatabase) throws -> NSDictionary? {
        let wait = waitWindow()
        defer { close(wait) }

        var result: NSDictionary?
        var failure: Error?
        // A request that is not a predicate format raises.
        if let exception = HorosObjCException.caught({
            do {
                result = try self.findObjects(paramDict, in: database)
            } catch {
                failure = error
            }
        }) {
            Self.log(exception, stack: false, "-[XMLRPCInterface _FindObject:inDatabase:error:]")
            result = nil
        }
        if let failure { throw failure }
        return result
    }

    private func findObjects(_ paramDict: NSDictionary?, in database: DicomDatabase) throws -> NSDictionary? {
        let request = RISRequestRules.nonEmptyText(Self.parameter(paramDict, "request"))
        let entityName = RISRequestRules.nonEmptyText(Self.parameter(paramDict, "table"))
        let command = RISRequestRules.text(Self.parameter(paramDict, "execute")) as NSString?

        guard let request, let entityName else {
            throw Self.error(withCode: 400) // Bad Request
        }
        let isStudy = (entityName as NSString).isEqual(to: "Study")
        let opens = command?.isEqual(to: "Open") ?? false

        let predicate = NSPredicate(format: request, argumentArray: nil)
        // A failed fetch is the call's error once PACS On-Demand has had its
        // chance, as it was; a later look replaces it.
        var failure: Error?
        var found: [Any]?
        do {
            found = try objects(entityName, predicate, in: database)
        } catch {
            failure = error
        }
        var downloading = false
        // nil while PACS On-Demand is off for these requests.
        var onDemandNodes: [String]?

        if (found?.count ?? 0) == 0 && isStudy && opens && retrievesOnDemand {
            onDemandNodes = []
            let keys = RISRequestRules.equalityKeys(of: predicate)
            if !keys.isEmpty {
                let onDemand = retrieveOnDemand(keys)
                onDemandNodes = onDemand.nodes
                if onDemand.retrieving {
                    do {
                        found = try studiesRetrievedOnDemand(predicate, in: database)
                        failure = nil
                    } catch {
                        found = nil
                        failure = error
                    }
                    downloading = true
                }
            }
        }

        if (found?.count ?? 0) == 0 && failure == nil && isStudy && opens,
           let arrived = try studiesArriving(for: predicate, in: database), !arrived.isEmpty {
            found = arrived
            downloading = true
        }

        if let failure { throw failure }
        guard let found, !found.isEmpty else {
            // Only a request to open is one the user waits on; a search that
            // finds nothing is an answer.
            if opens {
                RISRequestAlert.report(RISRequestAlert.notInDatabase(filters: request, onDemandNodes: onDemandNodes), code: -1)
            }
            return Self.answer(-1)
        }

        if opens {
            open(found, downloading: downloading)
        }
        if command?.isEqual(to: "Select") ?? false {
            performSelector(onMainThread: #selector(selectObjects(withIDs:)), with: (found as NSArray).value(forKey: "objectID"),
                            waitUntilDone: false)
        }

        let answer = elements(found)

        if command?.isEqual(to: "Delete") ?? false {
            guard delete(found, in: database) else { return Self.answer(-1) }
        }

        return Self.answer(0, answer, forKey: "elements")
    }

    /// Deletes the whole study of each object found, except the locked ones, as
    /// the database window does; false when none may go. Nothing brings them
    /// back: whoever sits at this Mac agrees first, whichever way the request
    /// came (the server, a link, a script).
    private func delete(_ found: [Any], in database: DicomDatabase) -> Bool {
        var studies: [DicomStudy] = []
        for object in found {
            if let study = self.study(for: object as? NSManagedObject), !studies.contains(where: { $0 === study }) {
                studies.append(study)
            }
        }
        let foundCount = studies.count
        studies.removeAll { $0.lockedStudy?.boolValue ?? false }
        let count = studies.count, locked = foundCount - count
        if StudyDeletion.locked(locked, of: foundCount) == .all {
            NSLog("XML-RPC FindObject: the %ld studies to delete are locked, and stay", locked)
            return false
        }
        let agreed = count == 0 || onMainRunLoopSync {
            var message = String(format: NSLocalizedString("An XML-RPC request (FindObject with execute = Delete) asks to delete %ld studies from the database. This cannot be undone.", comment: "XML-RPC FindObject: confirmation of a deletion"), count)
            if locked > 0 {
                message += "\n\n" + String(format: NSLocalizedString("Locked studies also found, which will not be deleted: %ld.", comment: "XML-RPC FindObject: added to the confirmation of a deletion"), locked)
            }
            NSApp.activate()
            return HorosAlertPanel.runCritical(title: NSLocalizedString("Delete", comment: ""), message: message,
                                               defaultButton: NSLocalizedString("Cancel", comment: ""),
                                               alternateButton: NSLocalizedString("Delete", comment: ""), otherButton: nil) == HorosAlertPanel.alternateResponse
        }
        guard agreed else {
            NSLog("XML-RPC FindObject: the deletion of %ld studies was declined at this Mac", count)
            return false
        }
        for study in studies {
            database.managedObjectContext.delete(study)
        }
        if database.save() { DatabaseCleanupService.postRefreshNotifications(of: database) }
        return true
    }

    // MARK: Telling why nothing opened

    /// The browser logs the reason it refused, so this speaks only when it had
    /// none to give: every study matched carries no series of images, or none
    /// matched.
    @MainActor func reportStudyNotOpened(_ study: DicomStudy?) {
        if (browser?.lastStudyNotOpenedReason as NSString?)?.length ?? 0 > 0 {
            return
        }
        let reason = study.map { StudyNotOpenedReason.reasonForNoImageSeries($0.studyInstanceUID) }
            ?? StudyNotOpenedReason.reasonForNoStudy()
        NSLog("%@%@", StudyNotOpenedReason.logPrefix() as NSString, reason as NSString)
    }

    // MARK: SelectAlbum

    /// Method: SelectAlbum
    ///
    /// Parameters:
    /// name: name of the album
    ///
    /// Example: {name: "Today"}
    ///
    /// Response: {error: "0"}
    ///
    /// The album is looked for among the rows of the browser's list, which has
    /// a row of its own before the albums; {error: "-1"} when none has the name.
    @objc(SelectAlbum:error:)
    public func selectAlbum(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        Self.answering(error) {
            guard let name = RISRequestRules.nonEmptyText(Self.parameter(paramDict, "name")) else {
                throw Self.error(withCode: 400) // Bad Request
            }
            let selected = onMainRunLoopSync { [processGraph] in
                processGraph.browserWindow?.browser.selectAlbum(withName: name) ?? false
            }
            return Self.answer(selected ? 0 : -1)
        }
    }
}
