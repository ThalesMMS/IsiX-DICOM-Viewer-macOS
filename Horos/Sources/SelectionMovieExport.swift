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

import AVFoundation
import AppKit
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging
import IsiXDatabase
import IsiXPreferences

// Exporting images from the database window's selection: a movie (or a JPEG,
// or a PDF) per series with an optional HTML summary, and JPEG or TIFF files
// per image. BrowserController keeps the selectors the menus, the toolbar,
// the burner and the plugins send, and hands their work here.

/// "(null)" for nil, as %@ wrote it; the value's description otherwise.
private func formatted(_ value: Any?) -> String {
    guard let value else { return "(null)" }
    return String(describing: value)
}

/// The progress window of a movie export begun on the main thread. It is
/// confined to the main actor; an export run elsewhere has none.
@MainActor private final class MovieExportProgress {
    private let wait: Wait?

    init(count: Int, owner: AnyObject?) {
        wait = Wait(string: NSLocalizedString("Export...", comment: ""), true)
        wait?.setCancel(true)
        wait?.showWindow(owner)
        wait?.progress()?.maxValue = Double(count)
    }

    /// One more image; whether the export was cancelled.
    func step() -> Bool {
        wait?.increment(by: 1)
        return wait?.aborted() ?? false
    }

    var cancelled: Bool { wait?.aborted() ?? false }

    func close() {
        wait?.close()
    }
}

/// The image formats of the export per image.
enum SelectionImageFormat: String {
    case jpeg = "jpg"
    case tiff = "tif"
}

/// An image of the selection that an export left out, or wrote with only part
/// of its pixels, and why.
struct ExportGap: Sendable {
    let image: String
    let reason: String

    init(_ image: DicomImage, reason: String) {
        let path: String? = image.completePath()
        let file = path.map { " (" + ($0 as NSString).lastPathComponent + ")" } ?? ""
        self.image = [image.series?.study?.name, image.series?.name, image.instanceNumber?.stringValue]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ") + file
        self.reason = reason
    }
}

/// The movies and images of the database window's selection.
struct SelectionMovieExport: Sendable {
    let preferences: any PreferenceStore

    init(preferences: any PreferenceStore = PreferencesSource.process.preferences) {
        self.preferences = preferences
    }

    // MARK: Movies

    /// Keep the caller's previous file until every frame has been encoded.
    func writeMovie(to fileName: String, images: [NSImage], framesPerSecond fps: Int) {
        do {
            guard !fileName.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
            _ = try ExportPublication.writeFile(at: URL(fileURLWithPath: fileName)) { draft in
                try Self.checkExceptions {
                    try encodeMovie(to: draft, images: images, framesPerSecond: fps, cancelled: { false })
                }
                return true
            }
        } catch {
            Self.report(error)
        }
    }

    /// Catch legacy Objective-C exceptions inside the publication boundary
    /// so its cleanup and the progress window still unwind in Swift.
    private static func checkExceptions(_ operation: () throws -> Void) throws {
        var failure: Error?
        if HorosObjCException.caught({
            do { try operation() } catch { failure = error }
        }) != nil {
            throw CocoaError(.fileWriteUnknown)
        }
        if let failure { throw failure }
    }

