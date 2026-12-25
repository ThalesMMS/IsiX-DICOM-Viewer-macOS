#!/usr/bin/env python3
"""The 2D viewer says that presentation states came with the study, and applies the one chosen.

A presentation state is in no list of series, so a viewer opened on images
somebody had marked said nothing of the marks. ViewerPresentationStates.swift
and GSPSDocument.swift are compiled here as they stand, in Swift 6, with the
IsiXImaging module and stand-ins for the viewer, the rows of the database and
the reading of a DICOM file (here JSON). It is checked that:

- with two states of the images shown, the title bar, the contextual menu and
  the ROI menu offer both, named and the most recent first;
- without any, or with one of another series only, none of the three has it;
- the one chosen is applied from its own file, with an image it refers to on
  screen, whatever the point in time; the image stays when it is one of them;
- the files are read away from the main thread, each once for the viewers of a
  study, and again when one changes;
- a state that arrives after the images is told, and those of a viewer that
  goes to another study, or shows images made from the series, are not offered.

No app and no DICOM file are needed: the fixture of tools/generate-gsps-fixture.py
is for the check in the application.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules
import objc_exception_guards

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc) and AppKit', file=sys.stderr)
    sys.exit(2)
SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'

STAGE = r'''
import AppKit
import IsiXImaging
import Synchronization

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) {}
let OsirixAddToDBNotificationImagesArray = "images"
extension Notification.Name {
    static let OsirixViewerControllerDidLoadImages = Notification.Name("loaded"), OsirixViewerDidChange = Notification.Name("changed")
    static let OsirixAddToDB = Notification.Name("added")
}

/// The files read, and whether any was on the main thread.
let reads = Mutex<(paths: [String], onMain: Bool)>(([], false))
extension GSPSDocument {
    static func document(contentsOfFile path: String?) -> GSPSDocument? {
        reads.withLock { $0.paths.append((path! as NSString).lastPathComponent); $0.onMain = $0.onMain || Thread.isMainThread }
        return FileManager.default.contents(atPath: path!).flatMap { GSPSDocument(json: $0) }
    }
}

enum FileRevision {
    static func cacheKey(forPath path: String) -> String? {
        (try? FileManager.default.attributesOfItem(atPath: path)).map { "\(path) \($0[.systemFileNumber]!) \($0[.modificationDate]!)" }
    }
}

final class DicomDatabase: NSObject { func isMainDatabase() -> Bool { true } }
final class DicomStudy: NSObject {
    var series: [DicomSeries] = []
    let isDeleted = false
    func presentationStateSeries() -> NSArray! { series.filter { DICOMSOPClass.isPresentationState($0.seriesSOPClassUID) } as NSArray }
}
final class DicomSeries: NSObject {
    let seriesSOPClassUID: String!, isDeleted = false
    weak var study: DicomStudy!
    var images: Set<AnyHashable>! = []
    init(_ sopClass: String, in study: DicomStudy) { seriesSOPClassUID = sopClass; self.study = study; super.init(); study.series.append(self) }
}
final class DicomImage: NSObject {
    let uid: String, path: String?
    let frameID: NSNumber!
    weak var series: DicomSeries!
    init(_ uid: String, frame: Int = 0, path: String? = nil, in series: DicomSeries) {
        (self.uid, self.path, self.series, frameID) = (uid, path, series, NSNumber(value: frame))
        super.init()
        series.images.insert(self)
    }
    func sopInstanceUID() -> String! { uid }
    func completePathResolved() -> String! { path }
}
enum DICOMSOPClass { static func isPresentationState(_ uid: String?) -> Bool { uid == "PR" } }

@MainActor final class ViewerController: NSObject {
    static var displayed: [ViewerController] = []
    nonisolated class func getDisplayed2DViewers() -> NSMutableArray! { NSMutableArray(array: MainActor.assumeIsolated { displayed }) }
    let window: NSWindow? = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    /// The images of each point in time, and the one shown.
    var times: [[DicomImage]] = [], shown: DicomImage?, postprocessed = false
    var applied: [String] = []
    var horos_movieCount: Int { times.count }
    func horos_fileList(at time: Int) -> NSMutableArray? { times.indices.contains(time) ? NSMutableArray(array: times[time]) : nil }
    func currentStudy() -> DicomStudy! { shown?.series.study }
    func currentImage() -> DicomImage! { shown }
    func isPostprocessed() -> Bool { postprocessed }
    func setImage(_ image: DicomImage!) { shown = image }
    func applyGrayscaleSoftcopyPresentationState(fromPath path: String) -> GSPSApplicationResult? {
        applied.append((path as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath: path) ? GSPSApplicationResult() : nil
    }
    func show(_ times: [[DicomImage]]) {
        (self.times, shown) = (times, times.first?.first)
        NotificationCenter.default.post(name: .OsirixViewerControllerDidLoadImages, object: self)
    }
    var notice: NSPopUpButton? { window!.titlebarAccessoryViewControllers.first?.view as? NSPopUpButton }
}
@MainActor enum StudyViewers {
    static var active: ViewerController?
    static func activeViewer() -> ViewerController? { active }
}
'''

DRIVER = r'''
import AppKit
import IsiXImaging

@MainActor var failures = 0
@MainActor func check(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL: \(message()) (line \(line))") }
}
/// Lets the readings under way end.
@MainActor func settle() async { for _ in 0..<30 { try? await Task.sleep(for: .milliseconds(5)) } }

let folder = CommandLine.arguments[1]
func write(_ name: String, label: String, created: String, references: [(String, [Int])], description: String = "", author: String = "") -> String {
    let object: [String: Any] = [
        "SOPClassUID": "1.2.840.10008.5.1.4.1.1.11.1", "SOPInstanceUID": "2.25." + name, "ContentLabel": label, "ContentDescription": description,
        // The name the application's DICOM reader gives the attribute.
        "ContentCreatorsName": author, "PresentationCreationDate": "20260131", "PresentationCreationTime": created,
        "ReferencedSeriesSequence": [["ReferencedImageSequence": references.map { uid, frames in
            ["ReferencedSOPInstanceUID": uid, "ReferencedFrameNumber": frames] as [String: Any] }]],
    ]
    let path = folder + "/" + name
    try! JSONSerialization.data(withJSONObject: object).write(to: URL(filePath: path))
    return path
}

@MainActor func run() async {
    _ = NSApplication.shared
    let main = NSMenu(), roi = NSMenu(title: "ROI"), roiItem = NSMenuItem(title: "ROI", action: nil, keyEquivalent: "")
    main.addItem(roiItem)
    roiItem.submenu = roi
    let apply = roi.addItem(withTitle: "Apply", action: nil, keyEquivalent: "")
    NSApp.mainMenu = main
    let states = ViewerPresentationStates.process
    states.install(in: roi, after: apply)
    check(roi.items.count == 2 && roi.items[1].isHidden, "the ROI menu offers states before any viewer")

    /// The titles each of the three places offers; nil where there is nothing.
    func offered(_ viewer: ViewerController) -> (notice: [String]?, contextual: [String]?, roi: [String]?) {
        StudyViewers.active = viewer
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
        let contextual = NSMenu()
        states.addCommand(to: contextual, in: viewer)
        return (viewer.notice?.menu.map { $0.items.dropFirst().map(\.title) }, contextual.items.first?.submenu?.items.map(\.title),
                roi.items[1].isHidden ? nil : roi.items[1].submenu?.items.map(\.title))
    }
    func all(_ viewer: ViewerController, are titles: [String]?, _ message: String, line: Int = #line) {
        let found = offered(viewer)
        check(found.notice == titles && found.contextual == titles && found.roi == titles, "\(message): \(found)", line: line)
    }

    // A CT of three slices with two states, and one of another series.
    let study = DicomStudy(), ct = DicomSeries("CT", in: study), other = DicomSeries("CT", in: study), pr = DicomSeries("PR", in: study)
    let slices = (1...3).map { DicomImage("ct.\($0)", in: ct) }, scout = DicomImage("scout", in: other)
    let lung = write("lung", label: "LUNG", created: "090000", references: [("ct.1", [])], description: "Nodule", author: "Silva^Maria")
    let bone = write("bone", label: "BONE", created: "100000", references: [("ct.3", [1])])
    let elsewhere = write("elsewhere", label: "ELSEWHERE", created: "110000", references: [("away", [])])
    for path in [lung, bone, elsewhere] { _ = DicomImage((path as NSString).lastPathComponent, path: path, in: pr) }
    let viewer = ViewerController()
    ViewerController.displayed = [viewer]
    viewer.show([slices])
    NotificationCenter.default.post(name: .OsirixViewerDidChange, object: viewer)
    await settle()
    let both = ["BONE (2026-01-31 10:00:00)", "LUNG \u{2013} Nodule \u{2013} Silva Maria (2026-01-31 09:00:00)"]
    all(viewer, are: both, "two states of the images shown")
    check(viewer.notice?.menu?.items.first?.title.contains("2") == true, "the title bar does not say how many")
    check(reads.withLock { !$0.onMain && $0.paths.sorted() == ["bone", "elsewhere", "lung"] }, "the files read: \(reads.withLock { $0 })")

    // Chosen in the ROI menu: its file, on an image it is of.
    func choose(_ item: NSMenuItem?) { if let item { _ = (item.target as? NSObject)?.perform(item.action, with: item) } }
    choose(roi.items[1].submenu?.items.first)
    check(viewer.applied == ["bone"] && viewer.shown === slices[2], "chosen: \(viewer.applied), on \(viewer.shown?.uid ?? "none")")
    viewer.shown = slices[0]
    choose(viewer.notice?.menu?.items.last)
    check(viewer.applied == ["bone", "lung"] && viewer.shown === slices[0], "chosen: \(viewer.applied), on \(viewer.shown?.uid ?? "none")")

    // A second viewer of the study, of the series no state is of: nothing is offered, and no file read again.
    let second = ViewerController()
    second.show([[scout]])
    await settle()
    all(second, are: nil, "a series no state refers to")
    second.show([slices])
    await settle()
    all(second, are: both, "the second viewer, on the series marked")
    check(reads.withLock { $0.paths.count } == 3, "a file was read again: \(reads.withLock { $0.paths })")
    second.postprocessed = true
    NotificationCenter.default.post(name: .OsirixViewerDidChange, object: second)
    await settle()
    all(second, are: nil, "images made from the series")

    // One written again is read again, and one that arrives after the images is told.
    _ = write("bone", label: "BONE 2", created: "100000", references: [("ct.3", [1]), ("ct.2", [])])
    let late = DicomImage("late", path: write("late", label: "LATE", created: "120000", references: [("ct.2", [])]), in: pr)
    NotificationCenter.default.post(name: .OsirixAddToDB, object: DicomDatabase(), userInfo: [OsirixAddToDBNotificationImagesArray: [late]])
    await settle()
    all(viewer, are: ["LATE (2026-01-31 12:00:00)", "BONE 2 (2026-01-31 10:00:00)", both[1]], "a state that arrives later")
    check(reads.withLock { $0.paths.count } == 5, "read: \(reads.withLock { $0.paths })")

    // A study without states, in the same window.
    let plain = DicomStudy(), plainCT = DicomSeries("CT", in: plain)
    viewer.show([[DicomImage("plain", in: plainCT)]])
    await settle()
    all(viewer, are: nil, "a study without presentation states")

    // Points in time: the state is of the second one, by frame.
    let heart = DicomStudy(), beats = DicomSeries("CT", in: heart), marks = DicomSeries("PR", in: heart)
    let first = (0..<2).map { DicomImage("phase.1", frame: $0, in: beats) }, next = (0..<2).map { DicomImage("phase.2", frame: $0, in: beats) }
    _ = DicomImage("systole", path: write("systole", label: "SYSTOLE", created: "", references: [("phase.2", [2])]), in: marks)
    viewer.show([first, next])
    await settle()
    all(viewer, are: ["SYSTOLE (2026-01-31)"], "a state of another point in time")
    choose(viewer.notice?.menu?.items.last)
    check(viewer.shown === next[1] && viewer.applied.last == "systole", "the image of the state is not on screen: \(viewer.shown?.uid ?? "none")")

    if failures == 0 { print("ok") }
    exit(failures == 0 ? 0 : 1)
}
@main struct Main { static func main() async { await run() } }
'''

with tempfile.TemporaryDirectory(prefix='horos-viewer-states-') as directory:
    work = Path(directory)
    (work / 'stage.swift').write_text(STAGE)
    (work / 'driver.swift').write_text(DRIVER)
    (work / 'guards.swift').write_text(objc_exception_guards.source())
    # The SOP classes are a stand-in.
    states = (SOURCES / 'ViewerPresentationStates.swift').read_text(encoding='utf-8')
    (work / 'states.swift').write_text(states.replace('import IsiXDICOMFile\n', ''))
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-exceptions', str(SOURCES / 'HorosObjCException.m'), '-o', str(work / 'exceptions.o')], check=True, timeout=120)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-suppress-warnings', '-module-cache-path', str(work / 'cache'),
                            '-import-objc-header', str(SOURCES / 'HorosObjCException.h'), *isix_modules.module_flags('IsiXImaging', work / 'internal'),
                            str(work / 'states.swift'), str(SOURCES / 'GSPSDocument.swift'), str(SOURCES / 'VOILookupTable.swift'), str(work / 'stage.swift'), str(work / 'driver.swift'),
                            str(work / 'guards.swift'), str(work / 'exceptions.o'), '-o', str(work / 'check')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: the sources do not compile with their doubles\n' + built.stderr[-4000:])
    (work / 'files').mkdir()
    run = subprocess.run([str(work / 'check'), str(work / 'files')], capture_output=True, text=True, timeout=60)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        sys.exit((run.stdout + run.stderr).strip()[-3000:] or f'FAIL: ended with {run.returncode}')
print('PASS: a viewer says which presentation states came with the study for its images, and applies the one chosen')
