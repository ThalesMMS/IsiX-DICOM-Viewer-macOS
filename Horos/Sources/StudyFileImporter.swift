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
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile

/// Image files (JPEG, PNG, TIFF, HEIC) converted into DICOM Secondary Capture
/// images and PDF files into DICOM Encapsulated PDF documents, in new series
/// of a study of the database window, with that study's patient and study
/// values, and indexed into it through the single ingest entry. Without a
/// study, the files make a new one: the patient and study values typed for
/// it (StudyFileImport.NewStudy), with a study UID of its own.
///
/// The rules (which files, the numbering, the attributes) are IsiXDICOMFile's
/// StudyFileImport. A PDF is encapsulated by the conversion the reports use
/// (+[DicomStudy transformPdfAtPath:toDicomAtPath:usingSourceDicomAtPath:]),
/// and the attributes of its series and study are set over it; an image is
/// written by StudyFileDICOMWriter, one per page of a TIFF. Images go to one
/// new series and PDFs to another, numbered in the order the Finder sorts the
/// files.
///
/// Reached from File > Import > Import Images and PDFs into Selected Study…,
/// File > Import > Import Images and PDFs as New Study… and the same items of
/// the list's contextual menu (DatabaseStudyCommands),
/// from files dropped on a study row of the list (MyOutlineView), and from
/// files dropped on a window that shows a series of the study
/// (ViewerFileDropTarget).
@MainActor struct StudyFileImporter {
    /// The study the files go into; nil when they make a new one, `newStudy`.
    let study: DicomStudy?
    let database: DicomDatabase
    var ingest: DatabaseIngest = DatabaseIngest.process
    /// The patient and study values of a new study, with its UID, when
    /// `study` is nil.
    var newStudy: StudyFileImport.StudyValues? = nil

    /// What a conversion did: the images it indexed, the first of them, and
    /// the files it could not convert, or not whole, with the reason.
    struct Outcome {
        var indexedCount = 0
        var firstIndexed: NSManagedObjectID?
        var failures: [Failure] = []
    }

    struct Failure {
        let path: String
        let reason: String
        /// The pages of the file that were converted, of those it has.
        var converted = 0
        var pages = 1

        /// The file as the alert names it.
        var name: String {
            let file = (path as NSString).lastPathComponent
            guard converted > 0 else { return file }
            return String(format: NSLocalizedString("%@ (%d of %d pages converted)",
                                                    comment: "Import Images and PDFs: a file of several pages in the list of those not converted"),
                          file, converted, pages)
        }
    }

    // MARK: - The study the files go into

    /// The study of a row of the list that files can go into: a study, or the
    /// study of a series, of a local database that is not read-only, neither
    /// on a distant node nor locked.
    static func study(ofRow item: Any?, in browser: BrowserController) -> DicomStudy? {
        guard let database = browser.database, !isDistantRow(item),
              let study = (item as? DicomStudy) ?? (item as? DicomSeries)?.study,
              refusal(of: study, in: database) == nil else { return nil }
        return study
    }

    /// Why `study`, of `database`, takes no files: ViewerFileDrop's refusals,
    /// the same for a row of the list and for a window that shows the study.
    static func refusal(of study: DicomStudy?, in database: DicomDatabase?) -> ViewerFileDrop.Refusal? {
        ViewerFileDrop.refusal(hasStudy: study != nil && database != nil, databaseIsLocal: database?.isLocal() ?? false,
                               databaseIsReadOnly: database?.isReadOnly ?? true, studyIsDistant: isDistantRow(study),
                               studyIsLocked: study?.lockedStudy?.boolValue ?? false)
    }

    /// The study the files dropped on a window go into, with its database:
    /// the one of the study, which the database window may not be showing.
    /// Nil when the window shows no study, or one that takes no files.
    static func destination(showing study: DicomStudy?) -> (study: DicomStudy, database: DicomDatabase)? {
        guard let study, let database = DicomDatabase(for: study.managedObjectContext),
              refusal(of: study, in: database) == nil else { return nil }
        return (study, database)
    }

    /// The study of the single selected row of the list, when files can go into it.
    static func selectedStudy(in browser: BrowserController) -> DicomStudy? {
        guard let outline = browser.horos_databaseOutline, outline.selectedRowIndexes.count == 1,
              let row = outline.selectedRowIndexes.first else { return nil }
        return study(ofRow: outline.item(atRow: row), in: browser)
    }

    /// The study that files dropped at `point` of `outline` go into: the
    /// study of the row under the point, when every file is an image or a
    /// PDF; nil leaves the drop to the import, as before.
    static func study(receivingDropOf paths: [String], at point: NSPoint, in outline: NSOutlineView,
                      browser: BrowserController?) -> DicomStudy? {
        guard let browser, StudyFileImport.convertsDrop(of: paths) else { return nil }
        let row = outline.row(at: point)
        guard row >= 0 else { return nil }
        return study(ofRow: outline.item(atRow: row), in: browser)
    }

