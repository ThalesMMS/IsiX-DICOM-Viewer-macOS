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

import AppKit
import IsiXDICOMFile
import IsiXDatabase

/// The documents (PDF, CDA, structured reports) among the files about to be
/// anonymized, and the question about them: the anonymizer replaces fields of
/// the header, and the text of a document can have the patient's name.
struct AnonymizationDocuments {
    enum Choice { case leaveOut, include, cancel }

    /// The positions of the files that are not documents.
    let others: [Int]
    let count: Int
    /// The names of the series of the documents.
    let seriesNames: [String]

    /// From the database object of each file; one that is not known is not a document.
    init(of images: [DicomImage?]) {
        let separation = DocumentSeparation<DicomSeries>(seriesOfFiles: images.map { $0?.series }, modality: { $0.modality }, sopClass: { $0.seriesSOPClassUID })
        others = separation.others
        count = separation.documents.count
        seriesNames = separation.series.map { series in
            let name = series.name ?? ""
            return name.isEmpty ? series.modality ?? "" : name
        }
    }

    /// Asks whether the documents are anonymized with the images; they are left
    /// out unless the user says otherwise.
    @MainActor func choose() -> Choice {
        let listed = seriesNames.prefix(10).joined(separator: "\n") + (seriesNames.count > 10 ? "\n\u{2026}" : "")
        let message = String(format: NSLocalizedString("Documents in the selection, such as PDF files or structured reports: %ld\n\n%@\n\nAnonymization replaces fields of the header only. The text of these documents does not change and may identify the patient.", comment: "Anonymization: the number of documents and the names of their series"), count, listed)
        switch HorosAlertPanel.run(title: NSLocalizedString("Anonymize the documents too?", comment: "Anonymization: title of the question"), message: message,
                                   defaultButton: NSLocalizedString("Leave Out", comment: "Anonymization: without the documents"),
                                   alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: NSLocalizedString("Include", comment: "")) {
        case HorosAlertPanel.defaultResponse: return .leaveOut
        case HorosAlertPanel.otherResponse: return .include
        default: return .cancel
        }
    }
}

/// The anonymization of the browser's selection: the sheet, the anonymized
/// files saved to a folder, or imported into the database through the single
/// ingest entry next to the originals or in their place, in one batch that is
/// undone as a whole.
@MainActor struct AnonymizedImport {
    let database: DicomDatabase?

    /// A refusal of the batch before anything is kept, with its reason.
    private struct Refusal: Error {
        let reason: String
    }

    /// What the batch records as it goes: an object, not values passed inout,
    /// because the indexer may raise an Objective-C exception through the
    /// batch, and an unwound inout access would be left open.
    private final class Ledger {
        var fileFailures: [String: [String]] = [:]
        var retired = Set<DicomImage>()
        /// The Study Instance UIDs of the originals that went.
        var removedStudies: [String] = []
        /// Whether an original stays, with the series that were not replaced.
        var originalsRemain = false
    }

    // MARK: The sheet

    /// The selection's DICOM files, to the anonymization sheet, whose end goes
    /// to `delegate`'s `didEnd`.
    static func showSheet(for browser: BrowserController, thumbnails: Bool, didEnd: Selector) {
        let selection = SelectedFiles(of: browser, thumbnails: thumbnails, onlyImages: true).removingDuplicatePaths()
        var paths: [String] = [], images: [DicomImage] = []
        for (path, object) in zip(selection.paths, selection.objects) {
            guard let image = object as? DicomImage, BrowserObjC.literallyEqual(image.fileType(), "DICOM") else { continue }
            paths.append(path)
            images.append(image)
        }

        if images.isEmpty {
            _ = HorosAlertPanel.run(title: NSLocalizedString("Anonymize Error", comment: ""), message: NSLocalizedString("No DICOM files in this selection.", comment: ""),
                                    defaultButton: nil, alternateButton: nil, otherButton: nil)
        } else {
            let documents = AnonymizationDocuments(of: images)
            if documents.count > 0 {
                switch documents.choose() {
                case .leaveOut:
                    paths = documents.others.map { paths[$0] }
                    images = documents.others.map { images[$0] }
                    if images.isEmpty { return }
                case .include: break
                case .cancel: return
                }
            }
            let scope = TeachingCaseImport.scope(in: browser, thumbnails: thumbnails)
            let selected = AnonymizationSelection(paths: paths, images: images, teachingScope: scope)
            let panel = Anonymization.showSavePanel(forDefaultsKey: "AnonymizationFields", modalFor: browser.window, modalDelegate: browser,
                                                    didEnd: didEnd, representedObject: selected)
            if !scope.isEmpty { panel?.offerTeachingCases() }
        }
    }

