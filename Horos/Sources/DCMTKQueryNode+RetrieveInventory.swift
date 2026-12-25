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

import Cocoa
import IsiXContracts
import IsiXDICOMNetwork
import Synchronization

/// What a retrieve expects of a study or series, what it received, and what
/// is here: the inventory the Query window paints and the retrieve judges
/// completeness by.
extension DCMTKQueryNode {
    /// Painting asked for each row's manifest on every repaint, and a row
    /// without one tried the disk each time, under the lock the retrieve
    /// threads record with.
    private static let missGeneration = Atomic<UInt>(1)

    /// The retrieve inventories of the process. The stores the listener
    /// completes reach those that receive, and every change of a database
    /// has them read what is here again on their next refresh.
    static let retrieveInventories: RetrieveInventoryStore = {
        let store = RetrieveInventoryStore()
        store.observe(.default, storesCompleted: Notification.Name("HorosDICOMStoreCompleted"),
                      storesProgressed: Notification.Name("HorosDICOMStoreProgressed"),
                      versionsKept: Notification.Name("HorosOwnReportVersionKept"),
                      databaseChanges: [.NSManagedObjectContextDidSave, .NSManagedObjectContextObjectsDidChange])
        return store
    }()

    /// The database the retrieve of this node under way fills and is judged by:
    /// the one that was active when it began, whatever database is opened
    /// meanwhile. The active one for a node that is not retrieving into a
    /// database here: its row says what is in the one that is open.
    var retrieveDatabase: DicomDatabase? {
        guard let folder = retrieveDatabaseFolder.current else { return DicomDatabase.activeLocal() }
        return DicomDatabase.existingDatabase(atPath: folder)
    }

    /// What a retrieve finds already here: the series of its database, read on
    /// its private queue from any thread. A node of a query tree is made by nibs
    /// and plugins, which the graph does not reach: it takes the graph of the
    /// single entry, as its imports do.
    private var localSeries: any LocalSeriesReading {
        DatabaseIngest.process.processGraph.localStudyReader(reading: .retrieve { [self] in retrieveDatabase })
    }

    /// The patient this node's answer gives the study, or the study of the
    /// series; nil for a node that does not say.
    var answeredPatient: StudyPatientIdentity? {
        guard let study = self as? DCMTKStudyQueryNode ?? (self as? DCMTKSeriesQueryNode)?.study else { return nil }
        return StudyPatientIdentity(patientID: study.patientIDValue, name: study.nameValue, databaseKey: study.patientUID())
    }

    /// Among local copies of this node's study, the one of its patient; nil
    /// when each is under another. The first one for a node that does not say.
    func ownCopy(among copies: [DicomStudy]) -> DicomStudy? {
        guard let patient = answeredPatient else { return copies.first }
        return patient.choose(among: copies) { StudyPatientIdentity($0) }
    }

    /// The studies retrieved for the patient of an answer that the node sent
    /// under another, whole or in part: it corrected its index and not all it
    /// sends, and asking again brings the same files. Until the app quits, the
    /// copy here then counts as received, as it does for the patient it is of.
    private static let sentAsAnothers = Mutex<Set<[String]>>([])
    /// Those of them whose last retrieve told it, and who waits to open the study has not asked since.
    private static let toldByRetrieve = Mutex<Set<[String]>>([])

    private func sentAsAnothersKey(_ patient: StudyPatientIdentity) -> [String] {
        [inventoryEndpoint(), inventoryStudyUID ?? "", patient.patientID ?? "", patient.name ?? ""]
    }

    /// Whether the node was seen to send this study under another patient than
    /// it answers.
    private var isSentAsAnothers: Bool {
        guard let patient = answeredPatient else { return false }
        let key = sentAsAnothersKey(patient)
        return Self.sentAsAnothers.withLock { $0.contains(key) }
    }

    /// The patient a local copy of this node's study has to be of to count as
    /// received; nil when any does.
    var patientOfCopies: StudyPatientIdentity? { isSentAsAnothers ? nil : answeredPatient }

    /// What is here of this node's study, without a copy under another
    /// patient: that one was received before the study was corrected.
    private var localSeriesOfPatient: PatientSeriesReader {
        let patient = patientOfCopies
        return PatientSeriesReader(reader: localSeries, patient: patient)
    }