    /// Converts `paths` into `study` of the database `browser` shows and says
    /// which files could not be converted.
    @discardableResult
    static func convert(_ paths: [String], into study: DicomStudy, browser: BrowserController) -> Outcome? {
        guard let database = browser.database else {
            NSSound.beep()
            return nil
        }
        return convert(paths, into: study, database: database)
    }

    /// Converts `paths` into `study` of `database` and says which files could
    /// not be converted. The alert is a modal: from the main run loop, never
    /// from a block of the main queue.
    @discardableResult
    static func convert(_ paths: [String], into study: DicomStudy, database: DicomDatabase) -> Outcome {
        tellFailures(of: StudyFileImporter(study: study, database: database).convert(paths))
    }

    /// Converts `paths` into a new study of `database`, of the patient and
    /// study `typed`, with a new study UID, and says which files could not be
    /// converted. Nil, with nothing written, when the fields lack the
    /// patient's name or ID.
    static func convert(_ paths: [String], intoNewStudy typed: StudyFileImport.NewStudy, database: DicomDatabase) -> Outcome? {
        guard let values = typed.values(studyInstanceUID: IsiXDCMTKFile.generateUID(root: .study)) else { return nil }
        return tellFailures(of: StudyFileImporter(study: nil, database: database, newStudy: values).convert(paths))
    }