    /// The sheet's end: "Save As" writes the anonymized files to the chosen
    /// folder; "Add" and "Replace" anonymize into a private staging folder,
    /// import from there, and the browser refreshes after a committed import.
    /// Before either, the fields that would still identify the patient are asked about.
    func finish(_ panel: AnonymizationSavePanelController, refresh: () -> Void) {
        let writes = [AnonymizationSavePanelSaveAs, AnonymizationSavePanelAdd, AnonymizationSavePanelReplace]
        guard let selection = panel.representedObject as? AnonymizationSelection, writes.contains(where: { Int32($0.rawValue) == panel.end }),
              let tags = AnonymizationIdentityLeft.confirm(panel.anonymizationViewController.tagsValues() as NSArray?, paths: selection.paths,
                                                           images: selection.images) else { return }
        let paths = selection.paths as NSArray, images = selection.images as NSArray

        switch panel.end {
        case Int32(AnonymizationSavePanelSaveAs.rawValue):
            var anonymizationError: NSError?
            let outputs = Anonymization.anonymizeFiles(paths, dicomImages: images, toPath: panel.outputDir, withTags: tags, error: &anonymizationError)
            if !HorosAnonymizationOutputsComplete(selection.paths, outputs as? [AnyHashable: Any]) && !Self.isUserCancel(anonymizationError) {
                AnonymizationErrorPresenter.present(error: anonymizationError)
            }

        case Int32(AnonymizationSavePanelAdd.rawValue), Int32(AnonymizationSavePanelReplace.rawValue):
            var temporaryError: NSError?
            guard let tempDir = HorosCreateAnonymizationStagingDirectory(NSTemporaryDirectory(), &temporaryError) else {
                _ = HorosAlertPanel.run(title: NSLocalizedString("Anonymize Error", comment: ""), message: temporaryError?.localizedDescription ?? "",
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                break
            }
            defer { try? FileManager.default.removeItem(atPath: tempDir) }
            var anonymizationError: NSError?
            let anonymized = Anonymization.anonymizeFiles(paths, dicomImages: images, toPath: tempDir, withTags: tags, error: &anonymizationError)
            let outputs = anonymized as? [String: String] ?? [:]
            if !HorosAnonymizationOutputsComplete(selection.paths, outputs) {
                if !Self.isUserCancel(anonymizationError) {
                    AnonymizationErrorPresenter.present(error: anonymizationError)
                }
                break
            }
            let replace = panel.end == Int32(AnonymizationSavePanelReplace.rawValue)
            if replace && replacementLosesContent(outputs, originals: selection.images) && !Self.acceptsLosingContent() { break }
            do {
                let originalsRemain = try importFiles(outputs, originals: selection.images, replace: replace)
                refresh()
                if originalsRemain {
                    _ = HorosAlertPanel.run(title: NSLocalizedString("Original Exam Kept", comment: "Anonymization, Replace: title of the notice"),
                                            message: NSLocalizedString("Some series of the original exam were not replaced. The original exam stays in the database and still identifies the patient.", comment: "Anonymization, Replace"),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                }
            } catch let failure {
                if !Self.isUserCancel(failure as NSError) {
                    AnonymizationErrorPresenter.present(error: failure as NSError)
                }
            }

        default:
            break
        }
    }

    /// Asks before the replacement of images with a report, ROIs or annotations.
    private static func acceptsLosingContent() -> Bool {
        HorosAlertPanel.run(title: NSLocalizedString("Replace the original images?", comment: "Anonymization, Replace: title of the question"),
                            message: NSLocalizedString("The reports, ROIs, segmentations, key images and comments of the original images are not copied to the anonymized images and will be lost.", comment: "Anonymization, Replace"),
                            defaultButton: NSLocalizedString("Cancel", comment: ""), alternateButton: NSLocalizedString("Replace", comment: ""),
                            otherButton: nil) == HorosAlertPanel.alternateResponse
    }

    private static func isUserCancel(_ error: NSError?) -> Bool {
        error?.domain == NSCocoaErrorDomain && error?.code == NSUserCancelledError
    }

    // MARK: The import

    /// Imports the anonymized files (original path -> anonymized copy) into
    /// the database, and with `replace` removes the originals' images, the
    /// series left empty, and the studies left without a series the list shows,
    /// with their reports, ROIs and annotations; the viewers that showed a removed
    /// image close. Without it, copies the database would take for the
    /// originals are refused. All or nothing: on any failure, or when the user
    /// cancels, nothing is imported, the copies are removed, and the error lists
    /// each file's outcome. Answers whether an original study stays with the
    /// series that were not replaced.
    @discardableResult func importFiles(_ files: [String: String], originals: [DicomImage], replace: Bool,
                     verify: (@MainActor (String, DicomImage) -> Bool)? = nil) throws -> Bool {
        let done = try importBatch(files, originals: originals, replace: replace, verify: verify)
        if let folder = database?.dataBaseDirPath, !folder.isEmpty {
            // The placeholders of the series a node's rule left out go with their study, as in a deletion.
            for uid in done.removedStudies { ExcludedSeries.forget(study: uid, database: folder) }
        }
        let retired = done.retired
        guard !retired.isEmpty else { return done.originalsRemain }
        for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            for case let image as DicomImage in viewer.fileList() ?? [] where retired.contains(image) {
                viewer.window?.close()
                break
            }
        }
        return done.originalsRemain
    }

    /// Whether replacing the originals by these files (original path ->
    /// anonymized copy) loses what was made of them here and the copies do not
    /// have: the report and all the list does not show of an exam that goes, and
    /// the ROIs and key images of the images replaced. An exam whose copies keep
    /// its identity takes them in place and loses nothing.
    func replacementLosesContent(_ files: [String: String], originals: [DicomImage]) -> Bool {
        func isReplaced(_ image: Any) -> Bool { files[(image as? DicomImage)?.completePath() ?? ""] != nil }
        return Dictionary(grouping: originals) { $0.series?.study }.contains { study, images in
            guard let study, let image = images.first, let copy = files[image.completePath() ?? ""],
                  case let elements = DicomFile(copy, dicomOnly: true)?.dicomElements(),
                  !Self.isTakenForOriginal({ elements?[$0] }, image) else { return false }
            let shown = study.imageSeries() as? [DicomSeries] ?? []
            if shown.allSatisfy({ ($0.images ?? []).allSatisfy(isReplaced) }) {
                let hidden = (study.series ?? []).compactMap { $0 as? DicomSeries }.filter { !shown.contains($0) }
                if !(study.reportURL ?? "").isEmpty { return true }
                if hidden.contains(where: { OwnReportKind(seriesDescription: $0.name) != .windowsState && Self.liveCount($0.images) > 0 }) { return true }
            }
            return (study.keyImages() ?? []).contains(where: isReplaced) || (study.roiImages() ?? []).contains(where: isReplaced)
        }
    }

    /// The batch of the import; what it did, once committed.
    private func importBatch(_ files: [String: String], originals: [DicomImage], replace: Bool,
                             verify: (@MainActor (String, DicomImage) -> Bool)?) throws -> Ledger {
        let sources = Array(files.keys)
        let target = database
        let context = target?.managedObjectContext as? N2ManagedObjectContext
        var originalForCopy: [String: String] = [:]
        let ledger = Ledger()
        var copiedPaths: [String] = []
        var captured = Set<DicomImage>()
        var originalImages: [String: DicomImage] = [:]
        var expectedCounts: [String: UInt] = [:]
        var committed = false
        var progress: Wait?
        var failure: NSError?

        /// Throws the user's cancel once the progress window was cancelled.
        func throwIfCancelled() throws {
            if progress?.pollCancellation() ?? false {
                throw NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
            }
        }

        func importAll() throws {
            // A shared database sends each file to its server as it indexes it,
            // which nothing here can undo.
            if let target, !target.isLocal() { throw Self.destinationIsShared }
            guard let target, let context, !target.isReadOnly, HorosAnonymizationOutputsComplete(sources, files) else {
                throw Refusal(reason: "The destination is read-only or the output files are incomplete.")
            }
            let sourcePaths = Set(sources)
            var sourceSeries = Set<DicomSeries>()
            for image in originals {
                if image.managedObjectContext !== context || image.isDeleted || !sourcePaths.contains(image.completePath() ?? "")
                    || (replace && (image.series?.study?.lockedStudy?.boolValue ?? false)) {
                    throw Refusal(reason: "The original images or active database changed, or a study is locked.")
                }
                if let series = image.series { sourceSeries.insert(series) }
            }
            // Visit each series once, including all indexed frames of selected files.
            for series in sourceSeries {
                for case let frame as DicomImage in series.images ?? [] where sourcePaths.contains(frame.completePath() ?? "") {
                    captured.insert(frame)
                    originalImages[frame.completePath() ?? ""] = frame
                }
            }
            if replace && captured.isEmpty {
                throw Refusal(reason: "No original images remain to replace.")
            }
            // Preserve unrelated pending edits before entering the clean-context batch.
            guard target.save(&failure) else { return }
            progress = Wait(string: NSLocalizedString("Importing anonymized images...", comment: ""))
            progress?.progress()?.maxValue = Double(files.count * 2)
            progress?.setCancel(true)
            progress?.showWindow(nil)
            for (original, source) in files {
                try throwIfCancelled()
                let destination = target.uniquePathForNewDataFile(withExtension: "dcm") ?? ""
                do {
                    try FileManager.default.copyItem(atPath: source, toPath: destination)
                } catch let copyError {
                    failure = copyError as NSError
                    ledger.fileFailures[original] = [NSLocalizedString("The anonymized file could not be copied into the database.", comment: "")]
                    return
                }
                copiedPaths.append(destination)
                originalForCopy[destination] = original
                let elements = DicomFile(destination, dicomOnly: true)?.dicomElements()
                let frames = max(1, (elements?["numberOfFrames"] as? NSNumber)?.intValue ?? 0)
                let seriesCount = (elements?["numberOfSeries"] as? NSNumber)?.uintValue ?? 0
                if elements == nil || seriesCount == 0 || UInt(frames) > UInt.max / seriesCount {
                    ledger.fileFailures[original] = [NSLocalizedString("The anonymized file could not be parsed completely for import.", comment: "")]
                    throw Refusal(reason: "An anonymized file could not be parsed completely.")
                }
                if !replace, Self.isTakenForOriginal({ elements?[$0] }, originalImages[original]) {
                    throw Self.copiesTakeTheOriginals
                }
                expectedCounts[destination] = UInt(frames) * seriesCount
                progress?.increment(by: 1)
            }
            let batch = (copiedPaths: copiedPaths, expectedCounts: expectedCounts, originalForCopy: originalForCopy, captured: captured, progress: progress)
            do {
                try context.performAtomicChanges { pointer in
                    MainActor.assumeIsolated {
                        do {
                            try self.indexCopies(batch.copiedPaths, into: target, context: context, expectedCounts: batch.expectedCounts,
                                                 originalForCopy: batch.originalForCopy, ledger: ledger, captured: batch.captured, replace: replace,
                                                 progress: batch.progress, throwIfCancelled: throwIfCancelled, verify: verify)
                            return true
                        } catch is BatchRefused {
                            // A batch the index or the counts refused fails without an error.
                            return false
                        } catch {
                            pointer?.pointee = error as NSError
                            return false
                        }
                    }
                }
                committed = true
            } catch let batchError {
                // A batch that failed without an error is reported as the
                // import's own failure below.
                if let batchError = objcReportedError(batchError) { failure = batchError }
            }
        }

        // The database window's context, on the main thread.
        N2ManagedObjectContextPerformAndWait(context) {
            MainActor.assumeIsolated {
                var refusal: String?
                if let exception = HorosObjCException.caught({
                    do {
                        try importAll()
                    } catch let error as Refusal {
                        refusal = error.reason
                    } catch let other {
                        failure = other as NSError
                    }
                }) {
                    refusal = exception.reason ?? "Anonymized images could not be imported."
                }
                if let refusal {
                    failure = NSError(domain: "HorosAnonymizationImport", code: 1, userInfo: [NSLocalizedDescriptionKey: refusal])
                }
                progress?.close()
                if !committed {
                    for path in copiedPaths {
                        try? FileManager.default.removeItem(atPath: path)
                    }
                }
            }
        }
        guard committed else {
            let base = failure ?? NSError(domain: "HorosAnonymizationImport", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The anonymized images could not be imported. The originals were preserved.", comment: "")])
            var info = base.userInfo
            let wasCancelled = base.domain == NSCocoaErrorDomain && base.code == NSUserCancelledError
            info["HorosAnonymizationFileResults"] = HorosAnonymizationFileResults(sources, ledger.fileFailures, wasCancelled)
            throw NSError(domain: base.domain, code: base.code, userInfo: info)
        }
        return ledger
    }

    /// A batch the index or the count of its records refused, which says no
    /// more than that: the import reports its own failure.
    private struct BatchRefused: Error {}

    /// Whether the index would take a copy for its original: it has the same
    /// study, image and patient, as the indexer compares them. The original's
    /// row would then open the copy, and the original's file be deleted.
    private static func isTakenForOriginal(_ copy: (String) -> Any?, _ original: DicomImage?) -> Bool {
        guard let original, let study = original.series?.study,
              let studyUID = copy("studyID") as? String, let instanceUID = copy("SOPUID") as? String else { return false }
        return studyUID == study.studyInstanceUID && instanceUID == original.sopInstanceUID()
            && ImportMatching.isSamePatient(file: copy("patientUID") as? String, study: study.patientUID)
    }

    /// The refusal to import into a database another computer shares.
    private static var destinationIsShared: NSError {
        NSError(domain: "HorosAnonymizationImport", code: 4, userInfo: [NSLocalizedDescriptionKey:
            NSLocalizedString("Anonymized images can be added only to a local database, and this one is shared by another computer. Nothing was sent to it, and the originals were preserved. Save the anonymized files in a folder, or copy the exam to a local database first.", comment: "Anonymization, Add or Replace in a shared database")])
    }

    /// The refusal to add copies the database cannot tell from the originals.
    private static var copiesTakeTheOriginals: NSError {
        NSError(domain: "HorosAnonymizationImport", code: 3, userInfo: [NSLocalizedDescriptionKey:
            NSLocalizedString("The chosen fields do not separate the copies from the originals, which were preserved. Use Replace, or change the patient's name or ID.", comment: "Anonymization, Add: the copies have the name, ID and date of birth of the originals")])
    }

    /// The batch inside the atomic changes: index the copies by 32, check that
    /// each gave all its images, and retire the originals' images (and their
    /// emptied series and studies) on replace. Throws the cancel, the failed
    /// lookup, copies that took the originals' rows or the incomplete index, and
    /// BatchRefused for the others.
    private func indexCopies(_ copiedPaths: [String], into target: DicomDatabase, context: N2ManagedObjectContext, expectedCounts: [String: UInt],
                             originalForCopy: [String: String], ledger: Ledger, captured: Set<DicomImage>, replace: Bool,
                             progress: Wait?, throwIfCancelled: @MainActor () throws -> Void,
                             verify: (@MainActor (String, DicomImage) -> Bool)?) throws {
        var identifiers: [Any] = []
        for offset in stride(from: 0, to: copiedPaths.count, by: 32) {
            try throwIfCancelled()
            let chunk = Array(copiedPaths[offset..<min(offset + 32, copiedPaths.count)])
            guard let added = DatabaseIngest.process.index(chunk, preset: .anonymization, in: target) else { throw BatchRefused() }
            identifiers.append(contentsOf: added)
            progress?.increment(by: Double(chunk.count))
        }
        try throwIfCancelled()
        var imported = Set<DicomImage>()
        var counts: [String: UInt] = [:]
        var framesByFile = [String: Set<Int>]()
        for case let identifier as NSManagedObjectID in identifiers {
            guard let image = try context.existingObject(with: identifier) as? DicomImage, !image.isDeleted else { throw BatchRefused() }
            let path = image.completePath() ?? ""
            guard let expected = expectedCounts[path], let original = originalForCopy[path] else { throw BatchRefused() }
            guard imported.insert(image).inserted else { continue }
            if let verify {
                // A teaching copy belongs to exactly one series. Equal counts
                // and SOP UIDs can hide two records pointing to the same frame.
                // Single-frame images normally have no stored frame index.
                guard !captured.contains(image), image.numberOfFrames?.uintValue == expected,
                      let frame = image.frameID?.intValue ?? (expected == 1 ? 0 : nil),
                      frame >= 0, UInt(frame) < expected,
                      framesByFile[path, default: []].insert(frame).inserted,
                      verify(original, image) else { throw BatchRefused() }
            }
            // Whatever the reason the index matched them, a copy that is added
            // never takes the row of an original.
            if !replace && captured.contains(image) { throw Self.copiesTakeTheOriginals }
            counts[path, default: 0] += 1
        }
        if counts != expectedCounts {
            for (path, expected) in expectedCounts {
                let actual = counts[path] ?? 0
                if actual != expected, let original = originalForCopy[path] {
                    ledger.fileFailures[original] = [String(format: NSLocalizedString("The importer retained %lu of %lu expected image records. The import batch was rolled back.", comment: ""), actual, expected)]
                }
            }
            throw NSError(domain: "HorosAnonymizationImport", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("Not all anonymized files could be indexed. The import was rolled back and the original images were preserved.", comment: "")])
        }
        if replace {
            var series = Set<DicomSeries>(), studies = Set<DicomStudy>()
            for image in captured {
                if imported.contains(image) { continue } // unchanged SOP/frame reused in place
                if let item = image.series { series.insert(item) }
                if let item = image.series?.study { studies.insert(item) }
                ledger.retired.insert(image)
                context.delete(image)
            }
            context.processPendingChanges()
            for item in series {
                if Self.liveCount(item.images) == 0 {
                    context.delete(item)
                } else {
                    item.numberOfImages = NSNumber(value: 0)
                    item.thumbnail = nil
                }
            }
            context.processPendingChanges()
            for item in studies {
                // As in a deletion, what the list does not show does not keep a
                // study: the app's own reports have the patient in their content.
                let shown = (item.imageSeries() as? [DicomSeries])?.filter { !$0.isDeleted }
                switch shown.map({ StudyDeletion.study(imagesOfImageSeries: $0.map { $0.images == nil ? nil : Self.liveCount($0.images) }) }) ?? .recount {
                case .remove:
                    if let uid = item.studyInstanceUID, !uid.isEmpty { ledger.removedStudies.append(uid) }
                    context.delete(item)
                case .recount:
                    item.numberOfImages = NSNumber(value: 0)
                    if !imported.contains(where: { $0.series?.study === item }) { ledger.originalsRemain = true }
                }
            }
        }
    }

    /// The objects of a relationship that are not deleted.
    private static func liveCount<Objects: Sequence>(_ objects: Objects?) -> Int {
        guard let objects else { return 0 }
        return objects.reduce(0) { count, object in ((object as? NSManagedObject)?.isDeleted ?? true) ? count : count + 1 }
    }
}
