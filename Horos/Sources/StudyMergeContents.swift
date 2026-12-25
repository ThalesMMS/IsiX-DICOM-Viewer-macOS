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
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXDatabase

/// What a merge keeps of the studies that go, besides their series: the report,
/// the lock, the state, the note, the comments and the albums, which are the
/// study's and would be deleted with it. The rules are IsiXDatabase's StudyMerge.
///
/// A study has one report, archived in one structured report that the next
/// archive writes over. So one report stays, with its archive, and each of the
/// others becomes a DICOM PDF series before anything is merged; its archive is
/// not brought, or it would be taken for the archive of the report that stays.
@MainActor final class StudyMergeContents {
    private let database: DicomDatabase
    private let destination: DicomStudy
    private let merging: [DicomStudy]
    /// The study whose report stays; nil when none has one.
    let reportOwner: DicomStudy?
    /// The reports that become a PDF series of their study: the study's own, or
    /// an older one that only `archive` holds.
    let reportsInSeries: [(study: DicomStudy, archive: DicomImage?)]
    /// The images of the PDF series made so far.
    private var reportPDFs: [DicomImage] = []
    /// Whether the study took something its annotations SR records.
    private var changedAnnotations = false

    init(database: DicomDatabase, destination: DicomStudy, merging: [DicomStudy]) {
        self.database = database
        self.destination = destination
        self.merging = merging
        let studies = [destination] + merging
        let reports = studies.map { Self.report(of: $0, in: database) }
        let owner = StudyMerge.keptReport(reports).map { studies[$0] }
        let kept = owner.flatMap(Self.storedReport)
        reportOwner = owner
        // Studies of one order were once given one document: it is one report.
        let own = StudyMerge.reportsInSeries(reports).map { studies[$0] }.filter {
            let report = Self.storedReport(of: $0)
            return report == nil || report != kept
        }
        // The whole series of the archive is left behind when another report stays.
        let older = owner == nil ? [] : studies.filter { $0 !== owner }.flatMap { study in Self.olderArchives(of: study).map { (study, $0) } }
        reportsInSeries = own.map { ($0, nil) } + older
    }

    // MARK: The reports

    /// The report as the index stores it, a path relative to the database for a
    /// document inside it.
    private static func storedReport(of study: DicomStudy) -> String? {
        study.willAccessValue(forKey: "reportURL")
        defer { study.didAccessValue(forKey: "reportURL") }
        return study.primitiveValue(forKey: "reportURL") as? String
    }

    private static func report(of study: DicomStudy, in database: DicomDatabase) -> StudyMerge.Report {
        if ReportAttachment.isReachable(stored: storedReport(of: study), inDatabaseAt: database.baseDirPath,
                                        fileExists: FileManager.default.fileExists(atPath:)) { return .attached }
        return archivedReport(in: study.reportImage()) == nil ? .missing : .archived
    }

    /// The document, or the web address, an archive holds. Nil without one: the
    /// archive of a report that was deleted is there, and empty.
    private static func archivedReport(in image: DicomImage?) -> Data? {
        guard let path = image?.completePathResolved(), let archive = SRAnnotation(contentsOfFile: path) else { return nil }
        let report = (archive.reportURL() ?? "").isEmpty ? archive.dataEncapsulated() ?? Data() : Data(archive.reportURL().utf8)
        return report.isEmpty ? nil : report
    }

    /// The archives of other reports beside the one of the study's report, which
    /// a merge of two studies with a report used to leave in one series.
    private static func olderArchives(of study: DicomStudy) -> [DicomImage] {
        guard let latest = study.reportImage(), let images = latest.series?.images, images.count > 1 else { return [] }
        var known = [archivedReport(in: latest)]
        return images.compactMap { $0 as? DicomImage }.filter { image in
            guard image !== latest, let report = archivedReport(in: image), !known.contains(report) else { return false }
            known.append(report)
            return true
        }
    }

    /// Writes each report that does not stay as a DICOM PDF series of its own
    /// study, from which the merge brings it with the others. Asked before the
    /// merge: when one cannot be made, those made are removed and it throws.
    func putReportsInSeries() throws {
        do {
            // The conversion, the encapsulation and Core Data may raise.
            try HorosObjCException.throwing(StudyDocumentError.raised) {
                for (study, archive) in reportsInSeries { try addReportPDF(to: study, from: archive) }
            }
        } catch {
            removeReportPDFs()
            throw error
        }
    }

    private func addReportPDF(to study: DicomStudy, from archive: DicomImage?) throws {
        let folder = FileManager.default.tmpDirectoryPathInTmp() as NSString
        defer { try? FileManager.default.removeItem(atPath: folder as String) }
        let pdf = folder.appendingPathComponent("report.pdf")
        try DicomStudy.convertReport(atPath: try document(of: study, in: archive, copiedInto: folder), toPdfAtPath: pdf)

        var written: String?
        var failure: Error?
        let indexed = GeneratedSeriesImport.process.add(into: database, writing: { path in
            do {
                try study.encapsulateReportPDF(atPath: pdf, toDicomAtPath: path)
            } catch {
                failure = error
            }
            written = FileManager.default.fileExists(atPath: path) ? path : nil
            return failure == nil ? written : nil
        }, indexing: { path, database in
            DatabaseIngest.process.index([path], preset: .generatedQuiet, in: database) ?? []
        })
        let images = (database.objects(withIDs: indexed ?? []) ?? []).compactMap { $0 as? DicomImage }
        reportPDFs += images
        // A file no image names would come back with a rebuild.
        if images.isEmpty, let written { try? FileManager.default.removeItem(atPath: written) }
        if let failure { throw failure }
        guard !images.isEmpty, images.allSatisfy({ $0.series?.study === study }) else {
            throw StudyDocumentError.failed(NSLocalizedString("The DICOM PDF could not be written. The original report has been left unchanged.", comment: ""))
        }
    }

