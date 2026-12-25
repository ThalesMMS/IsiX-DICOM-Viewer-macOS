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

import CoreData
import Foundation
import IsiXDatabase
import Synchronization

/// The files removed from a database, waiting to be deleted from the disk.
///
/// They are deleted on a thread of their own, listed in Activity with a Cancel
/// button, a batch at a time. Before a batch starts, the queue is saved as
/// DeleteQueueFile.plist in the database folder, so that a batch interrupted by
/// quitting, or cancelled, is finished at the next launch. Which folders the
/// deletion leaves empty is IsiXDatabase's DeleteQueueRules.
///
/// A queued file that a record of the index still names stays on the disk: it
/// is that record's. The index is asked once for each batch, DeleteQueueRules
/// says which files stay.
///
/// So does one that a DICOM send has yet to read, which it opens when its turn
/// comes: it stays queued, and saved, until the send is over.
///
/// Each file keeps its originating database even if the browser switches
/// databases before the timer fires.
///
/// Nothing but another deletion waits for a batch, which can take minutes on a
/// slow disk: the queue is saved while one is deleted, and quitting stops the
/// batch at the file it is at and leaves the rest saved.
final class DatabaseDeleteQueue: Sendable {
    /// The name of the saved queue in the database folder.
    static let savedQueueName = "DeleteQueueFile.plist"

    /// The files waiting; saving and taking them happen under the same lock.
    private let queued = Mutex<[String: [String]]>([:])
    /// Held while a batch is deleted.
    private let deleting = NSLock()
    /// Held while a saved queue is read and written again, which a batch and
    /// those that save the queue meanwhile do. Taken after `deleting`, if both.
    private let journal = NSLock()
    /// Quitting asked the deletion to stop: no file more leaves the disk.
    private let stopping = Atomic<Bool>(false)
    /// The files of the sends that are not over, asked from any thread.
    let filesBeingSent: @Sendable () -> Set<String>

    init(filesBeingSent: @escaping @Sendable () -> Set<String> = { [] }) {
        self.filesBeingSent = filesBeingSent
    }

    /// Queues a file for deletion; from any thread. Nothing without a folder.
    func add(_ file: String, in folder: String?) {
        guard let folder else { return }
        queued.withLock { $0[folder, default: []].append(file) }
    }

    /// How many files wait.
    var count: Int {
        queued.withLock { $0.values.reduce(0) { $0 + $1.count } }
    }

    /// Saves the files still queued, each in the folder of its database, with
    /// those of a former saved queue there. Nothing is written when none wait.
    /// It does not wait for a batch in progress; the files then stay queued
    /// too, for the batch after it.
    func save(in folder: String?) {
        let idle = deleting.try()
        defer { if idle { deleting.unlock() } }
        _ = saveBatches(keepingQueued: !idle)
    }

    /// Ends the deletion for good, as the application quits: a batch in
    /// progress stops at its next file, and what it has left is in the saved
    /// queue, for the next launch. Waits for it until `deadline`; whether it
    /// stopped. Not from the main thread, which the deleting one may need.
    func stop(before deadline: Date) -> Bool {
        stopping.store(true, ordering: .relaxed)
        guard deleting.lock(before: deadline) else { return false }
        deleting.unlock()
        return true
    }

    /// Waits for a batch in progress to end.
    func waitForBatch() {
        deleting.withLock {}
    }

    /// Takes back into the queue a saved queue left in `folder`, unless a
    /// batch is being deleted, which takes it itself.
    func takeBackSavedQueue(in folder: String?) {
        guard deleting.try() else { return }
        defer { deleting.unlock() }
        if let folder, let old = savedFiles(in: folder), !old.isEmpty {
            queued.withLock {
                let known = Set($0[folder] ?? [])
                $0[folder, default: []].append(contentsOf: old.filter { !known.contains($0) })
            }
        }
    }

