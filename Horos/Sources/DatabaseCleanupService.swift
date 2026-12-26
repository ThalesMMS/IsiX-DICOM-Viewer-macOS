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
import IsiXContracts
import IsiXDatabase
import IsiXPreferences
import IsiXStorage
import Synchronization

// MARK: - What the Objective-C did with nil

/// N2LogExceptionWithStackTrace for an exception HorosObjCException caught.
private func logException(_ error: Error, _ function: StaticString) {
    guard let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException else { return }
    function.withUTF8Buffer { buffer in
        buffer.withMemoryRebound(to: CChar.self) { _N2LogExceptionImpl(exception, true, $0.baseAddress) }
    }
}

/// A "%@" argument: nil prints "(null)", as it did in a format.
private func arg(_ value: Any?) -> CVarArg {
    guard let value = value else { return "(null)" as NSString }
    return (value as AnyObject) as! NSObject
}

/// -[NSMutableSet addObject:], which raises on nil.
private func add(_ object: Any?, to set: NSMutableSet) {
    if let object = object { set.add(object) } else { _ = set.perform(#selector(NSMutableSet.add(_:)), with: nil) }
}

/// The objects of a to-many relationship, as a copy: the walks below delete them.
private func members(_ objects: NSSet?) -> [Any] {
    return objects?.allObjects ?? []
}

/// The count of an NSString, 0 for nil.
private func length(_ string: String?) -> Int {
    return (string as NSString?)?.length ?? 0
}

/// -[NSFileManager attributesOfFileSystemForPath:error:] with a NULL error.
private func fileSystemAttributes(_ path: String?) -> [FileAttributeKey: Any]? {
    guard let path = path else { return nil }
    return try? FileManager.default.attributesOfFileSystem(forPath: path)
}

/// The size in bytes under `key`, 0 when there is none.
private func bytes(_ attributes: [FileAttributeKey: Any]?, _ key: FileAttributeKey) -> UInt64 {
    return (attributes?[key] as? NSNumber)?.uint64Value ?? 0
}

/// The volume `path` is on, nil when there is nothing there.
private func volume(of path: String?) -> dev_t? {
    guard let path else { return nil }
    var info = stat()
    return stat((path as NSString).fileSystemRepresentation, &info) == 0 ? info.st_dev : nil
}

/// The bytes that deleting `paths` should return to `volume`: nothing for a
/// file that is gone, is on another volume, or has another hard link, which
/// keeps its blocks. A file system that does not count links may answer 0 for
/// them, and one that does not count blocks gives the size.
private func occupiedBytes(_ paths: NSSet, on volume: dev_t?) -> UInt64 {
    var occupied: UInt64 = 0
    for case let path as NSString in paths {
        var info = stat()
        guard lstat(path.fileSystemRepresentation, &info) == 0, info.st_nlink <= 1, volume == nil || info.st_dev == volume else { continue }
        occupied += UInt64(max(info.st_blocks > 0 ? info.st_blocks * 512 : info.st_size, 0))
    }
    return occupied
}

/// The automatic cleanup of one database, over its Core Data objects: reads the
/// studies into rows for `AutoCleanupPolicy`, deletes what the policy chooses,
/// and shows the warnings. `CleanupScheduler` says when a pass runs.
///
/// `RemoteDicomDatabase` overrides `cleanForFreeSpaceMB`, `cleanOldStuff` and
/// `initiateCleanUnlessAlreadyCleaning`. Everything here that leads to one of
/// them goes through the method of the database, not of this type, so that a
/// remote database keeps cleaning nothing.
///
/// `@unchecked Sendable`: `DicomDatabase` is not Sendable, and a conformance
/// would have to be in the file of the class. The references here never
/// change, and each method says on which thread it uses the database.
final class DatabaseCleanupService: DatabaseCleaning, @unchecked Sendable {
    /// When passes run, for the whole process.
    static let scheduler = CleanupScheduler()

    /// What the space rule got back from each database, by `cleaningIdentifier`.
    /// For the whole process: a service lasts one pass, and the passes of an
    /// import, of the incoming folder and of the timer follow one another.
    private static let spaceReturns = Mutex<[String: SpaceReturns]>([:])

    /// The studies deleted that the user was not told about yet, by any rule and
    /// from any database: for the whole process, like the warnings.
    private static let deletionNotice = Mutex(CleanupDeletionNotice())

    /// The databases whose user was told that the space rule finds no study to
    /// delete, by `cleaningIdentifier`, until the space comes back: every import
    /// asks for a pass, and all of them end alike meanwhile.
    private static let toldOfMissingCandidates = Mutex<Set<String>>([])

    /// Asks for the timer once: every database that opens comes through here,
    /// on any thread, an import makes one for each batch, and none of them waits.
    private static let timerStarted: Void = {
        Task {
            await scheduler.startTimer {
                await MainActor.run { DatabaseCleanupService.timerPass() }
            }
        }
    }()

    static func startTimer() {
        _ = timerStarted
    }

    /// Each interval, on the main thread. Every local database open is asked: one
    /// the rules do not apply to still loses its old log entries.
    @MainActor private static func timerPass() {
        if ProtectedMode.isActive {
            ProtectedMode.skip("automatic cleaning")
            return
        }
        // Put off to the next interval: a rebuild gives the albums and the locks back at its end.
        if !IndexRebuildsUnderWay.shared.isEmpty { return }
        for case let dbi as DicomDatabase in DicomDatabase.allDatabases() ?? [] {
            if dbi.isLocal() {
                dbi.initiateCleanUnlessAlreadyCleaning()
            }
        }
    }

    private let database: DicomDatabase
    private let processGraph: ProcessGraph

    convenience init(database: DicomDatabase) {
        self.init(database: database, processGraph: ProcessGraph.process)
    }

    init(database: DicomDatabase, processGraph: ProcessGraph) {
        self.database = database
        self.processGraph = processGraph
    }

    /// The preferences as they are now.
    private var preferences: AutoCleanupPreferences {
        AutoCleanupPreferences(defaults: processGraph.preferences)
    }

    /// Whether the rules may delete studies of this database, as the preferences
    /// are now. Asked before each rule runs, whoever wants it: the timer, an
    /// import, a copy from another source, the incoming folder.
    private var isCleanedByRules: Bool {
        AutoCleanupScope(preferences: processGraph.preferences).includes(database.baseDirPath)
    }

    /// Whether the index is being rebuilt, or was left half filled by a rebuild
    /// that did not reach its end: until one does, nothing in it says which
    /// studies are in an album or locked, and no rule deletes. Asked under the
    /// clean lock, which a rebuild takes once it is listed: it waits for a
    /// deletion under way, and the next one finds it here.
    private var isBeingRebuilt: Bool {
        IndexRebuildsUnderWay.shared.contains(cleaningIdentifier) || InterruptedRebuild.read(besideIndexAt: cleaningIdentifier) != nil
    }

    // MARK: A pass

    var cleaningIdentifier: String {
        database.sqlFilePath
    }

    func isIdleForCleaning() -> Bool {
        guard let lock = database.cleanLock, lock.try() else { return false }
        lock.unlock()
        return true
    }

    /// Asks the scheduler for a pass and returns.
    func initiateClean() {
        Task { await Self.scheduler.initiate(self) }
    }

    func runCleanupPass() async {
        await withCheckedContinuation { finished in
            ActivityThread.startUnlisted(name: NSLocalizedString("Cleaning...", comment: "")) { _ in
                self.cleanOnPrivateQueueContext()
                finished.resume()
            }
        }
    }

    private func cleanOnPrivateQueueContext() {
        autoreleasepool {
            do {
                try HorosObjCException.perform {
                    // On a private-queue context, on its queue.
                    if let cleaner = self.database.privateQueueIndependentDatabase() as? DicomDatabase {
                        cleaner.performBlockAndWait { cleaner.cleanOldStuff() }
                    }
                }
            } catch {
                logException(error, "-[DatabaseCleanupService cleanOnPrivateQueueContext]")
            }
        }
    }

    // MARK: Reading the studies

    /// Every study, and its row: the row's `id` is the study's index. What only
    /// some rules or preferences look at is only read for them, and whatever of
    /// it cannot be read stops the rules: they would delete what it protects.
    /// On the owning context thread. An exception a study raises reaches the
    /// caller. Not @objc: an exception leaving an @objc method called from
    /// Swift would leave the database retained by its thunk.
    private func readStudies(for preferences: AutoCleanupPreferences, dateRule: Bool, spaceRule: Bool) throws -> (studies: [DicomStudy], rows: [CleanupStudyRow]) {
        let seriesOpened = preferences.needsSeriesOpenings(dateRule: dateRule, spaceRule: spaceRule) ? try lastSeriesOpenings() : [:]
        let linked = spaceRule ? try linkedStudies(findingVolume: preferences.deletesLinkedOriginals) : [:]
        let withUserWork = preferences.keepsStudiesWithComments ? try studiesWithUserWork() : []
        let seriesComments = preferences.keepsStudiesWithComments ? try commentsOfSeries() : [:]
        let open = OpenStudies.shared.studies
        let fromFiles = CommentsFromFiles(in: preferences.keepsStudiesWithComments ? database.dataBaseDirPath : nil)
        guard let context = database.managedObjectContext else { throw CocoaError(.persistentStoreOperation) }
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.relationshipKeyPathsForPrefetching = ["albums"]
        let studies = try context.fetch(request)
        let rows = studies.enumerated().map { index, study in
            // A study marked as not opened by hand is judged, as before, by
            // when its series were opened (StudyOpening.lastOpened).
            let opened = StudyOpening.lastOpened(study: study.dateOpened, series: seriesOpened[study.objectID], dateAdded: study.dateAdded)
            // The comments that came in the files are not the user's work.
            let uid = study.studyInstanceUID as String?
            let hasSeriesComment = seriesComments[study.objectID]?.contains { !fromFiles.include($0.comments, study: uid, series: $0.series) } ?? false
            let comments = ["comment": study.comment ?? "", "comment2": study.comment2 ?? "", "comment3": study.comment3 ?? "", "comment4": study.comment4 ?? ""]
            return CleanupStudyRow(id: index, patientUID: study.patientUID, date: study.date, dateOpened: opened, dateAdded: study.dateAdded,
                                   isLocked: study.lockedStudy?.boolValue ?? false, isInAlbum: (study.albums?.count ?? 0) > 0,
                                   isOpen: uid.map { open.contains($0) } ?? false,
                                   files: linked[study.objectID] ?? .inDatabaseFolder, hasUserWork: hasSeriesComment || withUserWork.contains(study.objectID),
                                   comment: study.comment, comment2: study.comment2, comment3: study.comment3, comment4: study.comment4,
                                   commentsAreFromFiles: fromFiles.include(comments, study: uid))
        }
        return (studies, rows)
    }

    /// The last moment a series of each study was opened, by the study's
    /// object ID: one fetch of the opened series' dates, without their
    /// objects. Only a successful fetch can establish that a study had no
    /// opened series. Using its date added after a failed or partial read
    /// could make the entire patient eligible for deletion too early.
    private func lastSeriesOpenings() throws -> [NSManagedObjectID: Date] {
        guard let context = database.managedObjectContext, let entity = database.seriesEntity() else {
            throw AutoCleanupPolicyError.unreadableSeriesOpenings
        }
        let request = NSFetchRequest<NSFetchRequestResult>()
        request.entity = entity
        request.resultType = .dictionaryResultType
        request.predicate = NSPredicate(format: "dateOpened != nil")
        request.propertiesToFetch = ["study", "dateOpened"]
        var last: [NSManagedObjectID: Date] = [:]
        for result in try context.fetch(request) {
            guard let row = result as? [String: Any], let study = row["study"] as? NSManagedObjectID,
                  let opened = row["dateOpened"] as? Date else {
                throw AutoCleanupPolicyError.unreadableSeriesOpenings
            }
            if last[study].map({ opened > $0 }) ?? true { last[study] = opened }
        }
        return last
    }

    /// The studies with a report, ROIs, masks, key images, or a comment of an
    /// image, by object ID: two fetches, without their objects. The property of
    /// a study for its report is not asked, because it may write the path back
    /// and leave the context changed.
    private func studiesWithUserWork() throws -> Set<NSManagedObjectID> {
        guard let context = database.managedObjectContext else { throw AutoCleanupPolicyError.unreadableUserWork }
        let reports = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
        reports.resultType = .managedObjectIDResultType
        reports.predicate = NSPredicate(format: "reportURL != nil AND reportURL != %@", "")
        guard let reported = try context.fetch(reports) as? [NSManagedObjectID] else { throw AutoCleanupPolicyError.unreadableUserWork }

        // The index keeps the number of ROIs of a ROI report as its scale: 0 once
        // they were all deleted. One with no number was never counted, or could
        // not be read, and stays. The scale of any other image is that of the view.
        let marked = NSPredicate(format: "storedIsKeyImage == YES OR (series.name == %@ AND (scale == nil OR scale > 0))",
                                 StudyContentPredicates.legacyROISeriesName)
        // A mask made here. One that came with the exam is not the user's work.
        let segmented = NSPredicate(format: "series.modality ==[c] %@ AND generatedByOsiriX == YES", "SEG")
        let images = try studiesOfImages(NSCompoundPredicate(orPredicateWithSubpredicates: [marked, segmented, Self.isCommented]),
                                         unreadable: .unreadableUserWork)
        let withWork = Set(reported).union(images.map { $0.study })
        return withWork.union(try studiesWithUnreadableROIs(in: context, besides: withWork))
    }

    /// The ROI reports counted as 0 that were read and are empty, by path. For
    /// the whole process: an import cleans before each batch, and a preview may
    /// write nothing in the index.
    private static let emptiedROIReports = Mutex<Set<String>>([])

    /// The studies, but those of `known`, with a ROI report that the index says
    /// has no ROIs, and whose file cannot be read. Earlier versions counted as 0
    /// a report they could not read, so the file is asked, once for each report.
    /// A file that is gone has nothing to keep.
    private func studiesWithUnreadableROIs(in context: NSManagedObjectContext, besides known: Set<NSManagedObjectID>) throws -> Set<NSManagedObjectID> {
        let request = NSFetchRequest<DicomImage>(entityName: "Image")
        request.predicate = NSPredicate(format: "series.name == %@ AND scale == 0", StudyContentPredicates.legacyROISeriesName)
        request.relationshipKeyPathsForPrefetching = ["series"]
        var studies: Set<NSManagedObjectID> = []
        for report in try context.fetch(request) {
            guard let study = report.series?.study?.objectID, !known.contains(study), !studies.contains(study), let path = report.completePath(),
                  !Self.emptiedROIReports.withLock({ $0.contains(path) }), FileManager.default.fileExists(atPath: path) else { continue }
            if DicomFile.isEmptiedROIReport(path) {
                Self.emptiedROIReports.withLock { _ = $0.insert(path) }
            } else {
                studies.insert(study)
            }
        }
        return studies
    }

    /// The comments with text of the series of each study, by its object ID: one
    /// fetch, without the objects, which hold a thumbnail each.
    private func commentsOfSeries() throws -> [NSManagedObjectID: [(series: String?, comments: [String: String])]] {
        guard let context = database.managedObjectContext else { throw AutoCleanupPolicyError.unreadableUserWork }
        let fields = ["comment", "comment2", "comment3", "comment4"]
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Series")
        request.resultType = .dictionaryResultType
        request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: fields.map(Self.hasText))
        request.propertiesToFetch = ["study", "seriesInstanceUID"] + fields
        var found: [NSManagedObjectID: [(series: String?, comments: [String: String])]] = [:]
        for result in try context.fetch(request) {
            guard let row = result as? [String: Any] else { throw AutoCleanupPolicyError.unreadableUserWork }
            // A series that lost its study keeps none.
            guard let study = row["study"] else { continue }
            guard let study = study as? NSManagedObjectID else { throw AutoCleanupPolicyError.unreadableUserWork }
            found[study, default: []].append((row["seriesInstanceUID"] as? String, row.filter { fields.contains($0.key) }.compactMapValues { $0 as? String }))
        }
        return found
    }

    private static func hasText(_ key: String) -> NSPredicate { NSPredicate(format: "%K != nil AND %K != %@", key, key, "") }

    /// The images with a comment. Two things the import writes as the comment of
    /// an image are not comments: the instance a ROI report refers to, which also
    /// an emptied report has, and the trigger delay of a frame, a number with six
    /// decimals.
    private static var isCommented: NSPredicate {
        let isWritten = NSCompoundPredicate(andPredicateWithSubpredicates: [
            hasText("comment"),
            // A value that is not there makes neither a comparison nor its negation true.
            NSPredicate(format: "series.name == nil OR NOT (series.name BEGINSWITH %@)", StudyContentPredicates.legacyROISeriesName),
            NSPredicate(format: "NOT (comment MATCHES %@)", "-?[0-9]+\\.[0-9]{6}")
        ])
        let others = ["comment2", "comment3", "comment4"]
        return NSCompoundPredicate(orPredicateWithSubpredicates: [isWritten] + others.map(hasText))
    }

    /// The studies of the images `predicate` finds, once each, with `properties`,
    /// aggregates over those images. An image that lost its series is in no study.
    private func studiesOfImages(_ predicate: NSPredicate, _ properties: [Any] = [], unreadable: AutoCleanupPolicyError) throws -> [(study: NSManagedObjectID, row: [String: Any])] {
        guard let context = database.managedObjectContext else { throw unreadable }
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Image")
        request.resultType = .dictionaryResultType
        request.predicate = predicate
        request.propertiesToGroupBy = ["series.study"]
        request.propertiesToFetch = ["series.study"] + properties
        return try context.fetch(request).compactMap { result in
            guard let row = result as? [String: Any] else { throw unreadable }
            guard let study = row["series.study"] else { return nil }
            guard let study = study as? NSManagedObjectID else { throw unreadable }
            return (study, row)
        }
    }

    /// The studies whose images are all outside the folder of the database, by
    /// object ID: two fetches over the stored paths, without their objects, and
    /// the second only when some image is linked. The structured reports do not
    /// count: the ROIs, the comments and the window settings of a linked study
    /// are kept in the folder as reports of a few kilobytes, and those would be
    /// all that deleting it frees. `findingVolume` also looks at where the first
    /// and the last path of each study are; otherwise all count as elsewhere,
    /// because the originals stay.
    private func linkedStudies(findingVolume: Bool) throws -> [NSManagedObjectID: CleanupStudyFiles] {
        // A file the database copied has a path relative to its folder.
        var isLinked = NSPredicate(format: "pathString BEGINSWITH %@", "/")
        if let folder = database.dataBaseDirPath as String?, !folder.isEmpty {
            let isInFolder = NSPredicate(format: "pathString BEGINSWITH %@", folder.hasSuffix("/") ? folder : folder + "/")
            isLinked = NSCompoundPredicate(andPredicateWithSubpredicates: [isLinked, NSCompoundPredicate(notPredicateWithSubpredicate: isInFolder)])
        }
        func end(_ function: String) -> NSExpressionDescription {
            let description = NSExpressionDescription()
            description.name = function
            description.expression = NSExpression(forFunction: function + ":", arguments: [NSExpression(forKeyPath: "pathString")])
            description.expressionResultType = .stringAttributeType
            return description
        }

        let withLinks = try studiesOfImages(isLinked, [end("min"), end("max")], unreadable: .unreadableStudyFiles)
        guard !withLinks.isEmpty else { return [:] }
        // A value that is not there makes neither a comparison nor its negation true.
        let isCopied = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "series.study IN %@", withLinks.map { $0.study }),
            NSPredicate(format: "series.seriesSOPClassUID == nil OR NOT (series.seriesSOPClassUID BEGINSWITH %@)", "1.2.840.10008.5.1.4.1.1.88."),
            NSCompoundPredicate(orPredicateWithSubpredicates: [NSPredicate(format: "pathString == nil"), NSCompoundPredicate(notPredicateWithSubpredicate: isLinked)])
        ])
        let withCopies = Set(try studiesOfImages(isCopied, unreadable: .unreadableStudyFiles).map { $0.study })

        let databaseVolume = findingVolume ? volume(of: database.dataBaseDirPath) : nil
        var linked: [NSManagedObjectID: CleanupStudyFiles] = [:]
        for (study, row) in withLinks where !withCopies.contains(study) {
            let isOnVolume = databaseVolume != nil && ["min", "max"].contains { volume(of: row[$0] as? String) == databaseVolume }
            linked[study] = isOnVolume ? .linkedOnDatabaseVolume : .linkedElsewhere
        }
        return linked
    }

    // MARK: Preview

    func previewCleanup() async -> CleanupPreview {
        await withCheckedContinuation { finished in
            ActivityThread.startUnlisted(name: NSLocalizedString("Automatic Cleanup Preview", comment: "")) { _ in
                finished.resume(returning: self.previewOnPrivateQueueContext())
            }
        }
    }

    private func previewOnPrivateQueueContext() -> CleanupPreview {
        autoreleasepool {
            var preview = CleanupPreview(summary: "", rows: [], failed: false)
            do {
                try HorosObjCException.perform {
                    // Read on a private-queue context, on its queue.
                    if let reader = self.database.privateQueueIndependentDatabase() as? DicomDatabase {
                        reader.performBlockAndWait {
                            preview = DatabaseCleanupService(database: reader, processGraph: self.processGraph).preview()
                        }
                    }
                }
            } catch {
                preview = CleanupPreview(summary: NSLocalizedString("The database could not be read. No files were changed.", comment: ""),
                                         rows: [], failed: true)
            }
            return preview
        }
    }

    /// What the rules would delete now. Changes nothing.
    func preview() -> CleanupPreview {
        database.cleanLock?.lock()
        var preview: CleanupPreview? = nil
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            do {
                try HorosObjCException.perform {
                    preview = try? self.computePreview()
                }
            } catch {
                preview = nil
            }
        }
        database.cleanLock?.unlock()
        return preview ?? CleanupPreview(summary: NSLocalizedString("Preview unavailable: study eligibility could not be evaluated. No files were changed. Check the database and cleanup preferences.", comment: ""), rows: [], failed: true)
    }

    private func computePreview() throws -> CleanupPreview {
        let preferences = self.preferences
        var lines: [String] = []
        lines.append(String(format: NSLocalizedString("Database: %@", comment: ""), arg(database.dataBaseDirPath)))
        if !database.isLocal() || database.isReadOnly {
            return CleanupPreview(summary: NSLocalizedString("Automatic cleanup is unavailable for this read-only or remote database.", comment: ""), rows: [], failed: false)
        }
        if !isCleanedByRules {
            lines.append(NSLocalizedString("Automatic cleanup does not apply to this database: no studies will be deleted from it. It applies to the default database and to those chosen in Preferences > Database (Database Auto-Cleaning).", comment: "Automatic cleanup preview: the summary for a database the rules do not apply to"))
            return CleanupPreview(summary: lines.joined(separator: "\n"), rows: [], failed: false)
        }

        let dateEnabled = preferences.dateRuleEnabled
        let produced = preferences.usesDateProduced
        let opened = preferences.usesDateOpened
        lines.append(dateEnabled ? NSLocalizedString("Date cleanup: enabled (all checked conditions must match for the patient).", comment: "") : NSLocalizedString("Date cleanup: disabled.", comment: ""))
        if dateEnabled && produced { lines.append(String(format: NSLocalizedString("Acquired more than %ld days ago.", comment: ""), preferences.producedRetentionDays)) }
        if dateEnabled && opened { lines.append(String(format: NSLocalizedString("Not opened in the last %ld days (falls back to date added).", comment: ""), preferences.openedRetentionDays)) }
        if dateEnabled && !produced && !opened { lines.append(NSLocalizedString("No date condition is selected; no date cleanup will run.", comment: "")) }
        if preferences.pausesDateRule { lines.append(NSLocalizedString("Date cleanup is paused: its retention periods must be greater than one day.", comment: "Automatic cleanup preview: a line of the summary")) }
        if dateEnabled && preferences.commentFilterEnabled {
            lines.append(String(format: NSLocalizedString("Date comment filter: %@ “%@”.", comment: ""),
                                (preferences.commentFilterMode == 1 ? NSLocalizedString("does not contain", comment: "") : NSLocalizedString("contains", comment: "")) as NSString,
                                (preferences.commentFilterText ?? "") as NSString))
        }

        let now = Date()
        let runsDateRule = preferences.runsDateRule
        var runsSpaceRule = false
        let spaceEnabled = preferences.spaceRuleEnabled
        lines.append(spaceEnabled ? NSLocalizedString("Space cleanup: enabled.", comment: "") : NSLocalizedString("Space cleanup: disabled.", comment: ""))
        if spaceEnabled {
            let attrs = fileSystemAttributes(database.dataBaseDirPath)
            if attrs?[.systemSize] == nil || attrs?[.systemFreeSize] == nil || !preferences.spaceSizeSetting.isFinite {
                lines.append(NSLocalizedString("Space eligibility unavailable: cannot read a valid threshold and filesystem capacity.", comment: ""))
            } else {
                let threshold = AutoCleanupPolicy.cleanupThreshold(setting: preferences.spaceSizeSetting, capacity: bytes(attrs, .systemSize))
                let requested = UInt64(bitPattern: Int64(threshold))
                let available = bytes(attrs, .systemFreeSize) / 1048576
                lines.append(String(format: NSLocalizedString("Free space: %llu MB; cleanup threshold: %llu MB.", comment: ""), available, requested))
                let orderNames = [NSLocalizedString("date acquired", comment: ""), NSLocalizedString("date last opened (or added)", comment: ""), NSLocalizedString("date added", comment: "")]
                let mode = preferences.spaceModeSetting
                lines.append(String(format: NSLocalizedString("Space priority: oldest %@ first.", comment: ""), (mode >= 0 && mode < orderNames.count ? orderNames[mode] : NSLocalizedString("unspecified date", comment: "")) as NSString))
                if available < requested, (bytes(attrs, .systemFreeSize) + (queuedBytes() ?? 0)) / 1048576 >= requested {
                    lines.append(NSLocalizedString("Files of studies already deleted are still being removed from the disk and will free enough space; no space candidates now.", comment: "Automatic cleanup preview: a line of the summary"))
                } else if available < requested {
                    let returns = Self.spaceReturns.withLock { $0[cleaningIdentifier] }
                    if returns?.holdsRule(free: bytes(attrs, .systemFreeSize), requested: threshold) ?? false {
                        lines.append(NSLocalizedString("Space cleanup is stopped: deleting studies is not freeing space.", comment: "Automatic cleanup preview: a line of the summary"))
                    } else {
                        runsSpaceRule = true
                    }
                } else {
                    lines.append(requested != 0 ? NSLocalizedString("The space threshold is not reached; no space candidates now.", comment: "") : NSLocalizedString("The space threshold is zero or invalid; no space cleanup will run.", comment: ""))
                }
            }
        }
        lines.append(NSLocalizedString("Locked studies and studies in albums are protected. Date cleanup excludes studies added in the last 7 days; space cleanup excludes the last 2 hours.", comment: ""))
        lines.append(NSLocalizedString("Studies open in a viewer are protected.", comment: "Automatic cleanup preview: a line of the summary"))
        lines.append(preferences.keepsStudiesWithComments ? NSLocalizedString("Studies with comments, a report, ROIs, saved masks or key images are protected.", comment: "Automatic cleanup preview: a line of the summary. Masks are the segmentations that the user saved here") : NSLocalizedString("Studies with comments, a report, ROIs, saved masks or key images may be deleted.", comment: "Automatic cleanup preview: a line of the summary. Masks are the segmentations that the user saved here"))
        if preferences.keepsStudiesWithComments { lines.append(NSLocalizedString("A comment that came in the DICOM files does not protect its study.", comment: "Automatic cleanup preview: a line of the summary, after the one that says that studies with comments are protected")) }
        lines.append(preferences.deletesLinkedOriginals ? NSLocalizedString("Linked original files will also be deleted.", comment: "") : NSLocalizedString("Linked original files will be kept.", comment: ""))
        lines.append(NSLocalizedString("Up to 50 studies per rule per pass. Space cleanup stops as soon as enough space is available; date cleanup may free that space first. This list is a snapshot, not a scheduled deletion or a guarantee that every candidate will be removed.", comment: ""))

        // Share one snapshot, reading only the history needed by active rules.
        let summary = lines.joined(separator: "\n")
        guard runsDateRule || runsSpaceRule else { return CleanupPreview(summary: summary, rows: [], failed: false) }
        let read = try readStudies(for: preferences, dateRule: runsDateRule, spaceRule: runsSpaceRule)
        var dateCandidates: [CleanupStudyRow] = []
        if runsDateRule {
            dateCandidates = try AutoCleanupPolicy.dateCandidates(in: read.rows, preferences: preferences, now: now)
        }
        var orderedSpace: [CleanupStudyRow] = []
        if runsSpaceRule {
            let space = try AutoCleanupPolicy.spaceCandidates(in: read.rows, preferences: preferences, now: now)
            orderedSpace = AutoCleanupPolicy.previewSpaceCandidates(space, leaving: dateCandidates)
        }
        var previewRows: [CleanupPreviewRow] = []
        for (rule, candidates) in [(NSLocalizedString("Date", comment: ""), dateCandidates), (NSLocalizedString("Space priority", comment: ""), orderedSpace)] {
            for row in candidates {
                let study = read.studies[row.id]
                previewRows.append(CleanupPreviewRow(rule: rule, patient: study.name ?? study.patientID ?? "", study: study.studyName ?? "",
                                                     studyInstanceUID: study.studyInstanceUID ?? "", date: study.date))
            }
        }
        return CleanupPreview(summary: summary, rows: previewRows, failed: false)
    }

    // MARK: Date rule and log entries

    func cleanOldStuff() {
        if database.isReadOnly {
            return
        }
        if !database.isLocal() { return }
        if processGraph.isSessionInactive { return }
        // At the end, so that one notice counts what both rules deleted, and on a
        // pass that deletes nothing too: a notice may be waiting for its time.
        defer { tellAboutDeletedStudies() }
        let preferences = self.preferences

        guard let context = atomicContext() else { return }

        database.cleanLock?.lock()
        do {
            try HorosObjCException.perform {
                if !self.isBeingRebuilt { self.cleanOldStuff(context, preferences) }
            }
        } catch {
            logException(error, "-[DatabaseCleanupService cleanOldStuff]")
        }
        database.cleanLock?.unlock()
    }

    /// The body of `cleanOldStuff()`, under the clean lock.
    private func cleanOldStuff(_ context: N2ManagedObjectContext, _ preferences: AutoCleanupPreferences) {
        // Commit log maintenance separately so study cleanup owns a clean context.
        if preferences.deletesOldLogs {
            do {
                try context.performAtomicChanges { _ in
                    let predicate = NSPredicate(format: "startTime <= %@", AutoCleanupPolicy.logCutoff(preferences: preferences, now: Date()) as NSDate)
                    for log in self.database.objects(forEntity: self.database.logEntryEntity(), predicate: predicate) ?? [] {
                        context.delete(log as! NSManagedObject)
                    }
                    return true
                }
            } catch {
                NSLog("Auto-clean stopped: log maintenance could not be saved: %@", error as NSError)
                return
            }
        }

        if preferences.runsDateRule && isCleanedByRules {
            var passStops = false
            N2ManagedObjectContextPerformAndWait(context) {
                do {
                    try HorosObjCException.perform {
                        passStops = self.cleanByDate(context, preferences)
                    }
                } catch {
                    logException(error, "-[DatabaseCleanupService cleanOldStuff]")
                }
            }
            if passStops { return }
        }

        database.cleanForFreeSpace()
    }

    /// The date rule, on the context's queue. True when its deletion could not be
    /// saved: the space rule does not run either.
    private func cleanByDate(_ context: N2ManagedObjectContext, _ preferences: AutoCleanupPreferences) -> Bool {
        let studies: [DicomStudy]
        let candidates: [CleanupStudyRow]
        do {
            let read = try readStudies(for: preferences, dateRule: true, spaceRule: false)
            studies = read.studies
            candidates = try AutoCleanupPolicy.dateCandidates(in: read.rows, preferences: preferences, now: Date())
        } catch {
            NSLog("Auto-clean: the date rule could not be evaluated: %@", error as NSError)
            return false
        }
        if !candidates.isEmpty {
            NSLog("DicomDatabase Clean: will delete: %d studies", Int32(truncatingIfNeeded: candidates.count))

            var stop = false
            do {
                try HorosObjCException.perform {
                    stop = self.deleteByDate(candidates.map { studies[$0.id] }, context, preferences)
                }
            } catch {
                logException(error, "-[DatabaseCleanupService cleanOldStuff]")
                return true
            }
            if stop { return true }

            startQueuedDeletion()

            // refresh database
            Self.postRefreshNotifications(of: database)
        }
        return false
    }

    /// Whether a window shows `study` now. Asked for each study just before its
    /// deletion, because a window may open during a pass, and answered without
    /// waiting for the main thread.
    private func isOpen(_ study: DicomStudy) -> Bool {
        (study.studyInstanceUID as String?).map { OpenStudies.shared.contains($0) } ?? false
    }

    /// Deletes the date candidates and, after the commit, their linked
    /// originals. True when the deletion could not be saved.
    private func deleteByDate(_ toBeRemoved: [DicomStudy], _ context: N2ManagedObjectContext, _ preferences: AutoCleanupPreferences) -> Bool {
        let linkedPaths = NSMutableSet()
        func addLinkedPaths(of study: DicomStudy) {
            for case let series as DicomSeries in members(study.series as NSSet?) {
                for case let image as DicomImage in members(series.images as NSSet?) {
                    if image.inDatabaseFolder()?.boolValue ?? false { continue }
                    guard let path = image.completePath(), length(path) != 0 else { continue }
                    linkedPaths.add(path)
                    if (path as NSString).pathExtension == "hdr" {
                        add(((path as NSString).deletingPathExtension as NSString).appendingPathExtension("img"), to: linkedPaths)
                    }
                }
            }
        }

        var deleted = 0
        do {
            try context.performAtomicChanges { _ in
                for study in toBeRemoved where !self.isOpen(study) {
                    if preferences.deletesLinkedOriginals { addLinkedPaths(of: study) }
                    context.delete(study)
                    deleted += 1
                }
                return true
            }
        } catch {
            NSLog("Auto-clean stopped: date-based deletion could not be saved: %@", error as NSError)
            return true
        }
        Self.deletionNotice.withLock { $0.record(deleted: deleted) }
        // Local image deletion is queued by validateForDelete only
        // after the commit. Linked originals obey the same ordering.
        let sending = processGraph.deleteQueue?.filesBeingSent() ?? []
        for case let path as String in linkedPaths.allObjects where sending.contains(path) {
            // One that a send has yet to read waits for it in the delete queue.
            processGraph.deleteQueue?.add(path, in: database.baseDirPath)
            linkedPaths.remove(path)
        }
        for path in filesToDeleteNow(linkedPaths) ?? [] {
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                let fileError = error as NSError
                if fileError.code != NSFileNoSuchFileError {
                    NSLog("Auto-clean could not remove a committed linked file: %@", fileError)
                }
            }
        }
        return false
    }

    /// Of the files of studies whose deletion is saved, those that go from the disk
    /// now: not one that a record of a study that stays names too. An index where an
    /// import was once given the number of a file that was gone has such records, and
    /// a linked file written again in its place may be in two studies. Nil when the
    /// index cannot be asked: they all wait in the delete queue, which asks again.
    private func filesToDeleteNow(_ paths: NSSet) -> [String]? {
        let files = paths.allObjects.compactMap { $0 as? String }
        if files.isEmpty { return [] }
        guard let named = IndexedDataFiles.stillNamed(among: files, inDatabaseAt: database.baseDirPath) else {
            NSLog("Auto-clean: the index could not be asked which of %ld files its records still name: they wait in the delete queue", files.count)
            for file in files { processGraph.deleteQueue?.add(file, in: database.baseDirPath) }
            return nil
        }
        if !named.isEmpty {
            NSLog("Auto-clean: %ld of %ld files stay on the disk: records of the index still name them", named.count, files.count)
        }
        return files.filter { !named.contains($0) }
    }

    /// Starts deleting the queued files, on a thread of the queue. The browser's
    /// timer does it too, but stops while an alert is open: the space would not
    /// come back until someone answered the notice. A batch that was cancelled is
    /// only in the saved queue, and is taken back.
    private func startQueuedDeletion() {
        processGraph.deleteQueue?.takeBackSavedQueue(in: database.baseDirPath)
        let processGraph = self.processGraph
        onMainRunLoop {
            guard let browser = processGraph.currentBrowser else { return }
            browser.transferState.deleteQueue.startDeletion(in: { browser.horos_databaseBaseDirPath }, report: { failures in
                onMainActor { browser.deletion.showFailures(failures) }
            })
        }
    }

    /// The bytes that the files waiting in the delete queue will return: those of
    /// studies already deleted, by a rule or by the user. The space rule counts
    /// them as free, because it would otherwise delete more studies for space that
    /// is about to come back, and nobody waits for them. Asked before the free
    /// space: a file that leaves the disk in between counts twice, and not at all
    /// the other way round. Nil when none wait; 0 when those that did are gone,
    /// and a free space measured before is no longer true.
    private func queuedBytes() -> UInt64? {
        guard let folder = database.baseDirPath, let files = processGraph.deleteQueue?.waitingFiles(in: folder), !files.isEmpty else { return nil }
        return occupiedBytes(files as NSSet, on: volume(of: database.dataBaseDirPath))
    }

    // MARK: Space rule

    /// A database the rules do not apply to deletes nothing and keeps the warning
    /// about its full disk: an import into it then fails, or waits, for space.
    func cleanForFreeSpace() {
        if database.isReadOnly {
            return
        }

        database.cleanLock?.lock()

        let thread = Thread.current
        thread.enterOperationIgnoringLowerLevels()
        thread.status = NSLocalizedString("Cleaning database...", comment: "")

        do {
            try HorosObjCException.perform {
                let preferences = self.preferences
                if preferences.spaceRuleEnabled && self.isCleanedByRules {
                    let fsattrs = fileSystemAttributes(self.database.dataBaseDirPath)
                    if fsattrs?[.systemSize] == nil {
                        NSLog("Error: database cleaning mechanism couldn't obtain filesystem size information for %@", arg(self.database.dataBaseDirPath))
                        return
                    }

                    let freeMemoryRequested = AutoCleanupPolicy.cleanupThreshold(setting: preferences.spaceSizeSetting, capacity: bytes(fsattrs, .systemSize))
                    self.database.cleanForFreeSpaceMB(freeMemoryRequested)
                }

                // warn user if less than 1% / 300MB available
                self.database.updateStorageAvailabilityWarning()
            }
        } catch {
            logException(error, "-[DatabaseCleanupService cleanForFreeSpace]")
        }
        thread.exitOperation()
        database.cleanLock?.unlock()
    }

    /// Frees this much, in the order of the space rule, for whoever asks for it by
    /// amount: `cleanForFreeSpace()`, which first asks whether the rules apply to
    /// the database, or a plugin, which means this database.
    func cleanForFreeSpaceMB(_ freeMemoryRequested: Int) {
        if database.isReadOnly || !database.isLocal() || freeMemoryRequested <= 0 {
            return
        }

        // Never roll back unrelated work or treat a deferred save as a durable commit.
        guard let context = atomicContext() else { return }

        defer { tellAboutDeletedStudies() }
        database.cleanLock?.lock()

        let thread = Thread.current
        thread.enterOperation()

        do {
            try HorosObjCException.perform {
                if !self.isBeingRebuilt { self.cleanForFreeSpaceMB(freeMemoryRequested, context) }
            }
        } catch {
            logException(error, "-[DatabaseCleanupService cleanForFreeSpaceMB:]")
        }
        thread.exitOperation()
        database.cleanLock?.unlock()
    }

    /// The body of `cleanForFreeSpaceMB(_:)`, under the clean lock.
    private func cleanForFreeSpaceMB(_ freeMemoryRequested: Int, _ context: N2ManagedObjectContext) {
        let fsattrs = fileSystemAttributes(database.dataBaseDirPath)
        if fsattrs?[.systemFreeSize] == nil {
            NSLog("Error: database cleaning mechanism couldn't obtain filesystem space information for %@", arg(database.dataBaseDirPath))
            return
        }

        let requested = UInt64(bitPattern: Int64(freeMemoryRequested))
        let freeBytes = bytes(fsattrs, .systemFreeSize)
        var free = freeBytes / 1024 / 1024 // megabytes

        let identifier = cleaningIdentifier
        var (returns, isStopped) = Self.spaceReturns.withLock { all in
            var returns = all[identifier] ?? SpaceReturns()
            let isStopped = returns.beginPass(free: freeBytes, requested: freeMemoryRequested)
            all[identifier] = returns
            return (returns, isStopped)
        }

        let trigger = AutoCleanupPolicy.spaceTrigger(free: free, requested: freeMemoryRequested)
        if trigger != .clean { _ = Self.toldOfMissingCandidates.withLock { $0.remove(identifier) } }
        switch trigger {
        case .clean:
            break
        case .limitSoonReached:
            // Told to the scheduler, which nothing here waits for.
            let processGraph = self.processGraph
            Task {
                if await Self.scheduler.claimLimitWarning() {
                    onMainRunLoop { Self.showLimitSoonReachedWarning(processGraph) }
                }
            }
            return
        case .enough:
            return
        }

        // The files of studies already deleted may be enough.
        if let queued = queuedBytes() {
            free = ((freeSpace() ?? freeBytes) + queued) / 1024 / 1024
            if AutoCleanupPolicy.spaceTrigger(free: free, requested: freeMemoryRequested) != .clean {
                NSLog("Info: no study is deleted for space: the files being deleted are enough (%lld MB with them, %lld MB requested)", free, requested)
                startQueuedDeletion()
                return
            }
        }

        if isStopped {
            // The one warning may still wait for another alert to close.
            warnAboutUnreturnedSpace()
            return
        }

        NSLog("Info: cleaning for space (%lld MB available, %lld MB requested)", free, requested)

        let initialDelta = requested &- free

        let preferences = self.preferences
        let studies: [DicomStudy]
        let candidates: [CleanupStudyRow]
        do {
            let read = try readStudies(for: preferences, dateRule: false, spaceRule: true)
            studies = read.studies
            candidates = try AutoCleanupPolicy.spaceCandidates(in: read.rows, preferences: preferences, now: Date())
        } catch {
            NSLog("Auto-clean: the space rule could not be evaluated: %@", error as NSError)
            return
        }

        var dataBaseDirPathSlashed = database.dataBaseDirPath as NSString?
        if !(dataBaseDirPathSlashed?.hasSuffix("/") ?? false) {
            dataBaseDirPathSlashed = dataBaseDirPathSlashed?.appending("/") as NSString?
        }

        let flagDeleteLinkedImages = preferences.deletesLinkedOriginals
        let databaseVolume = volume(of: database.dataBaseDirPath)

        var deletedStudies = 0
        var stopped = false

        for row in candidates {
            let stop: Bool = autoreleasepool {
                do { let a = CGFloat(initialDelta), b = CGFloat(freeMemoryRequested), f = CGFloat(free); Thread.current.progress = (a - (b - f)) / a }

                let study = studies[row.id]

                // list images to be deleted
                let pathsToDelete = NSMutableSet()
                for case let series as DicomSeries in members(study.series as NSSet?) {
                    for case let image as DicomImage in members(series.images as NSSet?) {
                        if flagDeleteLinkedImages || (dataBaseDirPathSlashed.map { (image.completePath() as NSString?)?.hasPrefix($0 as String) ?? false } ?? false) {
                            if let path = image.completePath(), length(path) != 0 {
                                pathsToDelete.add(path)
                                if (path as NSString).pathExtension == "hdr" {
                                    add(((path as NSString).deletingPathExtension as NSString).appendingPathExtension("img"), to: pathsToDelete)
                                }
                            }
                        }
                    }
                }

                // A send has yet to read some of its files, and opens each when its
                // turn comes: the study stays for a later pass. Asked for each study,
                // because a send may start during the pass.
                if let sending = processGraph.deleteQueue?.filesBeingSent(), pathsToDelete.contains(where: { sending.contains($0 as? String ?? "") }) {
                    return false
                }

                if isOpen(study) { return false }

                // Nothing of it is there to free, as when its files are lost: it stays,
                // and does not count as a study that returned nothing.
                let occupied = occupiedBytes(pathsToDelete, on: databaseVolume)
                if occupied == 0 { return false }

                NSLog("Info: study [%@ - %@ - %@] is being deleted for space (added %@, last opened %@)", arg(study.studyName), arg(study.patientID), arg(study.date), arg(study.dateAdded), arg(study.dateOpened))

                // Commit the index first. Failed validation or a full/read-only SQLite
                // store must leave both the study and its original bytes intact.
                do {
                    try context.performAtomicChanges { _ in
                        for case let series as DicomSeries in members(study.series as NSSet?) {
                            for case let image as NSManagedObject in members(series.images as NSSet?) {
                                context.delete(image)
                            }
                            context.delete(series)
                        }
                        context.delete(study)
                        return true
                    }
                } catch {
                    NSLog("Auto-clean stopped: study deletion could not be saved: %@", error as NSError)
                    return true
                }
                deletedStudies += 1
                Self.deletionNotice.withLock { $0.record(deleted: 1) }

                // Paths were captured before deletion invalidated the managed objects.
                // Local files are also queued by validateForDelete after successful save;
                // remove them now so the next space measurement reflects this study.
                let filesToDelete = filesToDeleteNow(pathsToDelete) ?? []
                // What those return: not the files that another study keeps, or that wait in the queue.
                let returning = occupiedBytes(NSSet(array: filesToDelete), on: databaseVolume)
                let freeBefore = freeSpace()
                for path in filesToDelete {
                    if unlink((path as NSString).fileSystemRepresentation) != 0 {
                        let e = errno
                        if e != ENOENT {
                            NSLog("Auto-clean could not remove a committed file (errno %d)", e)
                        }
                    }
                }

                // did we free up enough space?

                let queued = queuedBytes() ?? 0
                guard let measured = freeSpace(afterDeleting: returning, from: returning == 0 ? nil : freeBefore, requested: freeMemoryRequested) else {
                    NSLog("Auto-clean stopped: filesystem free space is no longer available")
                    return true
                }
                free = (measured.free + queued) / 1024 / 1024
                if AutoCleanupPolicy.spaceRuleStops(free: free, requested: freeMemoryRequested, deleted: deletedStudies) { return true }

                // Without a file to delete now, the study says nothing about the space that deletions return.
                if returning == 0 { return false }

                // did this study free anything at all?
                returns.record(returnedSpace: measured.returnedSpace, free: measured.free)
                Self.spaceReturns.withLock { [returns] in $0[identifier] = returns }
                return returns.stopsRule
            }
            if stop {
                stopped = true
                break
            }
        }

        if deletedStudies > 0 {
            // refresh database
            Self.postRefreshNotifications(of: database)
        }

        NSLog("Info: done cleaning for space, %lld MB are free", free)

        if returns.stopsRule {
            NSLog("Auto-clean stopped: the last %d studies deleted returned no space", Int32(SpaceReturns.maximumWithoutReturn))
            warnAboutUnreturnedSpace()
        } else if AutoCleanupPolicy.lacksCandidates(free: free, requested: freeMemoryRequested, stopped: stopped) {
            let processGraph = self.processGraph
            onMainRunLoop { Self.showNoStudiesToDeleteWarning(processGraph, database: identifier) }
        } else if AutoCleanupPolicy.spaceTrigger(free: free, requested: freeMemoryRequested) != .clean {
            _ = Self.toldOfMissingCandidates.withLock { $0.remove(identifier) }
        }
    }

    /// The free bytes of the volume of the database, nil when it does not say.
    private func freeSpace() -> UInt64? {
        (fileSystemAttributes(database.dataBaseDirPath)?[.systemFreeSize] as? NSNumber)?.uint64Value
    }

    /// The free bytes after files that occupied `occupied` bytes were deleted, and
    /// whether that returned space, which nobody can say without `before`. A
    /// volume may give the blocks back a moment later, so only half a second
    /// without them means that they do not come back.
    private func freeSpace(afterDeleting occupied: UInt64, from before: UInt64?, requested: Int) -> (free: UInt64, returnedSpace: Bool)? {
        var attemptsLeft = 5
        while true {
            guard let free = freeSpace() else { return nil }
            let returnedSpace = before.map { SpaceReturns.returnedSpace(occupied: occupied, freeBefore: $0, freeAfter: free) } ?? true
            let isEnough = AutoCleanupPolicy.spaceTrigger(free: free / 1024 / 1024, requested: requested) != .clean
            if returnedSpace || isEnough || attemptsLeft == 0 { return (free, returnedSpace) }
            attemptsLeft -= 1
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    // MARK: Warnings

    /// One of the warnings below is on screen.
    @MainActor private static var warningOnScreen = false

    @MainActor private static func showLimitSoonReachedWarning(_ processGraph: ProcessGraph) {
        if warningOnScreen {
            return
        }

        let defaults = processGraph.preferences
        if defaults[NetworkPreferences.hidesListenerErrors] == false {
            if defaults[DatabasePreferences.hidesFreeSpaceLimitSoonReachedWarning] == false {
                warningOnScreen = true

                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Warning - Free Space", comment: "")
                alert.informativeText = NSLocalizedString("Free space limit will be soon reached for your hard disk storing the database. Some studies will be deleted according to the rules specified in Preferences > Database (Database Auto-Cleaning).", comment: "")
                alert.showsSuppressionButton = true
                alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
                alert.addButton(withTitle: NSLocalizedString("See Preferences", comment: ""))

                if alert.runModal() == .alertSecondButtonReturn {
                    PreferencesWindowController.sharedPreferencesWindowController().showWindow(nil)
                    PreferencesWindowController.sharedPreferencesWindowController().setCurrentContext(withResourceName: "OSIDatabasePreferencePanePref")
                }

                if alert.suppressionButton?.state == .on {
                    defaults.set(true, for: DatabasePreferences.hidesFreeSpaceLimitSoonReachedWarning)
                }

                warningOnScreen = false
                showDeletedStudiesNotice(processGraph)
            }
        }
    }

    /// Once for each time the space runs out: one that another warning keeps from
    /// the screen comes with a later pass.
    @MainActor private static func showNoStudiesToDeleteWarning(_ processGraph: ProcessGraph, database identifier: String) {
        if warningOnScreen {
            return
        }

        if processGraph.preferences[NetworkPreferences.hidesListenerErrors] == false,
           toldOfMissingCandidates.withLock({ $0.insert(identifier).inserted }) {
            warningOnScreen = true

            let r = HorosAlertPanel.runCritical(title: NSLocalizedString("Warning - Free Space", comment: ""), message: NSLocalizedString("The current auto-cleaning rules cannot find studies to delete. Check the parameters in Preferences > Database (Database Auto-Cleaning), or delete other files from your hard disk.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("See Preferences", comment: ""), otherButton: nil)

            if r == HorosAlertPanel.alternateResponse {
                PreferencesWindowController.sharedPreferencesWindowController().showWindow(nil)
                PreferencesWindowController.sharedPreferencesWindowController().setCurrentContext(withResourceName: "OSIDatabasePreferencePanePref")
            }

            warningOnScreen = false
            showDeletedStudiesNotice(processGraph)
        }
    }

    /// Says once that deleting studies does not free space.
    private func warnAboutUnreturnedSpace() {
        let processGraph = self.processGraph
        onMainRunLoop { Self.showUnreturnedSpaceWarning(processGraph) }
    }

    /// The warning about space that does not come back was shown: once per
    /// process, whichever database finds it first.
    @MainActor private static var unreturnedSpaceWarningShown = false

    @MainActor private static func showUnreturnedSpaceWarning(_ processGraph: ProcessGraph) {
        if warningOnScreen || unreturnedSpaceWarningShown {
            return
        }

        if processGraph.preferences[NetworkPreferences.hidesListenerErrors] == false {
            unreturnedSpaceWarningShown = true
            warningOnScreen = true

            let r = HorosAlertPanel.runCritical(title: NSLocalizedString("Warning - Free Space", comment: ""), message: NSLocalizedString("Deleting studies is not freeing space on the hard disk storing the database, so auto-cleaning by free space has stopped deleting them. The files may share their space with copies elsewhere on the disk, or be kept by local backup snapshots. Delete other files from your hard disk.", comment: "Warning shown once, when the studies deleted for space returned none"), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("See Preferences", comment: ""), otherButton: nil)

            if r == HorosAlertPanel.alternateResponse {
                PreferencesWindowController.sharedPreferencesWindowController().showWindow(nil)
                PreferencesWindowController.sharedPreferencesWindowController().setCurrentContext(withResourceName: "OSIDatabasePreferencePanePref")
            }

            warningOnScreen = false
            showDeletedStudiesNotice(processGraph)
        }
    }

    /// Says how many studies were deleted, unless there are none to tell about
    /// or the last notice was a short time ago.
    private func tellAboutDeletedStudies() {
        let processGraph = self.processGraph
        onMainRunLoop { Self.showDeletedStudiesNotice(processGraph) }
    }

    /// One alert, with all the studies deleted since the last one. While another
    /// warning is on screen it waits, and the closing of that warning comes here.
    @MainActor private static func showDeletedStudiesNotice(_ processGraph: ProcessGraph) {
        if warningOnScreen || processGraph.preferences[NetworkPreferences.hidesListenerErrors] {
            return
        }

        // Again for what was deleted while the alert was left open for long.
        while let deleted = deletionNotice.withLock({ $0.take(at: Date()) }) {
            warningOnScreen = true

            let r = HorosAlertPanel.run(title: NSLocalizedString("Database Auto-Cleaning", comment: ""), message: String(format: NSLocalizedString("Auto-cleaning has deleted studies according to the rules specified in Preferences > Database (Database Auto-Cleaning). Studies deleted: %ld.\n\nTo keep a study from being deleted, lock it or add it to an album.", comment: "Notice after the automatic cleanup deleted studies"), deleted), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("See Preferences", comment: ""), otherButton: nil)

            if r == HorosAlertPanel.alternateResponse {
                PreferencesWindowController.sharedPreferencesWindowController().showWindow(nil)
                PreferencesWindowController.sharedPreferencesWindowController().setCurrentContext(withResourceName: "OSIDatabasePreferencePanePref")
            }

            warningOnScreen = false
        }
    }

    // MARK: The database

    /// The managed object context when it can commit atomically: a context that
    /// does not answer -performAtomicChanges:error:, defers its saves or has
    /// pending changes is left alone, as before.
    private func atomicContext() -> N2ManagedObjectContext? {
        guard let context = database.managedObjectContext,
              context.responds(to: #selector(N2ManagedObjectContext.performAtomicChanges(_:))) else { return nil }
        let atomic = Unmanaged<N2ManagedObjectContext>.fromOpaque(Unmanaged.passUnretained(context).toOpaque()).takeUnretainedValue()
        if atomic.defersSaves || atomic.hasChanges { return nil }
        return atomic
    }

    /// Tells the browser and the viewers that rows of `database` were deleted
    /// without them: by the cleaning, the web portal or an XML-RPC request.
    /// Cleaning runs on the import thread of the incoming folder too, and the
    /// others on threads of their own, and the ones that refresh on these
    /// notifications are stopped by Swift when they are called off the main
    /// thread. Sent after the save, it arrives once the main database has it.
    static func postRefreshNotifications(of database: DicomDatabase) {
        let center = NotificationCenter.default
        for name in [Notification.Name._O2AddToDBAnyway, ._O2AddToDBAnywayComplete, .OsirixAddToDB, .OsirixAddToDBComplete] {
            if Thread.isMainThread {
                center.post(name: name, object: database, userInfo: nil)
            } else {
                center.postNotificationOnMainThread(name: name.rawValue as NSString, object: database, userInfo: nil)
            }
        }
    }
}

extension AutoCleanupScope {
    /// The databases the rules apply to as the preferences are now. A path of the
    /// preferences is the database a `DicomDatabase` made with it would open.
    init(preferences: any PreferenceStore) {
        self.init(defaultDatabase: DatabaseLocation.defaultPath(in: preferences),
                  sources: preferences[DatabasePreferences.localDatabaseSources]) { path in
            (DatabaseLocation.baseDirectory(forPath: path) as NSString?)?.resolvingSymlinksAndAliases()
        }
    }
}

extension CleanupPreview {
    /// The dictionary `-automaticCleanupPreview` answers.
    var dictionary: [String: Any] {
        var result: [String: Any] = ["summary": summary, "rows": rows.map { row -> [String: Any] in
            ["rule": row.rule, "patient": row.patient, "study": row.study, "uid": row.studyInstanceUID, "date": row.date ?? NSNull()]
        }]
        if failed { result["error"] = true }
        return result
    }
}
