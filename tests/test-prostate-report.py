#!/usr/bin/env python3
"""Check linked contours and the position and shape of an off-centre disc.

Compile the study adapter and the editor's PDF and export checks against
synthetic viewer and database records. Exercise the actual PNG, RTFD and PDF
round trips without opening windows or using a patient database. A series the
import split in several with the same UID verifies by instance and frame.

A second program has the whole editor, over a database whose drafts folder
cannot be written: the end of the session leaves a copy of the draft, linked to
its study, which is opened again as unsaved text and goes when it is saved or
discarded.
"""
from pathlib import Path
import subprocess
import tempfile

from isix_modules import module_flags

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
editor = (sources / 'ProstateReportEditor.swift').read_text()
placement = (sources / 'ReportImagePlacement.swift').read_text()

driver = r'''
import AppKit
import CryptoKit
import IsiXROI

final class ROI {
    enum Tool: Int { case tCPolygon = 11, tOPolygon, tPencil, tROI, tOval, tPlain }
    var type = Tool.tCPolygon
    var persistentID = UUID()
    var name: String? = "Disc", comments: String?
    var points: [CGPoint]? = [.init(x: 48, y: 48), .init(x: 112, y: 48), .init(x: 112, y: 112), .init(x: 48, y: 112)]
    static func points(of values: [CGPoint]) -> [CGPoint] { values }
    var isSpline = false, hidden = false
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0
    let rect = CGRect(x: 48, y: 48, width: 64, height: 64)
    let textureUpLeftCornerX = 0, textureUpLeftCornerY = 0, textureWidth = 0, textureHeight = 0
    var textureBuffer: UnsafePointer<UInt8>?
}

final class DicomStudy {
    var studyInstanceUID: String? = "1.2", patientUID: String? = nil, patientID: String? = "Synthetic", name: String? = nil
    var dateOfBirth: Date?, record = "synthetic://index/Study/p1"
    let isDeleted = false, isTemporaryID = false
    var objectID: DicomStudy { self }
    func uriRepresentation() -> URL { URL(string: record)! }
    var series: NSSet?
}
final class DicomSeries {
    let isDeleted = false, seriesDICOMUID: String? = "1.2.3", modality = "MR", id: NSNumber? = 1, name: String? = "MR"
    var study: DicomStudy?, images: NSSet?
}
final class DicomImage {
    let isDeleted = false, frameID: NSNumber? = 0, instanceNumber: NSNumber? = 1
    var sop = "1.2.3.4"
    func sopInstanceUID() -> String? { sop }
    var series: DicomSeries?
}

final class DCMPix {
    let frame = DicomImage()
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0
    func imageObj() -> DicomImage? { frame }
    func image() -> NSImage? {
        // A 24 mm white disc on black, its centre 16 pixels right and 12 up from the ROI centre.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 160, bitsPerSample: 8,
                                   samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
                                   colorSpaceName: .calibratedWhite, bytesPerRow: 160, bitsPerPixel: 8)!
        for y in 0..<160 {
            for x in 0..<160 {
                let dx = (Double(x) + 0.5 - 96) * pixelSpacingX
                let dy = (Double(y) + 0.5 - 68) * pixelSpacingY
                rep.bitmapData![160*y+x] = hypot(dx, dy) <= 12 ? 255 : 0
            }
        }
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

final class DicomDatabase {
    let baseDirPath: String? = CommandLine.arguments[1]
    func isLocal() -> Bool { true }
    var studies = [DicomStudy]()
    func studyEntity() -> String { "Study" }
    func objects(forEntity: String, predicate: NSPredicate) -> [Any]? { studies }
}
@MainActor enum BrowserDatabaseSource {
    static let process = BrowserDatabaseSource.self
    static let db = DicomDatabase()
    static func database(of study: DicomStudy) -> DicomDatabase? { db }
}
@MainActor final class ViewerController {
    var window: NSWindow?
    static var visible = [ViewerController]()
    static func getDisplayed2DViewers() -> [Any]? { visible }
    var study = DicomStudy()
    let pix = DCMPix()
    var rois = [ROI]()
    func currentStudy() -> DicomStudy? { study }
    func windowWillClose() -> Bool { false }
    func maxMovieIndex() -> Int { 1 }
    func pixList(_ phase: Int) -> Any { [pix] }
    func saveROI(_ phase: Int) { archive = rois }
    var archive = [ROI]()
    var sessionGraph: ViewerController { self }
    var processGraph: ViewerController { self }
    func roiArchives(of: [DicomImage], in: DicomDatabase) -> ViewerController { self }
    func storedArchive(of: DicomImage) -> ViewerController? { self }
}
enum RestrictedUnarchiver { static func unarchiveROIs(with rois: [ROI]) -> [Any]? { rois } }
enum ViewerROIArchiveStore { static func reference(of image: DicomImage) -> DicomImage { image } }
@MainActor enum IsiXViewerAdapter {
    static func roiLists(of view: ViewerController, phase: Int) -> [Any] { [view.rois] }
}
struct IsiXPluginHost {
    static let shared = Self()
    var identities: Self { self }
    let rawValue: UUID
    init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
    func id(of: ViewerController) -> Self { self }
    func id(of roi: ROI, in: Self) -> Self { Self(rawValue: roi.persistentID) }
}

// EDITOR
@MainActor struct ProstateReportEditor {
    typealias Draft = ProstateReport
    let target: ProstateReportStudy, report: Draft
    var pending: (report: Draft, aspects: ProstateReportStudy.PixelAspects, data: Data)?
    func lesionTitle(_ index: Int) -> String { "Lesion" }
    // PREVIEW_CHECK
}
// PDF_EDITOR

func checkDisc(_ pdf: Data, aspect: Double) {
    let document = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)!
    let page = document.page(at: 1)!
    let size = page.getBoxRect(.mediaBox).size
    let w = 2 * Int(size.width), h = 2 * Int(size.height)
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    context.scaleBy(x: 2, y: 2)
    context.drawPDFPage(page)
    let px = context.data!.assumingMemoryBound(to: UInt8.self)
    defer { withExtendedLifetime(context) {} }
    // The crop is the only solid black run wider than 100 pixels.
    let top = (0..<h).first { y in
        var run = 0
        for x in 0..<w {
            run = px[y*w+x] < 128 ? run + 1 : 0
            if run >= 100 { return true }
        }
        return false
    }!
    let left = (0..<w).first { px[top*w+$0] < 128 }!
    let right = (left..<w).first { px[top*w+$0] >= 128 }!
    let bottom = (top..<h).first { px[$0*w+left+3] >= 128 }!
    let width = right-left, height = bottom-top
    precondition(abs(Double(width)/Double(height) - aspect) < 0.025)
    precondition(abs(Double(width) - 2 * min(184, 144 * aspect)) <= 2)
    var disc = CGRect.null
    for y in (top+3)..<(bottom-3) {
        for x in (left+3)..<(right-3) where px[y*w+x] > 128 {
            disc = disc.union(CGRect(x: x-left, y: y-top, width: 1, height: 1))
        }
    }
    // The 65-pixel inclusive bounds expand to [15, 146) after the crop margin.
    precondition(disc.width > 30 && abs(disc.width-disc.height) <= 3)
    precondition(abs(disc.midX/Double(width) - 81.0/131) < 0.015)
    precondition(abs(disc.midY/Double(height) - 53.0/131) < 0.015)
    print("Aspect \(aspect), crop \(width)x\(height), disc \(disc)")
}

/// The draft of a study across what changes the identifier of its record, or its patient.
@MainActor func checkKeys(_ viewer: ViewerController) throws {
    let files = FileManager.default, study = viewer.study, database = BrowserDatabaseSource.db
    let folder = URL(fileURLWithPath: database.baseDirPath!).appendingPathComponent("Prostate Drafts.noindex")
    func names() -> [String] { try! files.contentsOfDirectory(atPath: folder.path).sorted() }
    func content(_ text: String) throws -> ProstateReport {
        let target = try ProstateReportStudy(viewer)
        var report = ProstateReport(studyKey: target.key)
        report.findings.fields[.impression] = text
        report.lesions = [.init()]
        report.lesions[0].images = [try target.illustration(target.candidates()[0])]
        return report
    }
    /// As the versions that counted the record in the key saved it.
    func former(_ text: String) throws -> URL {
        let values = [study.record, study.studyInstanceUID!, study.patientUID ?? "", study.patientID ?? ""]
        let key = SHA256.hash(data: Data(values.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(content(text))) as! [String: Any]
        object["studyKey"] = key
        var lesions = object["lesions"] as! [[String: Any]]
        var images = lesions[0]["images"] as! [[String: Any]]
        var source = images[0]["source"] as! [String: Any]
        source["studyKey"] = key
        images[0]["source"] = source
        lesions[0]["images"] = images
        object["lesions"] = lesions
        let file = folder.appendingPathComponent(key + ".json")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        return file
    }
    func found(_ text: String?) throws {
        let target = try ProstateReportStudy(viewer)
        guard case .draft(let report) = try target.open() else { preconditionFailure("Asks about the draft of the same patient") }
        precondition(report.findings.fields[.impression] == text && report.studyKey == target.key, "Expected \(text ?? "no draft")")
        if text != nil { try target.verify(report) }
    }
    func offered(_ patient: String?) throws -> (ProstateReportStudy, ProstateReportStudy.Saved) {
        let target = try ProstateReportStudy(viewer)
        guard case .otherIdentity(let saved) = try target.open() else { preconditionFailure("The draft is not offered") }
        precondition(saved.patient == patient)
        return (target, saved)
    }
    func uncertain() throws {
        guard case .uncertain = try ProstateReportStudy(viewer).open() else { preconditionFailure("Chose among drafts") }
    }
    func restart() throws {
        for name in names() { try files.removeItem(at: folder.appendingPathComponent(name)) }
        database.studies = [study]
    }
    study.name = "DOE"
    study.patientUID = "DOE-Synthetic"

    // The full rebuild, and the study deleted and received again.
    try restart()
    try ProstateReportStudy(viewer).write(content("kept"))
    for record in ["synthetic://other-index/Study/p1", "synthetic://other-index/Study/p2"] {
        study.record = record
        try found("kept")
    }
    // The correction of the patient's identity: asked first, and moved after.
    study.patientID = "Corrected"
    var (target, saved) = try offered("DOE · Synthetic")
    precondition(target.patient == "DOE · Corrected" && names().count == 1)
    try target.verify(target.resume(saved))
    precondition(names() == [target.file.lastPathComponent])
    try found("kept")
    // Another patient with the same study UID, whose study is in the database.
    let other = DicomStudy()
    (other.patientID, other.patientUID, other.record) = (study.patientID, study.patientUID, "synthetic://index/Study/p9")
    study.patientID = "Second"
    database.studies = [study, other]
    try found(nil)
    try ProstateReportStudy(viewer).write(content("second"))
    try found("second")
    precondition(names().count == 2)
    // Another study of the same patient.
    study.studyInstanceUID = "1.3"
    try found(nil)
    study.studyInstanceUID = "1.2"

    // A draft of a former version moves when it is first opened, once it can.
    try restart()
    var old = try former("former")
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    try found("former")
    precondition(names() == [old.lastPathComponent], "The draft was lost without being moved")
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try found("former")
    let place = try ProstateReportStudy(viewer).file.lastPathComponent
    precondition(names() == [place])
    // One left behind by a rebuild is known by its images, and does not say of whom it is.
    try restart()
    old = try former("orphan")
    study.record = "synthetic://third-index/Study/p1"
    (target, saved) = try offered(nil)
    let images = viewer.pix.frame.series!
    let elsewhere = DicomImage()
    elsewhere.sop = "9.9"
    images.images = NSSet(object: elsewhere)
    try found(nil)
    images.images = NSSet(object: viewer.pix.frame)
    other.series = NSSet(object: images)
    database.studies = [study, other]
    try uncertain()
    database.studies = [study]
    study.record = "synthetic://index/Study/p4"
    _ = try former("second orphan")
    study.record = "synthetic://third-index/Study/p1"
    try uncertain()
    precondition(names().count == 2)
    print("PASS drafts across rebuilds, identities and former versions")
}

@MainActor func run() throws {
    let viewer = ViewerController(), roi = ROI(), series = DicomSeries()
    let pix = viewer.pix
    viewer.study.series = NSSet(object: series)
    series.study = viewer.study
    series.images = NSSet(object: pix.frame)
    pix.frame.series = series
    viewer.rois = [roi]
    ViewerController.visible = [viewer]
    let target = try ProstateReportStudy(viewer)
    for (x, y) in [(1.0, 1.0), (0.5, 1.0), (1.0, 0.5)] {
        pix.pixelSpacingX = x
        pix.pixelSpacingY = y
        var report = ProstateReport(studyKey: target.key)
        let link = try target.illustration(target.candidates()[0])
        // Existing straight-sided attachments keep the original fingerprint.
        precondition(link.fingerprint == "350927d6224107b5ba34f2ae0b0d7d82579bfad65b8983ba638ea9b42556c9c5")
        report.lesions = [.init()]
        report.lesions[0].images = [link]
        try target.write(report)
        guard case .draft(let saved) = try target.open() else { preconditionFailure("The saved draft is not found") }
        let aspects = try target.verify(saved)
        var editor = ProstateReportEditor(target: target, report: saved)
        let pdf = try editor.makePDF(aspects: aspects)
        checkDisc(pdf, aspect: x/y)
        editor.pending = (saved, aspects, pdf)
        try editor.verifyPreview()
        func rejected(_ error: ProstateReport.Review) throws {
            do { try editor.verifyPreview(); preconditionFailure("Accepted edited source") }
            catch let actual as ProstateReport.Review { precondition(actual == error) }
        }
        pix.pixelSpacingX = x * 2
        try rejected(.edited)
        pix.pixelSpacingX = x
        roi.isSpline = true
        try rejected(.edited)
        roi.isSpline = false
        try editor.verifyPreview()
        roi.name = "Renamed"
        try rejected(.edited)
        roi.name = "Disc"
        roi.points![0].x += 1
        try rejected(.edited)
        roi.points![0].x -= 1
        roi.persistentID = UUID()
        try rejected(.missing)
        roi.persistentID = link.source.roi
        viewer.rois = []
        try rejected(.missing)
        viewer.rois = [roi]
        ViewerController.visible = []
        roi.pixelSpacingX = x
        roi.pixelSpacingY = y
        try editor.verifyPreview()
        roi.isSpline = true
        try rejected(.edited)
        roi.isSpline = false
        ViewerController.visible = [viewer]
    }
    for tool in [ROI.Tool.tCPolygon, .tOPolygon, .tPencil, .tROI] {
        roi.type = tool
        roi.isSpline = true
        var draft = ProstateReport(studyKey: target.key)
        draft.lesions = [.init()]
        draft.lesions[0].images = [try target.illustration(target.candidates()[0])]
        try target.verify(draft)
        roi.isSpline = false
        do { try target.verify(draft); precondition(tool == .tROI) }
        catch ProstateReport.Review.edited { precondition(tool != .tROI) }
    }
    // A series the import split by echo time: two of the study with the UID of the file.
    let echo = DicomSeries(), other = DicomImage()
    echo.study = viewer.study
    roi.type = .tCPolygon
    for (holder, second) in [(series, echo), (echo, series)] {
        holder.images = NSSet(object: pix.frame)
        second.images = NSSet(object: other)
        pix.frame.series = holder
        other.series = second
        viewer.study.series = NSSet(array: [series, echo])
        other.sop = "1.2.3.5"
        var draft = ProstateReport(studyKey: target.key)
        draft.lesions = [.init()]
        draft.lesions[0].images = [try target.illustration(target.candidates()[0])]
        func refused(_ error: ProstateReport.Review) throws {
            do { try target.verify(draft); preconditionFailure("Accepted a source of a split series") }
            catch let actual as ProstateReport.Review { precondition(actual == error) }
        }
        for visible in [[viewer], []] {
            ViewerController.visible = visible
            _ = try ProstateReportEditor(target: target, report: draft).makePDF(aspects: target.verify(draft))
            // The same instance and frame in both is an ambiguous origin.
            other.sop = "1.2.3.4"
            try refused(.missing)
            other.sop = "1.2.3.5"
            roi.name = "Renamed"
            try refused(.edited)
            roi.name = "Disc"
        }
        ViewerController.visible = [viewer]
    }
    try checkKeys(viewer)
    print("PASS linked contours, archived and live geometry, PDF disc proportions and placement")
}
try run()
'''