    /// Starts deleting what is queued on a thread of its own, unless there is
    /// nothing but files of a send, or a batch is already being deleted. `report` gets the files
    /// that could not be deleted, on the deleting thread.
    func startDeletion(in folder: @escaping @Sendable () -> String?,
                       report: @escaping @Sendable ([DeleteQueueRules.Failure]) -> Void) {
        guard count > 0 else { return }
        let sending = filesBeingSent()
        let waiting = queued.withLock { $0.values.reduce(0) { $0 + $1.count { !sending.contains($0) } } }
        guard waiting > 0, deleting.try() else { return }
        deleting.unlock()
        ActivityThread.startListed(name: NSLocalizedString("Deleting files...", comment: ""), keepsAwake: false, configure: { thread in
            thread.status = DatabaseDeleteQueue.fileCount(waiting)
            thread.progress = 0
        }) { [self] in
            deleteQueued(in: folder(), report: report)
        }
    }

    /// All the files of `folder` whose deletion is still to be done, those of a
    /// send included: no record is to be made of them.
    func pendingFiles(in folder: String) -> Set<String> {
        // In this order: a file is in the saved queue before it leaves the other.
        let files = queued.withLock { $0[folder] ?? [] }
        return Set(files).union(savedFiles(in: folder) ?? [])
    }

    /// The files of `folder` that wait, in the queue or in the saved one, where
    /// those of a batch in progress are: some of them may have left the disk. None
    /// while the saved queue cannot be read, which keeps them all on the disk, and
    /// not those of a send, which stay for as long as it lasts.
    func waitingFiles(in folder: String) -> Set<String> {
        // In this order: a file is in the saved queue before it leaves the other.
        let files = queued.withLock { $0[folder] ?? [] }
        guard let saved = savedFiles(in: folder) else { return [] }
        return Set(files).union(saved).subtracting(filesBeingSent())
    }

    /// Deletes what is queued now, on the calling thread, after a batch in
    /// progress, and waits for a batch that starts meanwhile. The queue saved in
    /// `folder` too, which a batch that was cancelled leaves.
    func deleteNow(in folder: String?, report: @escaping @Sendable ([DeleteQueueRules.Failure]) -> Void) {
        waitForBatch()
        deleteQueued(in: folder, report: report)
        waitForBatch()
    }

    /// Deletes the queued files, saving the queue first: a cancelled thread
    /// leaves it for later, as quitting does. Then removes the folders left empty.
    func deleteQueued(in folder: String?, report: @Sendable ([DeleteQueueRules.Failure]) -> Void) {
        deleting.lock()
        defer { deleting.unlock() }
        for (owner, paths) in saveBatches(including: folder) {
            if Thread.current.isCancelled || stopping.load(ordering: .relaxed) { break }
            deleteBatch(paths, in: owner, report: report)
        }
    }