    /// Tells that what the node sent of this study is under another patient,
    /// and whose, when it was seen to send it so; answers whether it told. The
    /// study asked for is then not here to be opened, and another patient's is
    /// not opened in its place. `copies` are the patients of its local copies:
    /// with one that is not another's, only a part came so.
    ///
    /// A retrieve says so as it ends (`endingRetrieve`). What waits to open the
    /// study then finds it told, and does not tell it twice.
    @discardableResult
    func tellStudySentAsAnothers(copies: [StudyPatientIdentity], endingRetrieve: Bool = false) -> Bool {
        guard isSentAsAnothers, let patient = answeredPatient, let other = copies.first(where: { patient.isAnother(than: $0) }) else { return false }
        let key = sentAsAnothersKey(patient)
        let told = Self.toldByRetrieve.withLock { told in
            if endingRetrieve {
                told.insert(key)
                return false
            }
            return told.remove(key) != nil
        }
        if told { return true }
        func text(_ patient: StudyPatientIdentity) -> String {
            String(format: "%@ (%@)", (patient.name ?? "").replacingOccurrences(of: "^", with: " "), patient.patientID ?? "")
        }
        let partly = copies.contains { !patient.isAnother(than: $0) }
        let message = partly
            ? NSLocalizedString("The server lists this study under %1$@, but sent part of it under another patient: %2$@. That part is in the database under that patient.",
                                comment: "notice of a retrieve; each patient's name and ID")
            : NSLocalizedString("The server lists this study under %1$@, but sent it under another patient: %2$@. It is in the database under that patient, and is not opened by itself.",
                                comment: "notice of a retrieve; each patient's name and ID")
        Self.postNotice(NSLocalizedString("DICOM Query & Retrieve", comment: ""), String(format: message, text(patient), text(other)))
        return true
    }

    /// Forgets that a retrieve told it: another one begins, or the person asks
    /// for the study again, and is told again.
    func forgetStudySentAsAnothersTold() {
        guard let patient = answeredPatient else { return }
        let key = sentAsAnothersKey(patient)
        Self.toldByRetrieve.withLock { _ = $0.remove(key) }
    }

    /// Called when instances this retrieve received did not reach the index:
    /// notes a study some of which they are, here under another patient, and
    /// answers the patients of its series, that one first.
    func noteStudySentAsAnothers() -> [StudyPatientIdentity] {
        guard let patient = answeredPatient, let studyUID = inventoryStudyUID, let inventory = currentRetrieveInventory(),
              let series = try? localSeries.series(ofStudyInstanceUID: studyUID) else { return [] }
        let sent = series.filter { patient.isAnother(than: $0.patient) && inventory.awaitsImport(ofAnyOf: $0.sopInstanceUIDs) }
        guard !sent.isEmpty else { return [] }
        NSLog("---- the node sent the study %@, or part of it, under another patient than it answered", studyUID)
        let key = sentAsAnothersKey(patient)
        Self.sentAsAnothers.withLock { _ = $0.insert(key) }
        inventory.invalidateImportRefresh()
        return (sent + series).compactMap(\.patient)
    }

    /// The inventory this retrieve began, without loading one.
    @objc func currentRetrieveInventory() -> RetrieveInventory? {
        retrieveInventoryStorage.current
    }

    func replaceRetrieveInventory(_ inventory: RetrieveInventory?) {
        retrieveInventoryStorage.modify { $0 = inventory }
    }

    func recordWADOManifest(_ manifest: RetrieveManifest) {
        guard let inventory = currentRetrieveInventory() else { return }
        for uid in manifest.receivedObjectUIDs { inventory.record(uid: uid, status: 0) }
        for uid in manifest.duplicateObjectUIDs where manifest.receivedObjectUIDs.contains(uid) { inventory.record(uid: uid, status: 0) }
        for uid in manifest.rejectedObjectUIDs { inventory.recordHTTPRejectedUID(uid) }
        for uid in manifest.untrustedObjectUIDs {
            inventory.recordTLSUntrustedUID(uid, reason: manifest.reason(forObjectUID: uid) ?? "certificate not trusted")
        }
    }

    var inventoryStudyUID: String? {
        if self is DCMTKStudyQueryNode { return uidValue }
        if let series = self as? DCMTKSeriesQueryNode { return series.studyInstanceUID() }
        return nil
    }

    var inventorySeriesUID: String { self is DCMTKSeriesQueryNode ? (uidValue ?? "") : "" }

