//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXContracts

/// The domain of the errors a private-queue read reports before it reads.
let HorosPrivateQueueReadErrorDomain = "HorosPrivateQueueRead"

/// The read context each database keeps, under this key, and the lock that
/// guards creating it.
nonisolated(unsafe) private var privateReadContextKey: UInt8 = 0
private let privateReadContextLock = NSLock()

/// A database's read context and the coordinator it was made for: a database
/// that is rebuilt gets a new coordinator, and then a new read context.
private final class PrivateReadContext: NSObject {
    let context: N2ManagedObjectContext
    let coordinator: NSPersistentStoreCoordinator

    init(context: N2ManagedObjectContext, coordinator: NSPersistentStoreCoordinator) {
        self.context = context
        self.coordinator = coordinator
    }
}

public extension N2ManagedDatabase {

    /// Runs `body` on this database's private-queue read context and waits for
    /// it, returning what it returns.
    ///
    /// Nothing in here goes to the main thread, so any thread may call it, the
    /// main one included, without waiting on the UI. Reads are serialized on the
    /// context's queue. Only values and permanent object IDs may leave `body`:
    /// the context is reset when `body` returns, so each read starts from what
    /// is committed then and nothing stays registered between reads. A Core Data
    /// exception becomes the thrown error, as does a database with no store.
    func performPrivateRead<T>(_ body: @Sendable (NSManagedObjectContext) throws -> T) throws -> T {
        guard let context = self.privateReadContext() else {
            throw NSError(domain: HorosPrivateQueueReadErrorDomain, code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The database has no store to read from."])
        }
        return try Self.perform(body, on: context, resetting: true)
    }

    /// Runs `body` on a new private-queue context of this database, made for
    /// this read alone, and waits for it, returning what it returns.
    ///
    /// For a read that may take long and must not hold up the others: it does
    /// not wait for the shared read context of `performPrivateRead`, nor does
    /// that one wait for it. Otherwise the same: nothing goes to the main
    /// thread, only values and permanent object IDs may leave `body`, and a
    /// Core Data exception becomes the thrown error, as does a database with no
    /// store.
    func performIndependentRead<T>(_ body: @Sendable (NSManagedObjectContext) throws -> T) throws -> T {
        guard self.managedObjectContext?.persistentStoreCoordinator != nil, let context = self.privateQueueContext() else {
            throw NSError(domain: HorosPrivateQueueReadErrorDomain, code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The database has no store to read from."])
        }
        return try Self.perform(body, on: context, resetting: false)
    }

    /// `body` on `context`'s queue, waited for; its Objective-C exception is
    /// the thrown error. `resetting`: the context forgets its objects after.
    private static func perform<T>(_ body: @Sendable (NSManagedObjectContext) throws -> T, on context: NSManagedObjectContext,
                                   resetting: Bool) throws -> T {
        try context.performAndWait {
            defer { if resetting { context.reset() } }
            var value: T?
            var thrown: Error?
            try HorosObjCException.perform {
                do { value = try body(context) } catch { thrown = error }
            }
            if let thrown { throw thrown }
            return value!
        }
    }

    /// `performPrivateRead` for Objective-C: `body` runs on the read context's
    /// queue with that context; only values and object IDs may leave it.
    @objc(performPrivateRead:error:)
    func performPrivateReadObjC(_ body: @Sendable (NSManagedObjectContext) -> Void) throws {
        try performPrivateRead { context in body(context) }
    }

    /// The private-queue context this database reads on, made the first time
    /// and again when its coordinator changes; it goes away with the database.
    private func privateReadContext() -> N2ManagedObjectContext? {
        guard let coordinator = self.managedObjectContext?.persistentStoreCoordinator else { return nil }
        privateReadContextLock.lock()
        defer { privateReadContextLock.unlock() }
        if let cached = objc_getAssociatedObject(self, &privateReadContextKey) as? PrivateReadContext,
           cached.coordinator === coordinator {
            return cached.context
        }
        guard let context = self.privateQueueContext() else { return nil }
        objc_setAssociatedObject(self, &privateReadContextKey, PrivateReadContext(context: context, coordinator: coordinator),
                                 .OBJC_ASSOCIATION_RETAIN)
        return context
    }
}

/// Which studies of the local database are here, as their Study Instance UIDs
/// and object IDs, in the same order. A study without a UID has `NSNull`, as
/// `-[NSArray valueForKey:]` gave the query window before.
@objc(HorosLocalStudyIndex)
public final class HorosLocalStudyIndex: NSObject {
    @objc public let studyInstanceUIDs: [Any]
    @objc public let objectIDs: [NSManagedObjectID]

    init(studyInstanceUIDs: [Any], objectIDs: [NSManagedObjectID]) {
        self.studyInstanceUIDs = studyInstanceUIDs
        self.objectIDs = objectIDs
    }
}

/// What the query window shows of one local study or series: how many of its
/// files are here, and the values of its own State and Comment columns.
@objc(HorosLocalRowState)
public final class HorosLocalRowState: NSObject {
    @objc public let fileCount: Int
    @objc public let stateText: Any?
    @objc public let comment: String?

    init(fileCount: Int, stateText: Any?, comment: String?) {
        self.fileCount = fileCount
        self.stateText = stateText
        self.comment = comment
    }

    /// Two local studies or series with the same UID count together; the
    /// first one read keeps its columns.
    func adding(_ fileCount: Int) -> HorosLocalRowState {
        HorosLocalRowState(fileCount: self.fileCount + fileCount, stateText: stateText, comment: comment)
    }
}

extension StudyPatientIdentity {
    /// The patient of a local study, read in its context.
    init(_ study: DicomStudy) {
        self.init(patientID: study.patientID, name: study.name, databaseKey: study.patientUID)
    }
}

/// One local study of a snapshot: whose it is, and its rows. Two may have the
/// same Study Instance UID, one of each patient.
struct HorosLocalStudyCopy {
    let patient: StudyPatientIdentity
    let study: HorosLocalRowState
    let series: [String: HorosLocalRowState]
}

/// The local side of a list of query results, read once off the main thread.
///
/// Painting the query window used to look each row up in the database on the
/// main thread, several times per row and per repaint, and to count its files
/// by loading every image of the study. A repaint now only looks the row up in
/// here; the window reads a new one after a query and after the database changes.
@objc(HorosLocalQuerySnapshot)
public final class HorosLocalQuerySnapshot: NSObject {
    let studies: [String: HorosLocalRowState]
    let series: [String: HorosLocalRowState]
    /// The studies that `studies` counts together, by UID.
    let copies: [String: [HorosLocalStudyCopy]]

    init(studies: [String: HorosLocalRowState], series: [String: HorosLocalRowState], copies: [String: [HorosLocalStudyCopy]] = [:]) {
        self.studies = studies
        self.series = series
        self.copies = copies
    }

    static func key(_ study: String, _ series: String) -> String { study + "\u{1}" + series }

    /// The local study with this Study Instance UID, nil when it is not here.
    @objc(stateOfStudy:)
    public func state(ofStudy studyInstanceUID: String?) -> HorosLocalRowState? {
        guard let studyInstanceUID else { return nil }
        return studies[studyInstanceUID]
    }

    /// The local series with this Series Instance UID in that study.
    @objc(stateOfStudy:series:)
    public func state(ofStudy studyInstanceUID: String?, series seriesInstanceUID: String?) -> HorosLocalRowState? {
        guard let studyInstanceUID, let seriesInstanceUID else { return nil }
        return series[HorosLocalQuerySnapshot.key(studyInstanceUID, seriesInstanceUID)]
    }

    /// The local study with this UID, without the copies that are of another
    /// patient than `patient`.
    func state(ofStudy studyInstanceUID: String?, for patient: StudyPatientIdentity?) -> HorosLocalRowState? {
        guard let own = copies(ofStudy: studyInstanceUID, for: patient) else { return state(ofStudy: studyInstanceUID) }
        return own.map(\.study).reduce(nil) { $0?.adding($1.fileCount) ?? $1 }
    }

    /// The local series with this Series Instance UID in that study, as above.
    func state(ofStudy studyInstanceUID: String?, series seriesInstanceUID: String?, for patient: StudyPatientIdentity?) -> HorosLocalRowState? {
        guard let own = copies(ofStudy: studyInstanceUID, for: patient) else { return state(ofStudy: studyInstanceUID, series: seriesInstanceUID) }
        guard let seriesInstanceUID else { return nil }
        return own.compactMap { $0.series[seriesInstanceUID] }.reduce(nil) { $0?.adding($1.fileCount) ?? $1 }
    }

    /// The copies that are not of another patient; nil when none is.
    private func copies(ofStudy studyInstanceUID: String?, for patient: StudyPatientIdentity?) -> [HorosLocalStudyCopy]? {
        guard anotherPatient(ofStudy: studyInstanceUID, than: patient) != nil, let studyInstanceUID, let patient else { return nil }
        return copies[studyInstanceUID]?.filter { !patient.isAnother(than: $0.patient) }
    }

    /// The other patient a copy of this study is here under; nil without one.
    func anotherPatient(ofStudy studyInstanceUID: String?, than patient: StudyPatientIdentity?) -> StudyPatientIdentity? {
        guard let studyInstanceUID, let patient else { return nil }
        return copies[studyInstanceUID]?.first { patient.isAnother(than: $0.patient) }?.patient
    }

    /// How many of these studies have at least one file here.
    @objc(countOfStudiesHereAmong:)
    public func countOfStudiesHere(among studyInstanceUIDs: [String]) -> Int {
        studyInstanceUIDs.reduce(0) { $0 + ((studies[$1]?.fileCount ?? 0) > 0 ? 1 : 0) }
    }
}

/// What the query window and the retrieve paths need to know about the local
/// database, read on a private queue. The answers are values and object
/// IDs; a caller that needs an object resolves the ID in its own context.
@objc(HorosLocalQueryReader)
public final class HorosLocalQueryReader: NSObject {

    /// Every committed study: its UID and its object ID, without faulting the
    /// studies themselves.
    @objc(studyIndexOfDatabase:error:)
    public static func studyIndex(of database: N2ManagedDatabase) throws -> HorosLocalStudyIndex {
        return try database.performPrivateRead { context -> HorosLocalStudyIndex in
            let objectID = NSExpressionDescription()
            objectID.name = "objectID"
            objectID.expression = NSExpression.expressionForEvaluatedObject()
            objectID.expressionResultType = .objectIDAttributeType

            let request = NSFetchRequest<NSDictionary>(entityName: "Study")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["studyInstanceUID", objectID]

            var uids: [Any] = []
            var ids: [NSManagedObjectID] = []
            for row in try context.fetch(request) {
                guard let id = row["objectID"] as? NSManagedObjectID else { continue }
                ids.append(id)
                uids.append(row["studyInstanceUID"] ?? NSNull())
            }
            return HorosLocalStudyIndex(studyInstanceUIDs: uids, objectIDs: ids)
        }
    }

    /// The local studies among these Study Instance UIDs, with their series:
    /// files, State and Comment. A study counts the files that came here
    /// (LocalFileCount.received), a series all it has: what is made here has
    /// series of its own, which a node lists only when they went from here.
    /// Only those studies are read, by UID, in batches.
    @objc(snapshotOfStudyInstanceUIDs:inDatabase:error:)
    public static func snapshot(ofStudyInstanceUIDs studyInstanceUIDs: [String],
                                in database: N2ManagedDatabase) throws -> HorosLocalQuerySnapshot {
        let wanted = Array(Set(studyInstanceUIDs.filter { !$0.isEmpty }))
        guard !wanted.isEmpty else { return HorosLocalQuerySnapshot(studies: [:], series: [:]) }
        return try database.performPrivateRead { context -> HorosLocalQuerySnapshot in
            var studies: [String: HorosLocalRowState] = [:]
            var series: [String: HorosLocalRowState] = [:]
            var copies: [String: [HorosLocalStudyCopy]] = [:]
            for start in stride(from: 0, to: wanted.count, by: 500) {
                let request = NSFetchRequest<DicomStudy>(entityName: "Study")
                request.predicate = NSPredicate(format: "studyInstanceUID IN %@", Array(wanted[start..<min(start + 500, wanted.count)]))
                request.relationshipKeyPathsForPrefetching = ["series"]
                let found = try context.fetch(request)
                let madeHere = try filesMadeHere(of: found, in: context)
                for study in found {
                    guard let uid = study.value(forKey: "studyInstanceUID") as? String else { continue }
                    var files = 0
                    var own: [String: HorosLocalRowState] = [:]
                    for case let one as DicomSeries in study.series ?? [] {
                        let count = one.rawNoFiles()?.intValue ?? 0
                        files += count
                        guard let seriesUID = one.value(forKey: "seriesDICOMUID") as? String else { continue }
                        let key = HorosLocalQuerySnapshot.key(uid, seriesUID)
                        let row = HorosLocalRowState(fileCount: count,
                            stateText: one.value(forKey: "stateText"), comment: one.value(forKey: "comment") as? String)
                        series[key] = series[key]?.adding(count) ?? row
                        own[seriesUID] = own[seriesUID]?.adding(count) ?? row
                    }
                    files = LocalFileCount(files: files, madeHere: madeHere[study.objectID] ?? 0).received
                    let row = HorosLocalRowState(fileCount: files,
                        stateText: study.value(forKey: "stateText"), comment: study.value(forKey: "comment") as? String)
                    studies[uid] = studies[uid]?.adding(files) ?? row
                    copies[uid, default: []].append(HorosLocalStudyCopy(patient: StudyPatientIdentity(study), study: row, series: own))
                }
            }
            return HorosLocalQuerySnapshot(studies: studies, series: series, copies: copies)
        }
    }

    /// The local studies among these Study Instance UIDs, each as a value of
    /// the contract: its object ID's URI, its UID, its files that came here,
    /// its State, its Comment and its patient. Only those studies are read, by
    /// UID, in batches.
    static func studySnapshots(ofStudyInstanceUIDs studyInstanceUIDs: Set<String>,
                               in database: N2ManagedDatabase) throws -> [LocalStudySnapshot] {
        let wanted = Array(studyInstanceUIDs.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [] }
        return try database.performPrivateRead { context -> [LocalStudySnapshot] in
            var studies: [LocalStudySnapshot] = []
            for start in stride(from: 0, to: wanted.count, by: 500) {
                let request = NSFetchRequest<DicomStudy>(entityName: "Study")
                request.predicate = NSPredicate(format: "studyInstanceUID IN %@", Array(wanted[start..<min(start + 500, wanted.count)]))
                request.relationshipKeyPathsForPrefetching = ["series"]
                let found = try context.fetch(request)
                let madeHere = try filesMadeHere(of: found, in: context)
                for study in found {
                    guard let uid = study.studyInstanceUID else { continue }
                    studies.append(LocalStudySnapshot(identifier: LocalRecordIdentifier(uri: study.objectID.uriRepresentation()),
                                                      studyInstanceUID: uid,
                                                      fileCount: LocalFileCount(files: study.rawNoFiles()?.intValue ?? 0,
                                                                                madeHere: madeHere[study.objectID] ?? 0).received,
                                                      state: study.stateText?.intValue, comment: study.comment,
                                                      patient: StudyPatientIdentity(study)))
                }
            }
            return studies
        }
    }

    /// How many files of each of these studies were made on this computer, by
    /// the study's object ID: none for a study without any. A multi-frame file
    /// is one, as in `rawNoFiles`. Inside the context's queue.
    fileprivate static func filesMadeHere(of studies: [DicomStudy], in context: NSManagedObjectContext) throws -> [NSManagedObjectID: Int] {
        guard !studies.isEmpty else { return [:] }
        let request = NSFetchRequest<NSDictionary>(entityName: "Image")
        request.predicate = NSPredicate(format: "generatedByOsiriX == YES AND series.study IN %@", studies)
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["series.study", "pathNumber", "pathString"]
        request.returnsDistinctResults = true
        return try context.fetch(request).reduce(into: [:]) { counts, file in
            if let study = file["series.study"] as? NSManagedObjectID { counts[study, default: 0] += 1 }
        }
    }

    /// `localFileCount` of each of these studies, by object ID, with one fetch
    /// for each database they are of. On the queue of their contexts.
    static func localFileCounts(of studies: [DicomStudy]) -> [NSManagedObjectID: LocalFileCount] {
        var counts: [NSManagedObjectID: LocalFileCount] = [:]
        for (_, ofOne) in Dictionary(grouping: studies, by: { $0.managedObjectContext.map(ObjectIdentifier.init) }) {
            let madeHere = ofOne[0].managedObjectContext.flatMap { try? filesMadeHere(of: ofOne, in: $0) } ?? [:]
            for study in ofOne {
                counts[study.objectID] = LocalFileCount(files: study.rawNoFiles()?.intValue ?? 0, madeHere: madeHere[study.objectID] ?? 0)
            }
        }
        return counts
    }

    /// Which of these local studies, copies of one study, is the one of
    /// `patient`; nil when each is of another patient or no longer there.
    static func study(among studyIDs: [NSManagedObjectID], of patient: StudyPatientIdentity, in database: N2ManagedDatabase) throws -> NSManagedObjectID? {
        try database.performPrivateRead { context -> NSManagedObjectID? in
            patient.choose(among: studyIDs.compactMap { try? context.existingObject(with: $0) as? DicomStudy }) { StudyPatientIdentity($0) }?.objectID
        }
    }

    /// The files of a local study that came here, or, when `seriesInstanceUID`
    /// is given, all those of that series: 0 when the study or the series is no
    /// longer there.
    @objc(fileCountOfStudy:seriesInstanceUID:inDatabase:error:)
    public static func fileCount(ofStudy studyID: NSManagedObjectID, seriesInstanceUID: String?,
                                 in database: N2ManagedDatabase) throws -> NSNumber {
        return try database.performPrivateRead { context -> NSNumber in
            fileCount(ofStudy: studyID, seriesInstanceUID: seriesInstanceUID, in: context)
        }
    }

    /// As fileCount(ofStudy:seriesInstanceUID:in:), for the study whose
    /// object ID has this URI: 0 when the URI names no record of the store.
    static func fileCount(ofStudyAt uri: URL, seriesInstanceUID: String?, in database: N2ManagedDatabase) throws -> Int {
        return try database.performPrivateRead { context -> Int in
            guard let studyID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri) else { return 0 }
            return fileCount(ofStudy: studyID, seriesInstanceUID: seriesInstanceUID, in: context).intValue
        }
    }

    /// Inside the context's queue.
    private static func fileCount(ofStudy studyID: NSManagedObjectID, seriesInstanceUID: String?,
                                  in context: NSManagedObjectContext) -> NSNumber {
        guard let study = try? context.existingObject(with: studyID) as? DicomStudy else { return 0 }
        guard let seriesInstanceUID else { return NSNumber(value: study.localFileCount.received) }
        for case let series as DicomSeries in study.series ?? []
        where (series.value(forKey: "seriesDICOMUID") as? String) == seriesInstanceUID {
            return series.rawNoFiles() ?? 0
        }
        return 0
    }

    /// The series of the local studies with this UID, each as a value of the
    /// contract: its UID and the SOP Instance UIDs of its images, without the
    /// empty ones.
    static func seriesSnapshots(ofStudyInstanceUID studyInstanceUID: String,
                                in database: N2ManagedDatabase) throws -> [LocalSeriesSnapshot] {
        return try database.performPrivateRead { context -> [LocalSeriesSnapshot] in
            let request = NSFetchRequest<DicomStudy>(entityName: "Study")
            request.predicate = NSPredicate(format: "studyInstanceUID == %@", studyInstanceUID)
            var found: [LocalSeriesSnapshot] = []
            for study in try context.fetch(request) {
                let patient = StudyPatientIdentity(study)
                for case let series as DicomSeries in study.series ?? [] {
                    let images = (series.value(forKey: "images") as? NSSet)?.value(forKey: "sopInstanceUID") as? NSSet
                    var uids = Set<String>()
                    for case let uid as String in images ?? [] where !uid.isEmpty { uids.insert(uid) }
                    found.append(LocalSeriesSnapshot(studyInstanceUID: studyInstanceUID,
                                                     seriesInstanceUID: series.value(forKey: "seriesDICOMUID") as? String,
                                                     sopInstanceUIDs: uids, patient: patient))
                }
            }
            return found
        }
    }
}

extension DicomStudy {
    /// Its files here, and how many of them were made on this computer; on the
    /// queue of its context. When the second cannot be read, none was.
    var localFileCount: LocalFileCount {
        HorosLocalQueryReader.localFileCounts(of: [self])[objectID] ?? LocalFileCount()
    }
}