    private func deleteBatch(_ paths: [String], in folder: String, report: @Sendable ([DeleteQueueRules.Failure]) -> Void) {
        autoreleasepool {

            let thread = Thread.current
            var deleted = 0
            var failures: [DeleteQueueRules.Failure] = []
            var lastReport: TimeInterval = 0
            guard let spared = IndexedDataFiles.stillNamed(among: paths, inDatabaseAt: folder) else {
                NSLog("delete Queue: the index could not be asked which of the %d files its records still name", Int32(paths.count))
                return
            }
            if !spared.isEmpty {
                NSLog("delete Queue: %d of %d files stay on the disk: records of the index still name them", Int32(spared.count), Int32(paths.count))
            }
            let sending = filesBeingSent()
            let held = sending.isEmpty ? [] : paths.filter { sending.contains($0) && !spared.contains($0) }
            for file in paths {
                // The queue is saved: what is left goes at the next launch.
                if stopping.load(ordering: .relaxed) { break }
                // unlink(2), faster than the file manager.
                if !spared.contains(file), !sending.contains(file), let failure = DeleteQueueRules.deleteFile(file) { failures.append(failure) }
                if Date.timeIntervalSinceReferenceDate - lastReport > 1 {
                    lastReport = Date.timeIntervalSinceReferenceDate
                    thread.progress = CGFloat(Float(deleted) / Float(paths.count))
                    thread.status = DatabaseDeleteQueue.fileCount(paths.count - deleted)
                    // The queue is saved: a cancelled deletion goes on later.
                    if thread.isCancelled { break }
                }
                deleted += 1
            }
            thread.progress = CGFloat(Float(deleted) / Float(paths.count))
            thread.status = DatabaseDeleteQueue.fileCount(paths.count - deleted)

            let stopped = deleted < paths.count
            if !thread.isCancelled, !stopped {
                if !held.isEmpty {
                    // For the batch after the send, or for the next launch.
                    NSLog("delete Queue: %d of %d files stay on the disk until they were sent", Int32(held.count), Int32(paths.count))
                    queued.withLock { $0[folder, default: []].append(contentsOf: held) }
                }
                takeOutOfSavedQueue(paths, in: folder)
            }

            if !failures.isEmpty {
                NSLog("delete Queue: %d of %d files could not be deleted", Int32(failures.count), Int32(paths.count))
                for failure in failures {
                    NSLog("delete Queue: could not delete %@: %@", failure.path, failure.reason)
                }
                report(failures)
            }

            // Not while the application quits: the batch that ends this one cleans them.
            if stopped, stopping.load(ordering: .relaxed) { return }
            thread.status = NSLocalizedString("Cleaning database folders...", comment: "")
            thread.progress = -1
            DeleteQueueRules.removeEmptyFolders(DeleteQueueRules.parentFolders(of: Array(paths.prefix(deleted + (deleted < paths.count ? 1 : 0)))))
            NSLog("delete Queue end")
        }
    }

    // MARK: The saved queue

    /// The saved queue of `folder`; nil without a folder.
    private static func savedQueuePath(in folder: String?) -> String? {
        guard let folder else { return nil }
        return (folder as NSString).appendingPathComponent(savedQueueName)
    }

    /// Missing means empty. An unreadable queue must never be overwritten.
    private func savedFiles(in folder: String) -> [String]? {
        guard let path = DatabaseDeleteQueue.savedQueuePath(in: folder), FileManager.default.fileExists(atPath: path) else { return [] }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let old = try? PropertyListDecoder().decode([String].self, from: data),
              old.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else {
            NSLog("---- saved delete queue could not be read; preserving it")
            return nil
        }
        return old
    }