    @objc func inventoryEndpoint() -> String {
        if DICOMwebSources.isDICOMwebServer(extraParameters()) { return DICOMwebSources.inventoryEndpoint(forServer: extraParameters()) }
        return "\(calledAETitle ?? "(null)")@\((_hostname ?? "(null)").lowercased()):\(_port)"
    }

    @objc var retrieveInventory: RetrieveInventory? {
        if let inventory = currentRetrieveInventory() { return inventory }
        guard let study = inventoryStudyUID, !study.isEmpty else { return nil }
        guard let loaded = Self.retrieveInventories.load(study: study, series: inventorySeriesUID, endpoint: inventoryEndpoint(),
                                                         database: retrieveDatabase?.dataBaseDirPath ?? "") else { return nil }
        // Another thread may have loaded or begun one while this one read the disk.
        return retrieveInventoryStorage.modify { current in
            if current == nil { current = loaded }
            return current
        }
    }

    @objc class func forgetMissingRetrieveInventories() {
        missGeneration.wrappingAdd(1, ordering: .relaxed)
    }

    /// The retrieve inventory for painting: a manifest that was not there is
    /// not looked for again until +forgetMissingRetrieveInventories.
    @objc func retrieveInventoryForDisplay() -> RetrieveInventory? {
        let generation = Self.missGeneration.load(ordering: .relaxed)
        if let inventory = currentRetrieveInventory() { return inventory }
        if retrieveInventoryMissGeneration == generation { return nil }
        let inventory = retrieveInventory
        if inventory == nil { retrieveInventoryMissGeneration = generation }
        return inventory
    }

    /// Reconciles the inventory with what the database of the retrieve holds
    /// now; answers whether anything changed. Nothing does once it is closed.
    @objc @discardableResult
    func refreshRetrieveInventory() -> Bool {
        guard retrieveDatabase != nil, let inventory = retrieveInventory, inventory.beginImportRefresh() else { return false }
        do {
            return try inventory.refreshImported(from: localSeriesOfPatient)
        } catch {
            NSLog("---- retrieve inventory: the local instances of %@ could not be read: %@", inventoryStudyUID ?? "(null)",
                  LogText.error(error))
            inventory.invalidateImportRefresh()
            return false
        }
    }

    /// Whether the last retrieve of this study or series leaves nothing to ask
    /// for: what it listed is still here, and the node reports the same count.
    /// What was made here and sent to the node is then in its listing too.
    func lastRetrieveStands(reported: Int) -> Bool {
        guard let inventory = retrieveInventory else { return false }
        // Read again also when nothing changed here: a row of the same study
        // under another patient shares the inventory.
        inventory.invalidateImportRefresh()
        refreshRetrieveInventory()
        if inventory.standsByPeerCounters(reported: reported) { return true }
        // A DICOMweb node lists everything it has: what it counts besides, its listing left out.
        let listingShort = DICOMwebSources.isDICOMwebServer(extraParameters()) && inventory.unlistedCount > 0
        return inventory.matchesReportedCount(reported) && inventory.isSatisfied && !listingShort
    }

    /// Whether `inventory`, this node's, leaves nothing to ask for: what is
    /// missing is what the node cannot send, or of series its rules left out
    /// and leave out still. The study is not complete for that, and the window
    /// goes on saying so; a rule removed since has its series asked for.
    func leavesNothingToAsk(_ inventory: RetrieveInventory) -> Bool {
        let excluded = inventory.excludedSeries
        guard !excluded.isEmpty else { return inventory.isSatisfied }
        return inventory.isSatisfied(leavingOut: RetrievePlan.stillExcluded(excluded, rules: seriesExclusionRules))
    }

    /// The rules by which a retrieve of a study from this node leaves series
    /// out: a DICOMweb node's as Locations has them now, a WADO-URI node's as
    /// the query found them, as the retrieve reads each. C-MOVE and C-GET have none.
    private var seriesExclusionRules: [String] {
        let parameters = extraParameters() ?? [:]
        if DICOMwebSources.isDICOMwebServer(parameters) { return DICOMwebSources.node(forServer: parameters)?.excludedSeries ?? [] }
        guard Int(Self.int32(parameters["retrieveMode"])) == DICOMRetrieveMode.wado.rawValue else { return [] }
        return RetrievePlan.exclusionRules(forStoredValue: parameters[RetrievePlan.wadoExclusionKey])
    }