    /// The document `older` holds, or that of the report of `study`: the one it
    /// has a link to, or the one its archive holds. A text with the address of a
    /// web report.
    private func document(of study: DicomStudy, in older: DicomImage?, copiedInto folder: NSString) throws -> String? {
        func isWebAddress(_ report: String) -> Bool { report.hasPrefix("http://") || report.hasPrefix("https://") }

        let attached: String? = older == nil ? study.reportURL : nil
        var report = attached
        if !ReportAttachment.isReachable(attached, fileExists: FileManager.default.fileExists(atPath:)) {
            let archive: String? = (older ?? study.reportImage())?.completePathResolved()
            let extracted: String? = archive.flatMap { DicomDatabase.extractReportSR($0, contentDate: nil, error: nil) }
            if let extracted, !isWebAddress(extracted) {
                let copy = folder.appendingPathComponent((extracted as NSString).lastPathComponent)
                try FileManager.default.moveItem(atPath: extracted, toPath: copy)
                HorosCleanReportExtractionParent(extracted)
                return copy
            }
            // Without either, the conversion says why the document cannot be read.
            report = extracted ?? attached
        }
        guard let report, isWebAddress(report) else { return report }
        let text = folder.appendingPathComponent("report.txt")
        try report.write(toFile: text, atomically: true, encoding: .utf8)
        return text
    }

    /// Takes back the PDF series, when nothing is merged after all.
    func removeReportPDFs() {
        guard !reportPDFs.isEmpty, let context = database.managedObjectContext else { return }
        for image in reportPDFs {
            guard let series = image.series else { continue }
            let study: DicomStudy? = series.study
            context.delete(series)
            guard let study else { continue }
            study.numberOfImages = NSNumber(value: 0)
            // Filed apart from the study of the report, as the only series there.
            if !reportsInSeries.contains(where: { $0.study === study }), (study.series?.count ?? 0) == 0 { context.delete(study) }
        }
        reportPDFs = []
        _ = database.save(nil)
    }

    /// Whether `series` of `study` is the archive of a report that does not
    /// stay, which goes with the study.
    func isLeftBehind(_ series: DicomSeries, of study: DicomStudy) -> Bool {
        guard let reportOwner, reportOwner !== study else { return false }
        return StudyListCell.isReportSeries(id: series.id, name: series.name,
                                            isStructuredReport: { DICOMSOPClass.isStructuredReport(series.seriesSOPClassUID) })
    }

    /// The file at `path`, the report SR or a ROI SR of the study with `studyUID`, once it
    /// says it is of that study. A merge that changes the database only brings
    /// the SR as it is, and an SR written over stays of its study: the next archive
    /// would be indexed as the study that is gone, back in the list with the
    /// report. Nil when the file cannot be changed, and the study gets a new
    /// one; a file that cannot be read is written over.
    nonisolated static func archiveFile(_ path: String?, ofStudyWithUID studyUID: String?) -> String? {
        guard let path, let studyUID,
              let archive = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0020),
              !StudyMerge.isFile(ofStudy: archive.attributeValue(withName: "StudyInstanceUID") as? String, inStudy: studyUID) else { return path }
        return XMLController.modifyDicom([[DICOMAttributeTag(tagString: "(0020,000D)"), studyUID]], dicomFiles: [path]) ? path : nil
    }

    // MARK: The merge

    /// Gives the study that stays what the others have. Changes only the index,
    /// so that the caller saves it, or rolls it back, with the merge; the values
    /// are written without the setters, which archive the report, write the
    /// comments and the state in the files and save on their own.
    func take() {
        if let reportOwner, reportOwner !== destination {
            set(Self.storedReport(of: reportOwner), forKey: "reportURL")
            for case let series as DicomSeries in destination.series?.allObjects ?? [] where isLeftBehind(series, of: destination) {
                database.managedObjectContext?.delete(series)
            }
        }

        let own = Self.annotations(of: destination)
        let merged = StudyMerge.annotations(merging: [own] + merging.map(Self.annotations))
        if merged.isLocked != own.isLocked { destination.lockedStudy = NSNumber(value: merged.isLocked) }
        if merged.note != own.note { set(merged.note, forKey: "note") }
        if merged.state != own.state { set(NSNumber(value: merged.state), forKey: "stateText") }
        for (index, key) in ["comment", "comment2", "comment3", "comment4"].enumerated() where merged.comments[index] != own.comments[index] {
            set(merged.comments[index], forKey: key)
        }
        changedAnnotations = merged.state != own.state || merged.comments != own.comments

        for study in merging {
            for case let album as DicomAlbum in study.albums?.allObjects ?? [] where !(destination.albums?.contains(album) ?? false) {
                album.addStudiesObject(destination)
                changedAnnotations = true
            }
        }
    }

    private static func annotations(of study: DicomStudy) -> StudyMerge.Annotations {
        StudyMerge.Annotations(isLocked: study.lockedStudy?.boolValue ?? false, state: study.stateText?.int32Value ?? 0, note: study.note,
                               comments: [study.comment, study.comment2, study.comment3, study.comment4])
    }

    private func set(_ value: Any?, forKey key: String) {
        destination.willChangeValue(forKey: key)
        destination.setPrimitiveValue(value, forKey: key)
        destination.didChangeValue(forKey: key)
    }

    /// Archives the annotations of the merged study, once it is saved. The
    /// annotations SRs of the others came with their series, and the latest of
    /// them would be read for those of this study.
    func archiveAnnotations() {
        if changedAnnotations || destination.annotationsSRImage() != nil { destination.archiveAnnotationsAsDICOMSR() }
    }
}
