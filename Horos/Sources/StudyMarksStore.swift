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

/// The notes, the locks and the reports of the studies of an index
/// (IsiXDatabase's StudyMarks), read from it before a complete rebuild. The notes
/// and the locks are given here to the studies of the one it makes, the reports
/// by DatabaseReportConsistency.
enum StudyMarksStore {
    /// How many studies a request reads. What a damaged index gives before the
    /// page that cannot be read is kept.
    private static let batch = 500

    /// What was read, and whether that is all there was.
    struct Reading {
        var marks: [StudyMarks] = []
        var isWhole = true
    }

    /// The marks an index holds, on the queue of `context`. A model without one
    /// of the fields gives the others.
    static func marks(in context: NSManagedObjectContext) -> Reading {
        var reading = Reading()
        let raised = HorosObjCException.caught {
            let model = context.persistentStoreCoordinator?.managedObjectModel.entitiesByName["Study"]?.attributesByName ?? [:]
            let marked = [model["note"].map { _ in NSPredicate(format: "note != nil AND note != ''") },
                          model["reportURL"].map { _ in NSPredicate(format: "reportURL != nil AND reportURL != ''") },
                          model["lockedStudy"].map { _ in NSPredicate(format: "lockedStudy == YES") }].compactMap { $0 }
            guard !marked.isEmpty else { return }
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: marked)
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["studyInstanceUID", "patientUID", "note", "lockedStudy", "reportURL"].filter { model[$0] != nil }
            request.fetchLimit = batch
            while true {
                guard let rows = (try? context.fetch(request)) as? [[String: Any]] else {
                    reading.isWhole = false
                    return
                }
                let alone = studiesAlone(withTheUIDsOf: rows.filter { $0["reportURL"] != nil }, in: context)
                reading.marks += rows.compactMap { row in
                    let uid = row["studyInstanceUID"] as? String
                    return StudyMarks(studyInstanceUID: uid, patientUID: row["patientUID"] as? String,
                                      note: row["note"] as? String, isLocked: (row["lockedStudy"] as? NSNumber)?.boolValue ?? false,
                                      report: .init(stored: row["reportURL"] as? String, isOfTheOnlyStudy: uid.map(alone.contains) ?? false))
                }
                if rows.count < batch { return }
                request.fetchOffset += rows.count
            }
        }
        if let raised {
            DicomDatabaseObjC.log(raised, stack: true, "StudyMarksStore.marks(in:)")
            reading.isWhole = false
        }
        return reading
    }

    /// The Study Instance UIDs of `rows` that one study alone has. None when the
    /// index does not read.
    private static func studiesAlone(withTheUIDsOf rows: [[String: Any]], in context: NSManagedObjectContext) -> Set<String> {
        let uids = Set(rows.compactMap { $0["studyInstanceUID"] as? String })
        guard !uids.isEmpty else { return [] }
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
        request.predicate = NSPredicate(format: "studyInstanceUID IN %@", uids)
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["studyInstanceUID"]
        let found = ((try? context.fetch(request)) as? [[String: Any]] ?? []).compactMap { $0["studyInstanceUID"] as? String }
        return Set(Dictionary(grouping: found) { $0 }.filter { $0.value.count == 1 }.keys)
    }

    /// The marks of an index the database has not opened, read as its albums are
    /// (albumsFileEntries).
    static func marks(ofIndexAtPath path: String, models: [NSManagedObjectModel]) -> Reading {
        readIndex(atPath: path, models: models, entity: "Study", marks(in:)) ?? Reading(isWhole: false)
    }

    /// Gives the notes and the locks to the studies of `database` they are of, on
    /// the queue of its context, without a save. A study that has a note keeps it.
    /// Returns the notes and locks of studies the database does not have.
    static func restore(_ marks: [StudyMarks], in database: DicomDatabase) -> [StudyMarks] {
        var left: [StudyMarks] = []
        for start in stride(from: 0, to: marks.count, by: batch) {
            let some = marks[start..<min(start + batch, marks.count)]
            let predicate = NSPredicate(format: "studyInstanceUID IN %@", some.map(\.studyInstanceUID))
            let studies = (database.objects(forEntity: database.studyEntity(), predicate: predicate) ?? []).compactMap { $0 as? DicomStudy }
            for mark in some {
                let found = studies.filter { mark.areOf(studyInstanceUID: $0.studyInstanceUID, patientUID: $0.patientUID) }
                if found.isEmpty, mark.note != nil || mark.isLocked { left.append(mark) }
                for study in found {
                    if let note = mark.note, (study.note ?? "").isEmpty { study.note = note }
                    if mark.isLocked { study.lockedStudy = true }
                }
            }
        }
        return left
    }
}