    /// The SOP Instance UIDs of a study already in the database of the retrieve,
    /// not under another patient, read on a private queue from any thread. A read that fails is logged and
    /// gives nothing, so the retrieve asks for every instance.
    func localSOPInstanceUIDs(ofStudy studyInstanceUID: String?, series seriesInstanceUID: String?) -> [String] {
        guard let studyInstanceUID, !studyInstanceUID.isEmpty, retrieveDatabase != nil else { return [] }
        do {
            return try localSeriesOfPatient.sopInstanceUIDs(ofStudyInstanceUID: studyInstanceUID, seriesInstanceUID: seriesInstanceUID)
        } catch {
            let failure = error as NSError
            if dontCatchExceptions, failure.domain == HorosObjCExceptionErrorDomain,
               let exception = failure.userInfo[HorosObjCExceptionKey] as? NSException { exception.raise() }
            NSLog("---- the local instances of %@ could not be read: %@", studyInstanceUID, LogText.error(failure))
            return []
        }
    }

    private static let refreshQueue = DispatchQueue(label: "Horos.retrieveInventoryRefresh")

    /// The query window reads completeness on every repaint. On the main
    /// context the fetch waits for each importer commit, so the window shows
    /// the last reconciled set and the fetch runs here, one node at a time.
    @objc func refreshRetrieveInventoryWithoutWaiting() {
        if !Thread.isMainThread {
            refreshRetrieveInventory()
            return
        }
        if retrieveInventory == nil { return }
        let queued = retrieveInventoryRefreshLock.withLock {
            defer { retrieveInventoryRefreshQueued = true }
            return retrieveInventoryRefreshQueued
        }
        if queued { return }
        Self.refreshQueue.async { [self] in
            autoreleasepool {
                retrieveInventoryRefreshLock.withLock { retrieveInventoryRefreshQueued = false }
                if refreshRetrieveInventory() {
                    tellCountHere()
                    DispatchQueue.main.async { [self] in
                        NotificationCenter.default.post(name: NSNotification.Name(Self.retrieveInventoryDidRefreshNotification), object: self)
                    }
                }
            }
        }
    }

    /// Tells the viewers how many instances of what this node names are in the
    /// index, and of how many when the node listed them.
    func tellCountHere() {
        guard let study = inventoryStudyUID, let inventory = currentRetrieveInventory() else { return }
        let confirmed = inventory.inventoryConfirmed, viewing = RetrieveViewing.shared
        if confirmed { viewing.expectedCount(studyUID: study, seriesUID: inventorySeriesUID, expected: inventory.scopeExpectedCount) }
        viewing.importedCountChanged(studyUID: study, seriesUID: inventorySeriesUID,
                                     localCount: confirmed ? inventory.scopeImportedCount : inventory.localUniqueCount)
    }

