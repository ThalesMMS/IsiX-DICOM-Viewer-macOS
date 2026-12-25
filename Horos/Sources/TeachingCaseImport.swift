//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData
import IsiXDatabase
import IsiXDICOMFile

/// One unit of work is a database series, even when multiple frames share a file.
/// Keep source objects in the main context for the lifetime of this operation only.
@MainActor enum TeachingCaseImport {
    private typealias Links = TeachingCaseLinks<DicomStudy, DicomSeries>
    enum Eligibility { case image, document, refused }
    struct Input {
        let image: DicomImage
        let identity: TeachingFileProtection.Identity?
    }
    struct Row {
        let study: Int
        let series: DicomSeries
        let files: [String: Input]
        var eligibility: Eligibility
        let fileCount: Int
        /// Refused because the copies could not keep the image orientation.
        let losesOrientation: Bool
        /// The images have SUV, and the copies cannot have it.
        var losesSUV: Bool
        /// The series that the import would file the copies in.
        let copyKey: String?
        /// Refused because its copies and those of another row would be one series.
        var joinsAnother = false
    }
    struct Selection {
        let subjects: [TeachingCasePlan.Subject]
        let rows: [Row]
        let canExpand: Bool
    }
    struct Choice {
        let subjects: [TeachingCasePlan.Subject]
        let labels: [String]
        let patients: [Int]
        let rows: [Row]
        let included: IndexSet
        let preserveAge: Bool
        let preserveWeight: Bool
    }

    private enum Failure: Error { case stale, staging, cancelled }