    /// The files of a batch leave the saved queue of `folder`, but those queued
    /// again meanwhile, which another batch looks at. What was queued and
    /// saved while the batch was deleted stays there.
    private func takeOutOfSavedQueue(_ batch: [String], in folder: String) {
        journal.withLock {
            guard let path = Self.savedQueuePath(in: folder), let saved = savedFiles(in: folder), !saved.isEmpty else { return }
            let ended = Set(batch).subtracting(queued.withLock { $0[folder] ?? [] })
            let left = saved.filter { !ended.contains($0) }
            guard !left.isEmpty else {
                try? FileManager.default.removeItem(atPath: path)
                return
            }
            try? PropertyListSerialization.data(fromPropertyList: left, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    /// Keep the previous file until its replacement has committed, and the
    /// requests in memory until then too: a failure leaves them there, and
    /// `waitingFiles(in:)` misses none meanwhile. With `keepingQueued`, for one
    /// that is not deleting them and cannot wait for who is, they stay there
    /// anyway: the batch in progress takes its files out of the saved queue
    /// when it ends, and one of them may have been queued again.
    private func saveBatches(including folder: String? = nil, keepingQueued: Bool = false) -> [String: [String]] {
        journal.lock()
        defer { journal.unlock() }
        var pending = queued.withLock { $0 }
        if let folder, pending[folder] == nil { pending[folder] = [] }
        var saved: [String: [String]] = [:]
        for (owner, files) in pending {
            guard let old = savedFiles(in: owner), let path = Self.savedQueuePath(in: owner) else { continue }
            var seen = Set<String>()
            let all = (old + files).filter { seen.insert($0).inserted }
            guard !all.isEmpty else { continue }
            do {
                if old != all {
                    let data = try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                }
                saved[owner] = all
                if keepingQueued { continue }
                // Files are only added meanwhile, after these.
                queued.withLock { batches in
                    let added = Array((batches[owner] ?? []).dropFirst(files.count))
                    batches[owner] = added.isEmpty ? nil : added
                }
            } catch {
                NSLog("---- could not persist pending deletions (%ld)", (error as NSError).code)
            }
        }
        return saved
    }

    /// "1 file", "3 files", in the user's language.
    private static func fileCount(_ count: Int) -> String {
        BrowserObjC.singularPlural(count, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))
    }
}

/// The files that the records of an index name.
enum IndexedDataFiles {
    /// The data folder of `database` as the paths of its images have it, before
    /// any link in it is followed, which `dataDirPath()` does.
    static func dataFolderAsNamed(of database: DicomDatabase) -> String? {
        (database.dataBaseDirPath as NSString?)?.appendingPathComponent("DATABASE.noindex")
    }

    /// Those of `files` that a record of the index of the database in
    /// `folder` names; nil when the index cannot be asked now: no database is
    /// open for the folder, or its index is closed, as during a rebuild.
    ///
    /// The names of the whole batch go in one request for those that are
    /// numbers and one for the others, on a context of its own, so any thread
    /// may ask: the column of the numbers has no index, and a request for
    /// each file would read the whole table for each.
    static func stillNamed(among files: [String], inDatabaseAt folder: String?) -> Set<String>? {
        guard let folder, let database = DicomDatabase.existingDatabase(atPath: folder),
              let coordinator = database.managedObjectContext?.persistentStoreCoordinator, !coordinator.persistentStores.isEmpty,
              let entity = coordinator.managedObjectModel.entitiesByName["Image"], let name = entity.name,
              entity.attributesByName["pathNumber"] != nil, entity.attributesByName["pathString"] != nil else { return nil }
        let reader = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        reader.persistentStoreCoordinator = coordinator
        reader.undoManager = nil
        let dataFolder = database.dataDirPath(), link = dataFolderAsNamed(of: database)

        return reader.performAndWait { () -> Set<String>? in
            var asked = true
            /// The values of `key` that records have, among `values`.
            func recorded<Value: Hashable>(_ key: String, among values: [Value]) -> [Value] {
                var found: [Value] = []
                for start in stride(from: 0, to: values.count, by: 50_000) {
                    let request = NSFetchRequest<NSFetchRequestResult>(entityName: name)
                    request.resultType = .dictionaryResultType
                    request.returnsDistinctResults = true
                    request.propertiesToFetch = [key]
                    request.predicate = NSPredicate(format: "%K IN %@", key, Array(values[start..<min(start + 50_000, values.count)]))
                    guard let rows = (try? reader.fetch(request)) as? [[String: Any]] else {
                        asked = false
                        return found
                    }
                    found += rows.compactMap { $0[key] as? Value }
                }
                return found
            }
            let spared = DeleteQueueRules.spared(files, dataFolder: dataFolder, linkedAs: link) { names in
                var numbers: [Int64] = [], strings: [String] = []
                for indexName in names {
                    switch indexName {
                    case .number(let number): numbers.append(number)
                    case .name(let string), .path(let string): strings.append(string)
                    }
                }
                return Set(recorded("pathNumber", among: numbers).map { .number($0) }
                           + recorded("pathString", among: strings).map { $0.hasPrefix("/") ? .path($0) : .name($0) })
            }
            return asked ? spared : nil
        }
    }
}