kept = r'''
@MainActor func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); exit(1) } }

@MainActor func run() throws {
    _ = NSApplication.shared
    let files = FileManager.default, viewer = ViewerController(), database = BrowserDatabaseSource.db, study = viewer.study
    study.name = "DOE"
    study.patientUID = "DOE-Synthetic"
    database.studies = [study]
    let folder = URL(fileURLWithPath: database.baseDirPath!).appendingPathComponent("Prostate Drafts.noindex")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    func lock(_ locked: Bool) throws { try files.setAttributes([.posixPermissions: locked ? 0o500 : 0o700], ofItemAtPath: folder.path) }
    func copies() -> [URL] { KeptReportDrafts.process.all(type: "json") }
    /// The end of the session, or a quit that asks and is answered Discard.
    func quit(_ editor: ProstateReportEditor, asking: Bool = false) -> Bool {
        UnsavedDrafts.allowQuit([editor], asking: asking) { _ in true }
    }
    func impression(_ editor: ProstateReportEditor) -> String? { editor.report.findings.fields[.impression] }
    func type(_ text: String, in editor: ProstateReportEditor) {
        editor.inputs[.impression]!.stringValue = text
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }
    /// The editor of the study, as the next run has it: the draft of the database, or the copy that is offered.
    func reopened(_ copy: ProstateReportStudy.Saved? = nil) throws -> ProstateReportEditor {
        for editor in ProstateReportEditor.editors.values { editor.windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
        let target = try ProstateReportStudy(viewer)
        if let copy { try ProstateReportEditor.openKept(copy, of: target, selected: nil) }
        else { ProstateReportEditor.openSaved(target, over: viewer, selected: nil) }
        let editor = ProstateReportEditor.editors[target.file]!
        editor.window?.orderOut(nil)
        return editor
    }
    func offered() throws -> [ProstateReportStudy.Saved] { try ProstateReportStudy(viewer).kept() }

    var editor = try reopened()
    type("in the database", in: editor)
    check(quit(editor) && !editor.hasUnsavedDraft && copies().isEmpty, "a draft the database takes leaves no copy")

    // The database cannot be written: twice, as when the first end of the session was called off.
    try lock(true)
    type("typed", in: editor)
    check(quit(editor), "the end of the session is held")
    type("typed at the end", in: editor)
    check(quit(editor) && copies().count == 1, "one copy of the draft: \(copies().count)")
    check(try! files.attributesOfItem(atPath: copies()[0].path)[.posixPermissions] as? Int == 0o600, "the copy is the user's alone")
    check(KeptReportDrafts.process.all().isEmpty, "the copy is taken for an RTF draft at launch")

    // Of its study alone; and of its patient, unless the reader says so.
    var found = try offered()
    check(found.count == 1 && found[0].patient == "DOE · Synthetic", "the copy is offered with its study")
    study.studyInstanceUID = "1.3"
    check(try offered().isEmpty, "the copy is offered with another study")
    study.studyInstanceUID = "1.2"
    study.patientID = "Second"
    let target = try ProstateReportStudy(viewer), other = DicomStudy()
    check(try offered().count == 1 && !target.isOfThisPatient(found[0]), "a corrected patient lost the copy, or it is taken for theirs")
    (other.patientID, other.patientUID, other.record) = ("Synthetic", study.patientUID, "synthetic://index/Study/p9")
    database.studies = [study, other]
    check(try offered().isEmpty, "the copy of another patient with the same study UID is offered")
    database.studies = [study]
    study.patientID = "Synthetic"

    // Opened again, still without a database to write: the text is unsaved, and stays in the copy.
    editor = try reopened(found[0])
    check(impression(editor) == "typed at the end" && editor.hasUnsavedDraft && editor.window!.isDocumentEdited, "the copy is not opened as unsaved text")
    check(editor.saved.findings.fields[.impression] == "in the database", "the draft of the database is not what the copy is compared with")
    type("and more", in: editor)
    check(quit(editor) && copies().count == 1, "the copy opened again leaves two")
    found = try offered()
    check(found[0].report.findings.fields[.impression] == "and more", "the copy has not the last text")

    // Saved: the copy goes.
    try lock(false)
    editor = try reopened(found[0])
    check(editor.saveDraft() && copies().isEmpty, "the copy stays after its draft is saved")
    check(impression(try reopened()) == "and more", "the text of the copy is not in the database")

    // Discarded: the copy goes, and the database is as it was.
    try lock(true)
    editor = try reopened()
    type("not wanted", in: editor)
    check(quit(editor) && copies().count == 1, "no copy")
    check(quit(editor, asking: true) && copies().isEmpty, "the copy stays after its draft is discarded")
    // Closed once it says what the database has.
    check(quit(editor) && copies().count == 1, "no copy")
    editor = try reopened(offered()[0])
    type("and more", in: editor)
    editor.report = editor.saved
    editor = try reopened()
    check(copies().isEmpty && impression(editor) == "and more", "a copy with nothing to save stays")

    // The database got a later draft before the copy was opened: the copy is saved over it, and it is kept.
    editor = try reopened()
    type("earlier", in: editor)
    check(quit(editor) && copies().count == 1, "no copy")
    let earlier = try offered()[0]
    editor.report = editor.saved
    try lock(false)
    // Without closing the window, which would take the copy away.
    ProstateReportEditor.editors.removeAll()
    editor = try reopened()
    type("later", in: editor)
    check(editor.saveDraft() && copies().count == 1, "the draft of the database takes away a copy that was not opened")
    editor = try reopened(earlier)
    check(editor.windowShouldClose(editor.window!), "the draft is not saved")
    check(impression(try reopened()) == "earlier" && copies().count == 1, "the copy is not saved, or the later draft is lost")
    editor = try reopened(offered()[0])
    check(impression(editor) == "later" && editor.saveDraft() && copies().isEmpty, "the later draft does not come back, or leaves a copy of the other")

    // Offered over the first viewer of the study, once for each time it is opened.
    try lock(true)
    type("offered", in: editor)
    check(quit(editor) && copies().count == 1, "no copy")
    ProstateReportEditor.editors.removeAll()
    func opened(_ study: DicomStudy) -> ViewerController {
        let viewer = ViewerController(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderFront(nil)
        (viewer.study, viewer.window) = (study, window)
        return viewer
    }
    /// Whether the images of `viewer` bring the question; it is answered `answer`.
    func asks(_ viewer: ViewerController, _ answer: NSApplication.ModalResponse = .alertThirdButtonReturn) -> Bool {
        ProstateReportEditor.imagesOpened(Notification(name: .OsirixViewerControllerDidLoadImages, object: viewer))
        guard let sheet = viewer.window?.attachedSheet else { return false }
        viewer.window?.endSheet(sheet, returnCode: answer)
        for _ in 0..<50 where viewer.window?.attachedSheet != nil { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return true
    }
    let first = opened(study), second = opened(study)
    check(asks(first) && copies().count == 1, "the copy is not offered as its study opens")
    check(!asks(first) && !asks(second), "the copy is offered again at another series or in another viewer")
    first.window?.close()
    second.window?.close()
    let again = opened(study)
    check(asks(again, .alertSecondButtonReturn) && copies().isEmpty, "the copy is not offered when the study opens again, or stays after Delete")
    again.window?.close()
    try lock(false)
    print("PASS PI-RADS draft kept at the end of the session, offered with its study and gone when saved or discarded")
}
try run()
'''