    /// Capture the actual rows while the browser has focus. The ordinary image
    /// list filters documents and cannot distinguish a study from a single series.
    static func scope(in browser: BrowserController, thumbnails: Bool) -> [NSManagedObject] {
        guard let database = browser.database, database.isLocal(), !database.isReadOnly else { return [] }
        if thumbnails {
            return (browser.horos_oMatrix?.selectedCells ?? []).compactMap { cell in
                guard cell.isEnabled else { return nil }
                return ViewerOpener.thumbnailRow(cell, of: browser.horos_matrixViewArray) as? NSManagedObject
            }
        }
        guard let outline = browser.horos_databaseOutline else { return [] }
        return outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? NSManagedObject }
    }

    static func run(_ scope: [NSManagedObject], in browser: BrowserController) {
        guard let database = browser.database, database.isLocal(), !database.isReadOnly,
              let context = database.managedObjectContext else { return }
        DicomFile.setDefaults()
        let settings = DicomFile.importSettings.settings
        guard settings.usePatientIDForUID || settings.usePatientNameForUID else {
            let warning = NSAlert()
            warning.messageText = NSLocalizedString("Include the patient name or ID in database matching before creating teaching cases.", comment: "")
            warning.runModal()
            return
        }
        do {
            let reservations = try reservations(in: context)
            let preview = TeachingCasePreview(reservations: reservations)
            guard let choice = try preview.choose({ try selection(scope, context: context, expand: $0) }),
                  browser.database === database,
                  database.managedObjectContext === context else { return }
            let reserved = try self.reservations(in: context)
            guard !choice.labels.contains(where: { !$0.isEmpty && reserved.contains($0) }) else { throw Failure.stale }
            let summary = execute(choice, in: database, browser: browser)
            if browser.database === database {
                browser.outlineViewRefresh()
                browser.refreshAlbums()
            }
            TeachingCasePreview.report(summary)
        } catch Failure.cancelled {
            return
        } catch {
            let warning = NSAlert()
            warning.messageText = NSLocalizedString("Check the selection and case numbers, then try again.", comment: "")
            warning.runModal()
        }
    }

    private static func reservations(in context: NSManagedObjectContext) throws -> TeachingCasePlan.Reservations {
        let request = NSFetchRequest<NSDictionary>(entityName: "Study")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["name", "patientID"]
        request.includesPendingChanges = false
        var values = try context.fetch(request).flatMap { [$0["name"] as? String, $0["patientID"] as? String].compactMap { $0 } }
        for case let study as DicomStudy in context.insertedObjects.union(context.updatedObjects) where !study.isDeleted {
            values += [study.name, study.patientID].compactMap { $0 }
        }
        return .init(values)
    }

    static func subject(_ study: DicomStudy) -> TeachingCasePlan.Subject {
        TeachingCasePlan.Subject(patientID: study.patientID, patientUID: study.patientUID,
                                 name: study.name, birth: study.dateOfBirth)
    }

    private static func selection(_ scope: [NSManagedObject], context: NSManagedObjectContext, expand: Bool) throws -> Selection {
        var studies = [DicomStudy]()
        var series = Set<DicomSeries>()
        var images = Set<DicomImage>()
        var whole = Set<DicomStudy>()
        for item in scope {
            guard !item.isDeleted, item.managedObjectContext === context else { throw Failure.stale }
            let study: DicomStudy?
            if let source = item as? DicomStudy {
                whole.insert(source)
                study = source
            } else if let source = item as? DicomSeries {
                series.insert(source)
                study = source.study
            } else if let source = item as? DicomImage {
                images.insert(source)
                study = source.series?.study
            } else {
                continue
            }
            guard let study else { throw Failure.stale }
            if !studies.contains(study) { studies.append(study) }
        }
        guard !studies.isEmpty else { throw Failure.stale }
        let wait = Wait(string: NSLocalizedString("Checking teaching cases…", comment: ""))
        wait?.setCancel(true)
        wait?.showWindow(nil)
        defer { wait?.close() }
        var rows = [Row]()
        let subjects = studies.map { subject($0) }
        for (index, study) in studies.enumerated() {
            let ordered = (study.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }.sorted {
                ($0.id?.intValue ?? 0, $0.objectID.uriRepresentation().absoluteString)
                    < ($1.id?.intValue ?? 0, $1.objectID.uriRepresentation().absoluteString)
            }
            for item in ordered where !item.isDeleted {
                let all = (item.images ?? []).compactMap { $0 as? DicomImage }.filter { !$0.isDeleted }
                guard !all.isEmpty else { continue }
                let selected = expand || whole.contains(study) || series.contains(item) ? all : all.filter { images.contains($0) }
                guard !selected.isEmpty else { continue }
                let row = try row(for: selected, study: index, series: item, wait: wait)
                rows.append(row)
            }
        }
        guard !rows.isEmpty else { throw Failure.stale }
        for index in TeachingCaseSeries.joined(rows.map { ($0.study, $0.copyKey) }) {
            rows[index].eligibility = .refused
            rows[index].joinsAnother = true
            rows[index].losesSUV = false
        }
        return Selection(subjects: subjects, rows: rows, canExpand: whole.count < studies.count)
    }

    private static func identity(of image: DicomImage) -> TeachingFileProtection.Identity? {
        guard let series = image.series, let studyUID = series.study?.studyInstanceUID,
              let seriesUID = series.seriesDICOMUID, let instanceUID = image.sopInstanceUID() else { return nil }
        return .init(study: studyUID, series: seriesUID, instance: instanceUID)
    }

    private static func row(for images: [DicomImage], study: Int, series: DicomSeries, wait: Wait?) throws -> Row {
        var files = [String: Input]()
        var missing = 0
        var inconsistent = false
        for image in images {
            guard let path = image.completePath(), !path.isEmpty else {
                missing += 1
                continue
            }
            let input = Input(image: image, identity: identity(of: image))
            if let prior = files[path], prior.identity != input.identity { inconsistent = true }
            files[path] = input
        }
        var imageCount = 0, documentCount = 0
        var losesOrientation = false, losesSUV = false
        for (path, input) in files {
            if wait?.pollCancellation() == true { throw Failure.cancelled }
            guard input.image.fileType() == "DICOM" else { continue }
            switch TeachingFileProtection.classify(source: path, expected: input.identity) {
            case .image: if input.identity != nil { imageCount += 1 }
            case .imageWithoutSUV:
                losesSUV = true
                if input.identity != nil { imageCount += 1 }
            case .document: documentCount += 1
            case .withoutOrientation: losesOrientation = true
            case .refused: break
            }
        }
        let total = files.count + missing
        let eligibility: Eligibility = imageCount == total && !inconsistent ? .image : (documentCount == total ? .document : .refused)
        // The files of a row have one key in the database: one of them tells
        // the key of the copies.
        let copyKey = eligibility == .image ? files.keys.min().flatMap {
            TeachingFileProtection.seriesKeyOfCopy(source: $0, sourceKey: series.seriesInstanceUID,
                                                   settings: DicomFile.importSettings.settings)
        } : nil
        return Row(study: study, series: series, files: files, eligibility: eligibility, fileCount: total,
                   losesOrientation: losesOrientation, losesSUV: losesSUV && eligibility == .image, copyKey: copyKey)
    }

    private static func execute(_ choice: Choice, in database: DicomDatabase, browser: BrowserController) -> TeachingCaseSummary {
        var summary = TeachingCaseSummary()
        var policies = [String: TeachingFileProtection]()
        var links = Links()
        var cancelled = false
        for (index, row) in choice.rows.enumerated() {
            let key = choice.labels[row.study]
            let outcome: TeachingCaseSummary.Outcome
            var note: TeachingCaseSummary.Reason?
            if row.eligibility == .refused {
                outcome = .failed
                note = row.joinsAnother ? .joined : (row.losesOrientation ? .orientation : .verification)
            } else if !choice.included.contains(index) || row.eligibility == .document {
                outcome = .skipped
                note = row.eligibility == .document ? .document : .excluded
            } else if cancelled {
                outcome = .cancelled
            } else {
                let policy = policies[key] ?? TeachingFileProtection(caseID: key, preserveAge: choice.preserveAge,
                                                                             preserveWeight: choice.preserveWeight)
                policies[key] = policy
                do {
                    guard browser.database === database, let study = row.series.study,
                          subject(study) == choice.subjects[row.study] else { throw Failure.stale }
                    links = try autoreleasepool {
                        try copy(row, number: index, caseID: key, using: policy, to: database, links: links)
                    }
                    outcome = .imported
                } catch {
                    // Never present external error descriptions or file paths.
                    let ns = error as NSError
                    if (error as? Failure) == .cancelled || (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                        cancelled = true
                        outcome = .cancelled
                    } else {
                        outcome = .failed
                        note = (error is TeachingFileProtection.Failure || error as? Failure == .stale) ? .verification : .database
                    }
                }
            }
            summary.record(outcome, patient: choice.patients[row.study], study: row.study,
                           files: row.fileCount, note: note)
        }
        return summary
    }

    private static func copy(_ row: Row, number: Int, caseID: String, using policy: TeachingFileProtection,
                             to database: DicomDatabase, links: Links) throws -> Links {
        guard !row.series.isDeleted, row.series.managedObjectContext === database.managedObjectContext,
              let directory = HorosCreateAnonymizationStagingDirectory(NSTemporaryDirectory(), nil) else { throw Failure.staging }
        defer { try? FileManager.default.removeItem(atPath: directory) }
        var outputs = [String: String]()
        var expected = [String: (studyUID: String, seriesUID: String, instanceUID: String)]()
        let wait = Wait(string: NSLocalizedString("Creating teaching cases…", comment: ""))
        wait?.progress()?.maxValue = Double(row.files.count)
        wait?.setCancel(true)
        wait?.showWindow(nil)
        do {
            defer { wait?.close() }
            for (source, input) in row.files {
                if wait?.pollCancellation() == true { throw Failure.cancelled }
                let image = input.image
                guard !image.isDeleted, image.series === row.series, image.completePath() == source,
                      let identity = input.identity, identity == Self.identity(of: image) else { throw Failure.stale }
                let target = (directory as NSString).appendingPathComponent(UUID().uuidString + ".dcm")
                expected[source] = try policy.write(source: source, destination: target, expected: identity)
                outputs[source] = target
                wait?.increment(by: 1)
            }
            if wait?.pollCancellation() == true { throw Failure.cancelled }
        }
        let identities = expected
        var pending = links
        try AnonymizedImport(database: database).importFiles(outputs, originals: row.files.values.map(\.image), replace: false) { source, image in
            guard let match = identities[source], let series = image.series, let study = series.study,
                  let patientUID = study.patientUID else { return false }
            return study.patientID == caseID && study.name?.uppercased() == caseID.uppercased() && study.studyInstanceUID == match.studyUID
                && series.seriesDICOMUID == match.seriesUID && image.sopInstanceUID() == match.instanceUID
                && pending.accept(caseID: caseID, patientUID: patientUID, studyNumber: row.study, study: study,
                                  seriesNumber: number, series: series)
        }
        return pending
    }
}
