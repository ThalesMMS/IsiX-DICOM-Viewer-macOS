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

// The versions of the SRs of the app - a report, the ROIs of an image, the
// windows of a study - that an import brings to a database that has another one.

extension DicomFileIndexer {

    /// Whether the file being read is an SR of the app older than the version of it
    /// `study` has. It is not imported (indexImages), so nothing it says of the
    /// study or of its series is taken either: it was written before what was
    /// corrected here since.
    func isOlderOwnReport(_ curDict: NSMutableDictionary, in study: DicomStudy?, cursor: DicomDatabaseImportCursor, dataDirPath: String?) -> Bool {
        guard cursor.comparesVersion, let seriesID = curDict.object(forKey: "seriesID") as? String,
              let SOPUID = curDict.object(forKey: "SOPUID") as? String else { return false }
        let key = DicomDatabaseImportImageKey(sopInstanceUID: SOPUID, frame: 0)
        let series = (study?.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }.filter { $0.seriesInstanceUID == seriesID }
        guard let row = series.lazy.compactMap({ imageRows(of: $0, cursor: cursor)[key] }).first
                ?? rowOfAnotherVersion(curDict, in: series, cursor: cursor) else { return false }
        let stored = DicomImage.completePath(forLocalPath: row.path(), directory: database.dataBaseDirPath)
        let local = DatabaseCopyRule.isManagedFile(cursor.newFile, in: dataDirPath)
        return !DatabaseCopyRule.keepsStoredCopy(stored, whenManagedFileArrives: local, in: dataDirPath) &&
            ownReportArrival(over: stored, seriesDescription: curDict.object(forKey: "seriesDescription") as? String, cursor: cursor) == .keepsStored
    }

    /// The row of another version of the report, or of the ROIs of an image, being
    /// read: each is an instance of its own, and the study has one of them. Looked
    /// for once no row has the instance itself.
    func rowOfAnotherVersion(_ curDict: NSMutableDictionary, in series: [DicomSeries], cursor: DicomDatabaseImportCursor) -> DicomImage? {
        guard let kind = OwnReportKind(seriesDescription: curDict.object(forKey: "seriesDescription") as? String), kind.renewsInstance,
              let newFile = cursor.newFile else { return nil }
        // The ROIs of an image say which one, and their row too (indexImages).
        let referenced = curDict.object(forKey: "referencedSOPInstanceUID") as? String
        let rows = series.flatMap { imageRows(of: $0, cursor: cursor).values }.filter { kind == .report || $0.comment == referenced }
        guard !rows.isEmpty, let lineage = SRAnnotation.lineage(ofFileAtPath: newFile) else { return nil }
        let replaced = rows.first { row in
            guard let instance: String = row.sopInstanceUID() else { return false }
            return lineage.replaced.contains(instance)
        }
        return replaced ?? rows.first { row in
            guard let stored = DicomImage.completePath(forLocalPath: row.path(), directory: database.dataBaseDirPath) else { return false }
            return SRAnnotation.lineage(ofFileAtPath: stored)?.isSameReport(as: lineage) ?? false
        }
    }

    /// What becomes of an SR of the app when the file being read brings a version of it and
    /// `stored` is the file of its row. An exam that left before an edit and comes
    /// back brings the version before it: a report and ROIs say which ones they take
    /// the place of, and the dates tell the others, which are of one instance, or
    /// two made of one on two computers. A rebuild reads the files of one instance
    /// as they are. The study, the series and the image ask; the files are read once.
    func ownReportArrival(over stored: String?, seriesDescription: String?, cursor: DicomDatabaseImportCursor) -> OwnReportArrival {
        guard let kind = OwnReportKind(seriesDescription: seriesDescription),
              let newFile = cursor.newFile, let stored, stored != newFile, DicomDatabaseObjC.fileExists(stored) else { return .replaces }
        if let known = cursor.ownReportArrivals[stored] { return known }
        let received = kind.renewsInstance ? SRAnnotation.lineage(ofFileAtPath: newFile) : nil
        let existing = received == nil ? nil : SRAnnotation.lineage(ofFileAtPath: stored)
        let arrival: OwnReportArrival
        if let received, let existing, let known = received.arrival(over: existing) {
            arrival = known
        } else if rebuilding, received?.instance == existing?.instance {
            arrival = .replaces
        } else {
            arrival = OwnReportArrival.decide(kind, received: SRAnnotation.version(ofFileAtPath: newFile), stored: SRAnnotation.version(ofFileAtPath: stored)) {
                SRAnnotation.haveSameDocument(newFile, stored)
            }
        }
        cursor.ownReportArrivals[stored] = arrival
        if let received, let existing, received.instance != existing.instance {
            // The retrieves that are to bring both from a node are told that one is all the index will have.
            let kept = arrival == .keepsStored ? existing : received, other = arrival == .keepsStored ? received : existing
            NotificationCenter.default.post(name: Notification.Name("HorosOwnReportVersionKept"), object: nil,
                                            userInfo: ["uid": other.instance, "version": kept.instance])
        }
        return arrival
    }

    /// What tells the user that `study` had a report edited here when an SR brought
    /// another version of it, with the path of the copy of the earlier one.
    func tellingOfOtherReport(of study: DicomStudy?) -> (String) -> Void {
        let name: String? = study?.name, date: Date? = study?.date, feedback = feedback
        return { feedback.alertOtherReport(keptAt: $0, patient: name ?? "", studyDate: date) }
    }

    /// Copies the SR of a report another version takes the row of, and which may
    /// be the only one with its document, to the folder of recovered reports of
    /// this database. In the data folder no row would name it: deleting the
    /// study would leave it there, and a rebuild would bring the study back with
    /// it alone. Answers whether the copy is made, without which the file stays
    /// where it is; an import that is not saved takes the copy away.
    func setAsideReport(_ stored: String) -> Bool {
        let folder = ((database.baseDirPath ?? "") as NSString).appendingPathComponent(RecoveredReport.folderName)
        do {
            let copy = try RecoveredReport.keep(stored, in: folder)
            (database.managedObjectContext as? N2ManagedObjectContext)?.perform(afterDiscardingChanges: { try? FileManager.default.removeItem(atPath: copy) })
            NSLog("--- a report SR was replaced by a version that nothing says is newer; the former one, %@, is kept as %@",
                  (stored as NSString).lastPathComponent, copy)
            return true
        } catch {
            NSLog("--- a report SR was replaced by a version that nothing says is newer; the former one stays as %@, as it could not be copied to %@: %@",
                  stored, folder, error.localizedDescription)
            return false
        }
    }
}