check = editor[editor.index('func verifyPreview()'):editor.index('    func windowShouldClose(')]
fields = editor[editor.index('private extension ProstateReport.Field'):editor.index('@MainActor final class ProstateReportEditor')]
pdf = editor[editor.index('private extension ProstateReportEditor'):]
driver = driver.replace('// PREVIEW_CHECK', check).replace('// PDF_EDITOR', fields + pdf)
with tempfile.TemporaryDirectory(prefix='prostate-report-') as directory:
    folder = Path(directory)
    main = folder / 'main.swift'
    main.write_text(placement[:placement.index('@objc(HorosReportImageKind)')] + driver)
    program = folder / 'test'
    drafts = (sources / 'UnsavedDrafts.swift').read_text()
    assert drafts.count('URL.applicationSupportDirectory') == 1
    copies = folder / 'UnsavedDrafts.swift'
    copies.write_text(drafts.replace('URL.applicationSupportDirectory', 'URL(fileURLWithPath: CommandLine.arguments[1])'))
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *module_flags('IsiXROI', folder), *module_flags('IsiXDatabase', folder),
                    sources / 'ProstateReportStudy.swift', sources / 'RichTextReportPDF.swift', copies,
                    main, '-o', program], check=True)
    subprocess.run([program, folder], check=True)

    whole = editor[:editor.index('extension ViewerController {')] + editor[editor.index('private extension ProstateReport.Field'):]
    for name in ('private static var editors', 'private var report', 'private var saved: Draft', 'private var inputs', 'private static func openKept(',
                 'private static func openSaved(', '@objc private static func imagesOpened('):
        assert whole.count(name) == 1, name
        whole = whole.replace(name, name.replace('private ', '', 1))
    session = folder / 'session'
    session.mkdir()
    (session / 'ProstateReportEditor.swift').write_text(whole)
    (session / 'main.swift').write_text(
        placement[:placement.index('@objc(HorosReportImageKind)')] + driver[:driver.index('// EDITOR')]
        + 'extension Notification.Name { static let OsirixViewerControllerDidLoadImages = Self("images") }\n' + kept)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *module_flags('IsiXROI', folder), *module_flags('IsiXDatabase', folder),
                    sources / 'ProstateReportStudy.swift', sources / 'RichTextReportPDF.swift', copies, *session.glob('*.swift'),
                    '-o', session / 'test'], check=True)
    (session / 'files').mkdir()
    subprocess.run([session / 'test', session / 'files'], check=True)