    /// Lists what a DIMSE retrieve of this node expects, as the inventory it
    /// is then judged by.
    func beginRetrieveInventory(forCGET cget: Bool) {
        guard let study = inventoryStudyUID, !study.isEmpty else { return }
        let collector = sibling(DCMTKStudyQueryNode.self, from: QueryIdentifiers.node(study: study))
        collector.setShowErrorMessage(false)
        collector.listsForRetrieve = true
        var confirmed: Bool
        // How the listing ended when it named nothing: refused by the node,
        // as one that answers the STUDY level alone refuses it, or failed.
        let refused: Bool, failedOtherwise: Bool
        let refusalStatus: UInt16?
        if !inventorySeriesUID.isEmpty {
            collector.query(withValues: nil, identifier: QueryIdentifiers.instanceListing(series: inventorySeriesUID, study: study,
                                                                                          instanceNumbers: false))
            confirmed = collector.lastQuerySucceeded
            refused = !confirmed && collector.lastQueryNotImplemented
            failedOtherwise = !confirmed && !refused
            refusalStatus = collector.lastQueryStatus
        } else {
            _ = collector.queryImagesHierarchically(forStudy: study)
            confirmed = collector.imageInventoryConfirmed
            refused = collector.listingNotImplemented
            failedOtherwise = collector.listingFailedOtherwise
            refusalStatus = collector.listingRefusalStatus
        }
        // A C-GET receives only the storage classes it offers: an instance of
        // any other, such as a Siemens CT MR Volume, cannot arrive, and is an
        // expected absence from the start.
        let offered = cget ? Self.storageClassesOfferedByCGET : nil
        var instances: [RetrieveListedInstance] = []
        for object in collector.children() ?? [] {
            guard let image = object as? DCMTKImageQueryNode, let uid = image.uid(), !uid.isEmpty,
                  let series = image.seriesInstanceUID(), !series.isEmpty else {
                confirmed = false
                continue
            }
            var instance = RetrieveListedInstance(sopInstanceUID: uid, seriesInstanceUID: series)
            if let sopClass = image.sopClassUID(), !sopClass.isEmpty {
                instance.sopClassUID = sopClass
                if let offered, !offered.contains(sopClass) { instance.offered = false }
            }
            instances.append(instance)
        }
        // A walk that ended without an error is the inventory, even when its
        // UIDs do not add up to the count the peer gives: some peers count an
        // instance in a series whose IMAGE level lists none, and the count alone kept the
        // inventory unconfirmed and the study retrieved again on every cycle.
        // The counts go beside it, per series.
        let seriesCounts: [String: NSNumber] = !inventorySeriesUID.isEmpty
            ? (numberImagesValue.map { [inventorySeriesUID: $0] } ?? [:])
            : collector.seriesInstanceCounts as? [String: NSNumber] ?? [:]
        // A listing the node refused, or answered without naming an instance,
        // leaves the inventory unconfirmed and says why: the retrieve is then
        // judged by the node's own counters once it has ended. One that
        // failed says nothing of the node, and keeps the retrieve reported.
        let listing = RetrieveListing.beforeTransfer(listed: instances.count, confirmed: confirmed, refused: refused,
                                                     failedOtherwise: failedOtherwise, cancelled: Thread.current.isCancelled)
        if listing != .confirmed {
            NSLog("---- retrieve listing of %@: %@, %ld instances named%@", inventoryStudyUID ?? "(null)", listing.rawValue, instances.count,
                  listing == .notImplemented ? refusalStatus.map { " (C-FIND status \(RetrieveListing.text(ofStatus: Int($0))))" } ?? "" : "")
        }
        replaceRetrieveInventory(Self.retrieveInventories.begin(study: study, series: inventorySeriesUID, endpoint: inventoryEndpoint(),
                                                                database: retrieveDatabase?.dataBaseDirPath ?? "",
                                                                instances: instances, confirmed: confirmed && !Thread.current.isCancelled,
                                                                reported: numberImagesValue?.intValue ?? 0, seriesReported: seriesCounts.mapValues { $0.intValue },
                                                                listing: listing, listingStatus: refusalStatus))
        seriesNumbersStorage = NSMutableDictionary(dictionary: collector.seriesNumbers)
        seriesDescriptionsStorage = NSMutableDictionary(dictionary: collector.seriesDescriptions)
        // A forced retrieve asks again for what the peer said it cannot send.
        if noSmartMode { currentRetrieveInventory()?.forgetPeerFailures() }
        refreshRetrieveInventory()
    }

    /// Why the retrieve that has just ended did not arrive whole, for the
    /// notification of one nobody asked for by hand: what failed in it
    /// (`quietFailure`), and how the study stands when its listing is known.
    var incompleteRetrieveReason: String {
        if let error = reportedDICOMwebError { return error.localizedDescription }
        let failure = quietFailure?.current, inventory = currentRetrieveInventory()
        let standing = failure == nil || inventory?.inventoryConfirmed == true
            ? inventory?.summary(localized: { NSLocalizedString($0, comment: "how a retrieve stands, in the notice of an incomplete retrieve") })
            : nil
        return [failure, standing].compactMap { $0 }.joined(separator: "\n")
    }

    /// Says in the activity window and the notices that a retrieve was
    /// cancelled, with what had arrived.
    func reportRetrieveCancellation(_ operation: String, confirmed: Bool) {
        let expected = operation == "WADO" ? max(countOfSuboperations, numberImagesValue?.uintValue ?? 0) : countOfSuboperations
        // The activity and the notice in the user's language; the log in English.
        let summary = RetrieveCompletion.localizedCancellationSummary(operation: operation, received: countOfSuccessfulSuboperations,
                                                                      expected: expected, confirmed: confirmed)
        let logged = RetrieveCompletion.cancellationSummary(operation: operation, received: countOfSuccessfulSuboperations,
                                                            expected: expected, confirmed: confirmed)
        Thread.current.status = summary
        NSLog("---- %@", logged)
        if showErrorMessageValue { Self.postNotice(NSLocalizedString("Retrieve Cancelled", comment: ""), summary) }
    }
}