    private func encodeMovie(to destination: URL, images: [NSImage], framesPerSecond fps: Int,
                             cancelled: () -> Bool) throws {
        let timing = MovieTiming(framesPerSecond: fps > 0 ? fps : preferences[ApplicationPreferences.quicktimeExportRateValue])
        guard let last = images.last, last.size.width > 0, last.size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let bitsPerSecond = Double(last.size.width) * Double(last.size.height) * Double(timing.framesPerSecond) * 4
        let writer = try AVAssetWriter(outputURL: destination, fileType: MovieContainer.fileType(of: destination))
        writer.movieTimeScale = timing.framesPerSecond
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: NSNumber(value: bitsPerSecond),
                                              AVVideoMaxKeyFrameIntervalKey: NSNumber(value: 1)],
            AVVideoWidthKey: NSNumber(value: Int32(last.size.width)),
            AVVideoHeightKey: NSNumber(value: Int32(last.size.height)),
        ]
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        writerInput.mediaTimeScale = timing.framesPerSecond
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(writerInput) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(writerInput)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        var presentationTime = CMTime.zero
        writer.startSession(atSourceTime: presentationTime)
        for image in images {
            if cancelled() { throw CocoaError(.userCancelled) }
            let deadline = ProcessInfo.processInfo.systemUptime + 60
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                if cancelled() { throw CocoaError(.userCancelled) }
                Thread.sleep(forTimeInterval: 0.01)
            }
            try autoreleasepool {
                guard let buffer = QuicktimeExport.CVPixelBufferFromNSImage(image)?.takeRetainedValue(),
                      adaptor.append(buffer, withPresentationTime: presentationTime) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
            presentationTime = CMTimeAdd(presentationTime, timing.frameDuration)
        }
        guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.endSession(atSourceTime: presentationTime)
        writerInput.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Records a written file of a series under its kind (mp4, jpg, pdf,
    /// thumb), relative to the export folder (MovieExportPaths).
    static func record(_ path: String, relativeTo directory: String, seriesID: Int32, kind: String,
                       in seriesPaths: NSMutableDictionary?) {
        if seriesID == -1 {
            NSLog("SeriesId %d", seriesID)
        }
        MovieExportPaths.record(path, relativeTo: directory, seriesID: seriesID, kind: kind, in: seriesPaths)
    }

    /// The series written, with an alert for what keeps them from being so and
    /// a notice about the images left out.
    @discardableResult
    func exportSeries(of images: [DicomImage], to path: String, html createHTML: Bool, browser: BrowserController?,
                      seriesPaths: NSMutableDictionary?) -> Bool {
        do {
            Self.present(try writeSeries(of: images, to: path, html: createHTML, browser: browser, seriesPaths: seriesPaths).gaps)
            return true
        } catch {
            Self.report(error)
            return false
        }
    }

    /// Whether any file was written, and the images left out: the caller tells
    /// the user of them, as of an error.
    ///
    /// Series numbers can repeat across studies. Use object identity to gather
    /// interleaved frames, and pass the actual names to the HTML generator.
    func writeSeries(of images: [DicomImage], to path: String, html createHTML: Bool, browser: BrowserController?,
                     seriesPaths: NSMutableDictionary?) throws -> (wroteFiles: Bool, gaps: [ExportGap]) {
        guard !images.isEmpty else { return (false, []) }
        let imageCount = images.count
        let progress: MovieExportProgress? = Thread.isMainThread
            ? MainActor.assumeIsolated { MovieExportProgress(count: imageCount, owner: browser) }
            : nil
        func cancelled() -> Bool {
            guard let progress else { return Thread.current.isCancelled }
            return MainActor.assumeIsolated { progress.cancelled }
        }

        var gaps: [ExportGap] = []
        defer { if let progress { MainActor.assumeIsolated { progress.close() } } }
        let batch = try ExportPublication(directory: path)
        // An Objective-C exception may leave references to it never released.
        defer { batch.withdraw() }
        let root = batch.staging.path
        var written: [(path: String, seriesID: Int32, kind: String)] = []
        try Self.checkExceptions {
            var folders = MediaPatientFolders()
            var patients: [String: [DicomSeries]] = [:]
            var outputs: [ObjectIdentifier: QTExportHTMLSummary.SeriesFiles] = [:]
            var groups: [ObjectIdentifier: [DicomImage]] = [:]
            var ordered: [DicomSeries] = []
            for image in images {
                guard let series = image.series else { throw CocoaError(.fileReadCorruptFile) }
                let key = ObjectIdentifier(series)
                if groups[key] == nil { ordered.append(series) }
                groups[key, default: []].append(image)
            }
            var counts: [String: Int] = [:]
            for series in ordered {
                guard let study = series.study else { throw CocoaError(.fileReadCorruptFile) }
                if cancelled() { throw CocoaError(.userCancelled) }
                let folder = Self.patientFolder(study, in: &folders)
                let directory = ExportNaming.mediaName("\(formatted(study.studyName)) - \(formatted(study.id))")
                let studyFolder = batch.staging.appendingPathComponent(folder).appendingPathComponent(directory)
                let name = ExportNaming.mediaName(series.name ?? "series")
                let seriesKey = studyFolder.path.lowercased()
                counts[seriesKey, default: 0] += 1
                let base = "\(name)_\(formatted(series.id))_\(counts[seriesKey]!)"
                let prefix = studyFolder.appendingPathComponent(base).path
                let seriesID = series.id?.int32Value ?? 0
                func record(_ fullPath: String, _ kind: String) {
                    written.append((fullPath, seriesID, kind))
                }
                // Only for a file to put in it: a study of which nothing can be read leaves no folder.
                func makeStudyFolder() throws {
                    try FileManager.default.createDirectory(at: studyFolder, withIntermediateDirectories: true)
                }
                var output = QTExportHTMLSummary.SeriesFiles(folder: folder, base: directory + "/" + base)
                var frames = [NSImage]()
                var fps = 0
                for curImage in groups[ObjectIdentifier(series)] ?? [] {
                    try autoreleasepool {
                        var document: Data?
                        #if !OSIRIX_LIGHT
                        if DICOMSOPClass.isPDF(series.seriesSOPClassUID) {
                            guard let path = curImage.completePath(), let object = DCMObject.object(contentsOfFile: path),
                                  let data = object.attributeValue(withName: "EncapsulatedDocument") as? Data,
                                  (NSPDFImageRep(data: data)?.pageCount ?? 0) > 0 else {
                                gaps.append(ExportGap(curImage, reason: CocoaError(.fileReadCorruptFile).localizedDescription))
                                return
                            }
                            document = data
                        } else if DICOMSOPClass.isStructuredReport(series.seriesSOPClassUID) {
                            guard let image = Self.structuredReportImage(curImage),
                                  let pdf = image.representations.compactMap({ $0 as? NSPDFImageRep }).first, pdf.pageCount > 0 else {
                                gaps.append(ExportGap(curImage, reason: CocoaError(.fileReadCorruptFile).localizedDescription))
                                return
                            }
                            document = pdf.pdfRepresentation
                        }
                        #endif
                        if document == nil {
                            guard let (dcmPix, image) = Self.picture(of: curImage, seriesID: Int(seriesID), gaps: &gaps) else { return }
                            if let pdf = image.representations.compactMap({ $0 as? NSPDFImageRep }).first {
                                document = pdf.pdfRepresentation
                            } else {
                                frames.append(image)
                                if fps == 0, dcmPix.cineRate() > 0 { fps = Int(dcmPix.cineRate()) }
                            }
                        }
                        if let document {
                            let number = output.documents.count + 1
                            let suffix = number == 1 ? "" : "_\(number)"
                            let file = prefix + suffix + ".pdf"
                            try makeStudyFolder()
                            try document.write(to: URL(fileURLWithPath: file), options: .withoutOverwriting)
                            output.documents.append(output.base + suffix + ".pdf")
                            record(file, "pdf" + suffix)
                        }
                    }
                    if let progress, MainActor.assumeIsolated({ progress.step() }) { throw CocoaError(.userCancelled) }
                    if cancelled() { throw CocoaError(.userCancelled) }
                }
                guard !frames.isEmpty || !output.documents.isEmpty else { continue }
                try makeStudyFolder()
                output.frameCount = Int32(frames.count)
                if frames.count > 1 {
                    // Of the pictures as they leave, which may have more pixels than the files.
                    let movie = QTExportHTMLSummary.movieSize(width: Int32(clamping: Int(frames.map(\.size.width).max() ?? 0)),
                                                              height: Int32(clamping: Int(frames.map(\.size.height).max() ?? 0)))
                    output.movieSize = movie
                    for index in frames.indices where movie.width > 0 && movie.height > 0 {
                        let size = NSSize(width: Int(movie.width), height: Int(movie.height))
                        if frames[index].size != size {
                            guard let scaled = frames[index].imageByScalingProportionally(toSize: size) else {
                                throw CocoaError(.fileReadCorruptFile)
                            }
                            frames[index] = scaled
                        }
                    }
                    let file = prefix + ".mp4"
                    try encodeMovie(to: URL(fileURLWithPath: file), images: frames, framesPerSecond: fps, cancelled: cancelled)
                    record(file, "mp4")
                } else if let image = frames.first {
                    let file = prefix + ".jpg"
                    try Self.writeJPEG(image, to: file)
                    record(file, "jpg")
                }
                if createHTML {
                    let thumbnail = series.thumbnail.flatMap { NSImage(data: $0) } ?? frames.first
                        ?? NSImage(contentsOfFile: ((Bundle.main.resourcePath ?? "") as NSString).appendingPathComponent("Empty.tif"))
                    guard let thumbnail else { throw CocoaError(.fileReadCorruptFile) }
                    let file = prefix + "_thumb.jpg"
                    try Self.writeJPEG(thumbnail, to: file)
                    record(file, "thumb")
                    patients[folder, default: []].append(series)
                    outputs[ObjectIdentifier(series)] = output
                }
            }
            if !patients.isEmpty {
                let htmlExport = QTExportHTMLSummary()
                htmlExport.outputs = outputs
                htmlExport.setPatientsDictionary(patients as NSDictionary)
                htmlExport.setPath(root)
                htmlExport.createHTMLfiles()
                if let error = htmlExport.writeError { throw error }
            }
        }
        if !written.isEmpty { try Self.publish(batch, cancelled: cancelled) }
        for file in written {
            Self.record(file.path, relativeTo: root, seriesID: file.seriesID, kind: file.kind, in: seriesPaths)
        }
        return (!written.isEmpty, gaps)
    }

    private static func writeJPEG(_ image: NSImage, to path: String) throws {
        let properties: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: 0.9]
        guard let data = NSBitmapImageRep.representationOfImageReps(in: image.representations, using: .jpeg, properties: properties)
                ?? image.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) })?.representation(using: .jpeg, properties: properties),
              !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }

    /// The PDF of a structured report, made with dsr2html then the Decompress
    /// service in the temporary folder, kept for the next export.
    private static func structuredReportImage(_ image: DicomImage) -> NSImage? {
        guard let pdfPath = StructuredReportRenderer.pdf(for: image.completePath()) else { return nil }
        return (try? Data(contentsOf: URL(fileURLWithPath: pdfPath))).flatMap { NSImage(data: $0) }
    }

    /// The image as it is exported, or nil when its file is missing or gives no
    /// pixels: one image that cannot be read keeps no other from the export, and
    /// `gaps` says why it is not there. A frame with part of its pixels is
    /// exported, black where they end as in the viewer, which says so over it;
    /// here `gaps` does.
    private static func picture(of image: DicomImage, seriesID: Int, gaps: inout [ExportGap]) -> (DCMPix, NSImage)? {
        let path: String? = image.completePathResolved()
        guard let dcmPix = DCMPix(path: path, 0, 1, nil, Int(image.frameID?.int32Value ?? 0), seriesID,
                                  isBonjour: RemoteDicomDatabase.database(of: image) != nil, imageObj: image) else {
            let missing = path.map { !FileManager.default.fileExists(atPath: $0) } ?? true
            gaps.append(ExportGap(image, reason: CocoaError(missing ? .fileReadNoSuchFile : .fileReadCorruptFile).localizedDescription))
            return nil
        }
        applyKeptWindow(dcmPix, of: image)
        let problem: String? = dcmPix.missingPixelsReason ?? (dcmPix.notAbleToLoadImage ? MissingPixelsReason.reasonForUnreadableFrame() : nil)
        if let problem {
            gaps.append(ExportGap(image, reason: problem))
            guard dcmPix.frameIsShort, !dcmPix.notAbleToLoadImage else { return nil }
        }
        guard let picture = dcmPix.deliveredImage() else {
            if problem == nil { gaps.append(ExportGap(image, reason: MissingPixelsReason.reasonForUnreadableFrame())) }
            return nil
        }
        return (dcmPix, picture)
    }

    /// The window the viewer shows the image with, as the database keeps it:
    /// its own, or that of its series; nil for that of its file (KeptWindow).
    static func keptWindow(of image: DicomImage) -> KeptWindow? {
        let series = image.series
        return KeptWindow.shown(image: KeptWindow(width: image.windowWidth?.floatValue, storedLevel: image.windowLevel?.floatValue),
                                series: KeptWindow(width: series?.windowWidth?.floatValue, storedLevel: series?.windowLevel?.floatValue),
                                ofEachImage: DCMViewSettings.windowIsOfEachImage(modality: series?.modality))
    }

    /// The image made with the window the viewer shows it with. For every
    /// picture that leaves the database: these exports, the JPEG files of a
    /// drag, and the pages and the movies of the web portal.
    static func applyKeptWindow(_ dcmPix: DCMPix, of image: DicomImage) {
        if let window = keptWindow(of: image) {
            dcmPix.checkImageAvailble(window.width, dcmPix.calibratedWindowLevel(forStoredLevel: window.storedLevel))
        } else {
            dcmPix.checkImageAvailble(dcmPix.savedWW, dcmPix.savedWL)
        }
    }

    private static func patientFolder(_ study: DicomStudy, in folders: inout MediaPatientFolders) -> String {
        let uid = study.patientUID ?? ""
        let key = uid.isEmpty ? "study-\(ObjectIdentifier(study))" : "patient-\(uid)"
        return folders.folder(key: key, sanitizedName: ExportNaming.mediaName(study.name, patientID: study.patientID))
    }

    private static func publish(_ batch: ExportPublication, cancelled: () -> Bool) throws {
        do { try batch.publishMedia(confirm: { name in
            onMainRunLoopSync {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Export", comment: "")
                alert.informativeText = String(format: NSLocalizedString("Replace “%@” and all its contents?", comment: ""), name)
                alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
                alert.addButton(withTitle: NSLocalizedString("Replace", comment: ""))
                return alert.runModal() == .alertSecondButtonReturn
            }
        }, cancelled: cancelled) } catch let error as ExportPublication.PreviousContentsLeft {
            // The export itself is complete.
            report(error)
        }
    }

    /// What is missing from an export that ended, or is not whole in it. Not
    /// waited for: a medium is written meanwhile, by a thread that has the
    /// queues of the databases.
    static func present(_ gaps: [ExportGap]) {
        if gaps.isEmpty { return }
        onMainRunLoop {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("Some images were not exported, or not completely", comment: "JPEG, TIFF and movie export, HTML pages of a medium")
            alert.informativeText = String(format: NSLocalizedString("Images that are missing or incomplete: %ld. The others were exported.", comment: "%ld is the number of images; the list follows"), gaps.count)
            let list = NSTextView.scrollableTextView()
            list.frame = NSRect(x: 0, y: 0, width: 480, height: 160)
            if let text = list.documentView as? NSTextView {
                text.string = gaps.map { $0.image + ": " + $0.reason }.joined(separator: "\n")
                text.isEditable = false
            }
            alert.accessoryView = list
            alert.runModal()
        }
    }

    private static func report(_ error: Error) {
        if (error as? CocoaError)?.code == .userCancelled { return }
        let failure = error as NSError
        // An export run off the main thread waits, but not the main queue.
        onMainRunLoopSync { _ = NSAlert(error: failure).runModal() }
    }

    // MARK: The browser's commands

    /// The images of the thumbnails' selection, or of the study list's.
    @MainActor private static func selectedImages(of browser: BrowserController, sender: Any?, onlyImages: Bool) -> (images: [DicomImage], files: Int) {
        // The browser fills the array it is given with the selection's images.
        let selection = NSMutableArray()
        let files: Int
        if browser.isThumbnailMenuItem(sender) || browser.window?.firstResponder === browser.horos_oMatrix {
            files = (onlyImages ? browser.files(forDatabaseMatrixSelection: selection, onlyImages: true)
                                : browser.files(forDatabaseMatrixSelection: selection))?.count ?? 0
            if !onlyImages { NSLog("Files from contextual menu: %d", Int32(files)) }
        } else {
            files = (onlyImages ? browser.files(forDatabaseOutlineSelection: selection, onlyImages: true)
                                : browser.files(forDatabaseOutlineSelection: selection))?.count ?? 0
        }
        return (selection.compactMap { $0 as? DicomImage }, files)
    }

    /// File > Export > Movie: the selection's images, to a chosen folder.
    @MainActor func exportMovies(of browser: BrowserController, sender: Any?) {
        let panel = NSOpenPanel()
        let images = Self.selectedImages(of: browser, sender: sender, onlyImages: true).images
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = NSLocalizedString("Select the location where to export the Movie files:", comment: "")
        panel.prompt = NSLocalizedString("Choose", comment: "")
        panel.title = NSLocalizedString("Export", comment: "")
        panel.canCreateDirectories = true
        panel.accessoryView = browser.horos_exportQuicktimeView
        if panel.runModal() == .OK {
            exportSeries(of: images, to: panel.url?.path ?? "", html: (browser.horos_exportHTMLButton?.state ?? .off) != .off,
                         browser: browser, seriesPaths: nil)
        }
    }

    /// The selection's images as JPEG or TIFF files, one per image, in
    /// patient/study/series folders of a chosen folder.
    @MainActor func exportImages(of browser: BrowserController, as format: String, sender: Any?) {
        let panel = NSOpenPanel()
        var previousSeries = -1
        var serieCount: Int32 = 0
        var renames: [(old: String, new: String)] = []
        // HorosRasterSeriesFolder keeps the folders it gave out in these.
        let seriesFolderAssignments = NSMutableDictionary()
        let reservedSeriesPaths = NSMutableSet()

        let (images, fileCount) = Self.selectedImages(of: browser, sender: sender, onlyImages: false)
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = NSLocalizedString("Select the location where to export the image files:", comment: "")
        panel.prompt = NSLocalizedString("Choose", comment: "")
        panel.title = NSLocalizedString("Export", comment: "")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return }

        guard let path = panel.url?.path, !images.isEmpty,
              SelectionImageFormat(rawValue: format) != nil else { return }
        let files = FileManager.default
        var folders = MediaPatientFolders()
        let splash = Wait(string: NSLocalizedString("Export...", comment: ""), true)
        splash?.setCancel(true)
        splash?.showWindow(browser)
        splash?.progress()?.maxValue = Double(fileCount)
        var gaps: [ExportGap] = []
        var exported = 0
        do {
            defer { splash?.close() }
            let batch = try ExportPublication(directory: path)
            defer { batch.withdraw() }
            for curImage in images.prefix(fileCount) {
                try autoreleasepool {
                    defer { splash?.increment(by: 1) }
                    guard let series = curImage.series, let study = series.study else { throw CocoaError(.fileReadCorruptFile) }
                    let seriesID = Int(series.id?.int32Value ?? 0)
                    guard let (_, image) = Self.picture(of: curImage, seriesID: seriesID, gaps: &gaps) else { return }
                    let folder = Self.patientFolder(study, in: &folders)
                    var tempPath = batch.staging.appendingPathComponent(folder).path
                    let studyFolder = NSMutableString(format: "%@ - %@", formatted(study.studyName), formatted(study.id))
                    tempPath = (tempPath as NSString).appendingPathComponent(BrowserController.replaceNotAdmitted(studyFolder)! as String)

                    let seriesStr = NSMutableString(string: series.name ?? "series")
                    _ = BrowserController.replaceNotAdmitted(seriesStr)
                    let seriesFolder = HorosRasterSeriesFolder(seriesStr as String, series.id, tempPath,
                                                               series, seriesFolderAssignments, reservedSeriesPaths)
                    tempPath = (tempPath as NSString).appendingPathComponent(seriesFolder ?? "")

                    // Find the SERIES folder
                    if !files.fileExists(atPath: tempPath) {
                        try files.createDirectory(atPath: tempPath, withIntermediateDirectories: true, attributes: nil)
                    }

                    let imageNo = curImage.instanceNumber?.int32Value ?? 0
                    if previousSeries != seriesID {
                        previousSeries = seriesID
                        serieCount += 1
                    }

                    var dest = ExportNaming.imageFile(folder: tempPath, seriesCount: serieCount, imageNumber: imageNo, pathExtension: format, addDICOMDIR: false)
                    var attempt: Int32 = 2
                    while files.fileExists(atPath: dest) {
                        dest = ExportNaming.imageFile(folder: tempPath, seriesCount: serieCount, imageNumber: imageNo, pathExtension: format, addDICOMDIR: false, attempt: attempt)
                        attempt += 1
                    }
                    if attempt == 3 {
                        renames.append((ExportNaming.imageFile(folder: tempPath, seriesCount: serieCount, imageNumber: imageNo, pathExtension: format, addDICOMDIR: false),
                                        ExportNaming.imageFile(folder: tempPath, seriesCount: serieCount, imageNumber: imageNo, pathExtension: format, addDICOMDIR: false, attempt: 1)))
                    }

                    let data = format == SelectionImageFormat.jpeg.rawValue
                        ? NSBitmapImageRep.representationOfImageReps(in: image.representations, using: .jpeg, properties: [.compressionFactor: 0.9])
                        : image.tiffRepresentation
                    guard let data, !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: URL(fileURLWithPath: dest), options: .atomic)
                    exported += 1
                }
                if splash?.aborted() == true { throw CocoaError(.userCancelled) }
            }
            for rename in renames {
                try files.moveItem(atPath: rename.old, toPath: rename.new)
            }
            if exported > 0 { try Self.publish(batch) { splash?.aborted() == true } }
            Self.present(gaps)
        } catch {
            Self.report(error)
        }
    }
}
