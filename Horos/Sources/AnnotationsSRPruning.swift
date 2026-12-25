//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Foundation
import IsiXDatabase
import IsiXDICOMFile
import Synchronization

/// Puts a study's new annotations SR in the database and takes the earlier ones
/// out, which AnnotationsSRSuccession picks.
///
/// The earlier rows are deleted as any image is: through their context, whose
/// successful save hands their files to the browser's delete queue
/// (DicomImage.validateForDelete), never by removing a file here. That runs
/// after the new SR is in the database, on a private queue of its own and
/// inside the database's writer gate: an annotations SR can be written in the
/// middle of an import (a study an import puts in an album), whose rows must
/// not go while it still holds them, and the main thread must not wait for an
/// import to end.
enum AnnotationsSRPruning {
    /// Indexes `path`, the annotations SR just written, in `database`, in the
    /// queue of that database's context. Once it is in and `written` says the
    /// file was written, the earlier annotations SRs of its study go.
    static func index(_ path: String?, written: Bool, in database: DicomDatabase?) {
        guard let database, let path else { return }
        var added: [Any]?
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            added = DatabaseIngest.process.index([path], preset: .generatedQuiet, in: database)
        }
        guard written, let image = added?.lazy.compactMap({ $0 as? NSManagedObjectID }).first else { return }
        removeEarlier(than: [image], in: database)
    }

    /// Once `database` has indexed `added`, the annotations SRs among them
    /// take the place of the earlier ones of their studies, as one written
    /// here does. A shared database's client writes the annotations SR of a
    /// study it shows and sends it to the server, which indexes it with the
    /// other files of the upload: the client removes the earlier ones only
    /// from its copy of the index, which the next update replaces, and the
    /// protocol has no request that removes an image, so only the server can
    /// remove them. The other images of `added` change nothing.
    static func removeEarlier(than added: [Any]?, in database: DicomDatabase) {
        let images = (added ?? []).compactMap { $0 as? NSManagedObjectID }.filter { !$0.isTemporaryID }
        guard !images.isEmpty, let worker = database.privateQueueIndependentDatabase() as? DicomDatabase,
              let context = worker.managedObjectContext else { return }
        let job = UncheckedSendableBox((database: worker, images: images))
        context.perform { removeSuperseded(by: job.value.images, in: job.value.database) }
    }

    // MARK: What a client of the shared database sends

    /// The files a client made, while they are indexed.
    private static let uploading = Mutex<Set<String>>([])

    /// Runs `index`, which indexes `paths`, files a client of the shared
    /// database made. An annotations SR among them has all that the client's
    /// copy of the index says of the study, which can be older than what the
    /// index here does: the study takes from it what the edit changed alone,
    /// when the SR says what that was (AnnotationsSRContents.changesKey).
    static func indexingUpload<T>(_ paths: [String], _ index: () throws -> T) rethrows -> T {
        let files = paths.map(canonical)
        uploading.withLock { $0.formUnion(files) }
        defer { uploading.withLock { $0.subtract(files) } }
        return try index()
    }

    /// Whether the file at `path` is one of those.
    static func isUploading(_ path: String) -> Bool {
        let file = canonical(path)
        return uploading.withLock { $0.contains(file) }
    }

    private static func canonical(_ path: String) -> String { ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath }

    /// Once `added`, what a client sent, is indexed and answered: a study that
    /// took from its annotations SR what changed alone gets one with all it has
    /// now, which is what an export or a rebuild reads. The earlier ones go. Not
    /// before the answer, which reads the images added, that SR with them.
    static func settleUpload(_ added: [Any]?, in database: DicomDatabase) {
        N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
            for case let image as DicomImage in database.objects(withIDs: added) ?? [] {
                guard let series = image.series, isAnnotations(series), let path = image.completePath(),
                      SRAnnotation(contentsOfFile: path)?.annotations()?[AnnotationsSRContents.changesKey] != nil else { continue }
                series.study?.archiveAnnotationsAsDICOMSR()
            }
        }
        removeEarlier(than: added, in: database)
    }

    static func isAnnotations(_ series: DicomSeries) -> Bool {
        AnnotationsSRSuccession.isAnnotationsSeries(id: series.id?.int32Value, name: series.name,
                                                    isStructuredReport: DICOMSOPClass.isStructuredReport(series.seriesSOPClassUID))
    }

    // MARK: The removal

    /// In the queue of `database`'s context: deletes the annotations SRs that
    /// the ones of `written` make obsolete, and saves.
    private static func removeSuperseded(by written: [NSManagedObjectID], in database: DicomDatabase) {
        guard let context = database.managedObjectContext else { return }
        database.databaseWriterGate.withExclusiveWrite {
            // A rebuild of the index that went first leaves this context over the former file.
            if database.databaseWriterGate.isRetired(context.persistentStoreCoordinator) { return }
            if let raised = HorosObjCException.caught({ for image in written { remove(supersededBy: image, in: context) } }) {
                DicomDatabaseObjC.log(raised, stack: true, "AnnotationsSRPruning.removeSuperseded")
                context.rollback()
            }
        }
    }

    /// The annotations SRs of `study`, as the rule reads them, and their images.
    static func rows(of study: DicomStudy) -> (rows: [AnnotationsSRSuccession.Row<NSManagedObjectID>], images: [NSManagedObjectID: DicomImage]) {
        var rows: [AnnotationsSRSuccession.Row<NSManagedObjectID>] = []
        var images: [NSManagedObjectID: DicomImage] = [:]
        for case let series as DicomSeries in study.series ?? [] where isAnnotations(series) {
            for case let member as DicomImage in series.images ?? [] {
                images[member.objectID] = member
                rows.append(.init(id: member.objectID, seriesID: series.id?.int32Value, seriesName: series.name, isStructuredReport: true,
                                  path: member.completePath(), date: member.date, pathNumber: member.pathNumber?.int64Value))
            }
        }
        return (rows, images)
    }

    private static func remove(supersededBy written: NSManagedObjectID, in context: NSManagedObjectContext) {
        // An image of another series, which an upload brings with the SR: its study is not read.
        guard let image = (try? context.existingObject(with: written)) as? DicomImage, let series = image.series,
              isAnnotations(series), let study = series.study else { return }

        let (rows, images) = Self.rows(of: study)
        let leaving = Set(AnnotationsSRSuccession.supersededOnceIndexed(written, among: rows))
        guard !leaving.isEmpty else { return }

        var emptied: Set<DicomSeries> = []
        for id in leaving {
            guard let member = images[id] else { continue }
            if let series = member.series,
               (series.images ?? []).allSatisfy({ ($0 as? NSManagedObject).map { leaving.contains($0.objectID) } ?? false }) {
                emptied.insert(series)
            }
            context.delete(member)
        }
        // An annotations series left with no image (a second one, from another machine, or the new SR's when a
        // later one was already there) goes with its images.
        for series in emptied { context.delete(series) }

        do {
            try context.save()
            NSLog("---- annotations SR: %d earlier SR(s) of the study removed", Int32(leaving.count))
        } catch {
            NSLog("---- annotations SR: the earlier SRs of the study could not be removed: %@", (error as NSError).localizedDescription)
            context.rollback()
        }
    }
}