    /// The alert that names the files a conversion could not convert.
    private static func tellFailures(of outcome: Outcome) -> Outcome {
        if !outcome.failures.isEmpty {
            let names = outcome.failures.map(\.name).joined(separator: "\n")
            HorosAlertPanel.run(title: NSLocalizedString("Import Images and PDFs", comment: ""),
                                message: NSLocalizedString("These files could not be converted to DICOM:", comment: "") + "\n\n" + names,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
        }
        return outcome
    }

    // MARK: - Converting

    func convert(_ paths: [String]) -> Outcome {
        var outcome = Outcome()
        let selection = StudyFileImport.selection(of: paths)
        for path in selection.refused {
            outcome.failures.append(Failure(path: path, reason: "not a JPEG, PNG, TIFF, HEIC or PDF file"))
        }
        let values = studyValues()
        guard values.identifiesStudy, !selection.isEmpty else {
            for path in selection.images + selection.pdfs {
                outcome.failures.append(Failure(path: path, reason: "the study has no Study Instance UID"))
            }
            return outcome
        }

        let kinds: [StudyFileImport.Kind] = (selection.images.isEmpty ? [] : [.image]) + (selection.pdfs.isEmpty ? [] : [.pdf])
        // A new study has no series yet: the numbering starts at 1.
        let numbers = StudyFileImport.newSeriesNumbers(existing: existingSeriesNumbers(), count: kinds.count)
        let created = Date()
        var written: [String] = []
        for (kind, number) in zip(kinds, numbers) {
            let series = StudyFileImport.Series(uid: IsiXDCMTKFile.generateUID(root: .series), number: number,
                                                description: StudyFileImport.seriesDescription(of: kind))
            var instanceNumber = 1
            for source in kind == .image ? selection.images : selection.pdfs {
                func attributes(_ instance: Int) -> [StudyFileImport.Attribute] {
                    StudyFileImport.attributes(of: kind, study: values, series: series, instanceNumber: instance,
                                               documentTitle: StudyFileImport.documentTitle(ofPath: source),
                                               created: created, datedAsStudy: study == nil)
                }
                func destination() -> String? { database.uniquePathForNewDataFile(withExtension: "dcm") }
                var failure: Failure?
                switch kind {
                case .image:
                    let first = instanceNumber
                    let image = StudyFileDICOMWriter.writeSecondaryCaptures(ofImageAt: URL(fileURLWithPath: source),
                                                                            attributes: { attributes(first + $0) },
                                                                            to: { destination() })
                    written += image.written
                    instanceNumber += image.written.count
                    failure = image.failure.map {
                        Failure(path: source, reason: $0, converted: image.written.count, pages: image.pages)
                    }
                case .pdf:
                    guard let path = destination() else {
                        failure = Failure(path: source, reason: "the database has no data folder")
                        break
                    }
                    do {
                        try encapsulatePDF(at: source, to: path, attributes: attributes(instanceNumber))
                        written.append(path)
                        instanceNumber += 1
                    } catch {
                        try? FileManager.default.removeItem(atPath: path)
                        failure = Failure(path: source, reason: "\(error)")
                    }
                }
                if let failure {
                    NSLog("Import Images and PDFs: %@ not converted: %@", (source as NSString).lastPathComponent, failure.reason)
                    outcome.failures.append(failure)
                }
            }
        }

        // Once, with every file written, as the reports' conversion indexes.
        if !written.isEmpty {
            let indexed = ingest.index(written, preset: .generated, in: database) ?? []
            outcome.indexedCount = indexed.count
            outcome.firstIndexed = indexed.first as? NSManagedObjectID
        }
        return outcome
    }

    /// The PDF at `source` encapsulated at `destination` by the reports'
    /// conversion, without a source file: the study's values are set over it,
    /// with the series and the instance.
    private func encapsulatePDF(at source: String, to destination: String, attributes: [StudyFileImport.Attribute]) throws {
        guard PagesPDFConversion.isUsablePDF(at: source) else { throw StudyFileConversionError.unreadablePDF }
        DicomStudy.transformPdf(atPath: source, toDicomAtPath: destination, usingSourceDicomAtPath: nil)
        guard FileManager.default.fileExists(atPath: destination) else { throw StudyFileConversionError.unreadablePDF }
        try StudyFileDICOMWriter.setAttributes(attributes, ofFileAt: destination)
    }

    // MARK: - The study's values

    /// The numbers of the study's series; none for a new study.
    private func existingSeriesNumbers() -> [Int] {
        (study?.series?.allObjects ?? []).compactMap { ($0 as? DicomSeries)?.id?.intValue }
    }

    /// The study's patient and study values: those of one of its DICOM files,
    /// as the file has them, over those of its record; for a new study, the
    /// values typed for it.
    func studyValues() -> StudyFileImport.StudyValues {
        guard let study else { return newStudy ?? StudyFileImport.StudyValues([:]) }
        return values(of: study, over: sourceValues(of: study), record: recordValues(of: study))
    }

    /// The values the objects made for `study` carry, of the patient it is filed under.
    private func values(of study: DicomStudy, over source: [StudyFileImport.StudyField: String],
                        record: [StudyFileImport.StudyField: String]) -> StudyFileImport.StudyValues {
        var record = record
        // The name as it is stored: the browser shows it without its components, and capitalized when the preferences ask.
        record[.patientName] = FiledStudy(study).patientName
        return .merged(source: source, record: record, patientUID: study.patientUID, settings: DicomFile.currentImportSettings())
    }

    /// Check the file supplying the study attributes and every referenced
    /// image against the confirmed record, before merging any missing values.
    func reviewedValues(referencing paths: Set<String>) -> StudyFileImport.StudyValues? {
        guard let study, let first = study.sourceFile(at: { $0.completePath() }) else { return nil }
        let record = recordValues(of: study)
        let expected = StudyFileImport.StudyValues(record)
        let source = sourceValues(at: first)
        guard StudyFileImport.StudyValues(source).agreesWithPreview(expected) else { return nil }
        for path in paths where path != first {
            guard StudyFileImport.StudyValues(sourceValues(at: path)).agreesWithPreview(expected) else { return nil }
        }
        return values(of: study, over: source, record: record)
    }

    private func recordValues(of study: DicomStudy) -> [StudyFileImport.StudyField: String] {
        var values: [StudyFileImport.StudyField: String] = [
            .patientName: study.name ?? "", .patientID: study.patientID ?? "", .patientSex: study.patientSex ?? "",
            .studyInstanceUID: study.studyInstanceUID ?? "", .studyID: study.id ?? "",
            .accessionNumber: study.accessionNumber ?? "", .studyDescription: study.studyName ?? "",
            .referringPhysicianName: study.referringPhysician ?? "",
            .institutionName: study.institutionName ?? "", .performingPhysicianName: study.performingPhysician ?? "",
        ]
        if let birth = study.dateOfBirth { values[.patientBirthDate] = DICOMDateTimeText.date(birth) }
        if let date = study.date {
            values[.studyDate] = DICOMDateTimeText.date(date)
            values[.studyTime] = String(DICOMDateTimeText.time(date, fraction: false).prefix(6))
        }
        return values
    }

    /// The attribute of each value in a file, by its name in the dataset
    /// model, and the representation its text is written in.
    private static let sourceAttributes: [(field: StudyFileImport.StudyField, name: String, vr: String)] = [
        (.patientName, "PatientsName", "PN"), (.patientID, "PatientID", "LO"),
        (.patientBirthDate, "PatientsBirthDate", "DA"), (.patientSex, "PatientsSex", "CS"),
        (.studyInstanceUID, "StudyInstanceUID", "UI"), (.studyID, "StudyID", "SH"),
        (.studyDate, "StudyDate", "DA"), (.studyTime, "StudyTime", "TM"),
        (.accessionNumber, "AccessionNumber", "SH"), (.studyDescription, "StudyDescription", "LO"),
        (.referringPhysicianName, "ReferringPhysiciansName", "PN"),
        (.institutionName, "InstitutionName", "LO"), (.performingPhysicianName, "PerformingPhysiciansName", "PN"),
    ]

    /// The values of the first image file of the study found on disk, read
    /// through the patient and study groups only.
    private func sourceValues(of study: DicomStudy) -> [StudyFileImport.StudyField: String] {
        guard let path = study.sourceFile(at: { $0.completePath() }) else { return [:] }
        return sourceValues(at: path)
    }

    private func sourceValues(at path: String) -> [StudyFileImport.StudyField: String] {
        guard let object = DCMObject.object(contentsOfFile: path, decodingPixelData: false,
                                                                     lastGroup: 0x0020) else { return [:] }
        var values: [StudyFileImport.StudyField: String] = [:]
        for attribute in Self.sourceAttributes {
            if let value = object.attributeValue(withName: attribute.name) {
                values[attribute.field] = HorosDICOMWriter.text(of: value, vr: attribute.vr)
            }
        }
        return values
    }
}
