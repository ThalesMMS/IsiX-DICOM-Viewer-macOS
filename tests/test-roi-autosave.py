#!/usr/bin/env python3
"""A 2D viewer saves its ROIs while the series is open.

They reached the disk only when the window closed or changed series, and a
crash took every measure drawn since. ViewerROIAutosave.swift runs whole over
stand-ins of the viewer and of the writing (ViewerROIArchives.saveWhileShown,
which test-roi-volume-persistence.py runs), with the real DeferredCalls and
the real ROIAutosaveSchedule at a tenth of a second for each five; the rule
itself has its own tests in IsiXROI. It is checked that:

* a ROI added, changed or removed in the viewer is saved after a pause, once
  for a burst of changes, and nothing is without an edit;
* a change in another viewer, or with the ROIs not saved by preference, or in
  a viewer that closes, saves nothing;
* no save falls in a drag, and leaving the application saves at once;
* when files of a study are about to leave the database, its viewers and no
  others save at once, with the saves of the series they left;
* a series with lengths across slices and one of a shared database are saved
  only when the application is left;
* the copies of ROIs that resampled images are opened with are told from what
  was drawn or changed on these, until the viewer leaves them;
* the ROIs a save reads to compare are not taken for edits, which made each
  save ask for another without end;
* the database hears of the last file once, when the viewer leaves the series,
  and an edit still waiting then is left to the save of that moment; a shared
  one, which was sent the file, is not sent it again.

In the sources: the viewer's series load tells it of the series shown and left,
on the right sides of the save it makes.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'

DOUBLES = r'''
import AppKit
extension Notification.Name {
    static let OsirixAddROI = Notification.Name("add"), OsirixROIChange = Notification.Name("change")
    static let OsirixRemoveROI = Notification.Name("remove"), OsirixROIRemovedFromArray = Notification.Name("removed")
}
func assumeMainActor<Value>(_ value: Value, _ body: @MainActor (Value) -> Void) {
    nonisolated(unsafe) let value = value
    MainActor.assumeIsolated { body(value) }
}
func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) { DispatchQueue.main.async(execute: body) }

public class DCMView: NSObject {
    var mouseDragging = false
    weak var viewer: ViewerController?
    func windowController() -> Any? { viewer }
}
public class ROI: NSObject { var curView: DCMView?; init(_ view: DCMView?) { curView = view } }
struct DCMPix { let generated: Bool }
public class NSManagedObject: NSObject { var objectID: ObjectIdentifier { ObjectIdentifier(self) } }
typealias NSManagedObjectID = ObjectIdentifier
final class DicomStudy: NSManagedObject {}
final class DicomSeries: NSManagedObject { let study: DicomStudy?; init(_ study: DicomStudy) { self.study = study } }
final class DicomImage: NSManagedObject { let series: DicomSeries?; init(_ series: DicomSeries) { self.series = series } }
enum ViewerOpener {
    static func study(of row: NSManagedObject?) -> DicomStudy? { row as? DicomStudy ?? (row as? DicomSeries ?? (row as? DicomImage)?.series)?.study }
}
@MainActor final class DicomDatabase { private let isShared = RemoteDicomDatabase.isShared; func isLocal() -> Bool { !isShared } }
/// The silence the save reads the stored ROIs in: a ROI read outside it says it changed, of no view.
@MainActor enum ROISaveJob {
    static var isSilent = false
    static func readingSilently(_ body: () -> Void) { isSilent = true; body(); isSilent = false }
    /// The images of the series left whose save still runs, and which of them were asked to finish, after how many saves.
    static var left: [DicomImage] = [], finished: [DicomImage] = [], savesBefore = -1
    static func finishRunning(where isLeaving: (DicomImage) -> Bool) {
        finished = left.filter(isLeaving)
        savesBefore = ViewerROIArchives.saved.count
    }
}
enum RemoteDicomDatabase {
    @MainActor static var isShared = false
    @MainActor static func database(of image: NSManagedObject?) -> DicomDatabase? { isShared ? DicomDatabase() : nil }
}
enum ROINameCatalog { static let savesROIs = "SAVEROIS" }
final class Preferences { var saves = true; subscript(key: String) -> Bool { saves } }
@MainActor struct Graph { var preferences: Preferences { ROIAutosaveProbe.preferences } }
@MainActor enum ROIAutosaveProbe { static let preferences = Preferences(); static var active = true }
@MainActor public class ViewerController: NSObject {
    var horos_windowWillClose = false, horos_maxMovieIndex: Int16 = 1
    var sessionGraph: Graph { Graph() }
    let view = DCMView()
    var hasLengths = false
    override init() { super.init(); view.viewer = self }
    let study = DicomStudy()
    private(set) lazy var image = DicomImage(DicomSeries(study))
    final class Registry { var viewers: [ViewerController]? }
    static let viewerRegistry = Registry()
    func horos_fileList(at index: Int) -> NSMutableArray? { [image] }
    /// An image of a file, and one computed from it, with their ROIs.
    var rois = [NSMutableArray(), NSMutableArray()]
    func horos_pixArray(_ movie: Int) -> [DCMPix] { [DCMPix(generated: false), DCMPix(generated: true)] }
    func horos_roiList(at movie: Int) -> NSMutableArray? { NSMutableArray(array: rois) }
    func imageViews() -> NSArray! { [view] }
}
@MainActor enum ViewerVolumeLengths { static func anchors(of viewer: ViewerController, movieIndex: Int) -> [Int] { viewer.hasLengths ? [1] : [] } }
@MainActor enum ViewerROIArchives {
    static var saved: [ObjectIdentifier] = [], file = "/dev/null"
    static func saveWhileShown(_ viewer: ViewerController, movieIndex: Int, isBusy: @escaping () -> Bool, ended: @escaping (String, DicomDatabase) -> Void) {
        saved.append(ObjectIdentifier(viewer))
        if !ROISaveJob.isSilent { NotificationCenter.default.post(name: .OsirixROIChange, object: ROI(nil)) }
        ended(file, DicomDatabase())
    }
    static func completes(_ body: () -> Void) -> Bool { body(); return true }
}
enum IngestPreset { case generated, generatedQuiet }
@MainActor struct DatabaseIngest {
    static let process = DatabaseIngest()
    static var announced: [String] = []
    func index(_ paths: [String], preset: IngestPreset, in database: DicomDatabase) -> [Any]? { if preset == .generated { Self.announced += paths }; return nil }
}
@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); failures += 1 } }
'''

DRIVER = r'''
import AppKit

@MainActor func turn(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
@MainActor func saves() -> Int { defer { ViewerROIArchives.saved = [] }; return ViewerROIArchives.saved.count }
@MainActor func post(_ name: Notification.Name, _ object: Any?) { NotificationCenter.default.post(name: name, object: object) }

@MainActor func run() {
    // A pause is 0.1 s here, two saves are 0.6 s apart, and a drag is looked at each 0.02 s.
    let viewer = ViewerController(), other = ViewerController()
    let roi = ROI(viewer.view)
    ViewerROIAutosave.seriesShown(in: viewer)
    turn(0.3)
    check(saves() == 0, "saved without an edit")
    for _ in 0..<5 { post(.OsirixROIChange, roi); turn(0.03) }
    check(saves() == 0, "saved between two changes")
    turn(0.3)
    check(saves() == 1, "a burst of changes is not one save")
    turn(0.8)
    check(saves() == 0, "saved again without an edit")

    for (name, object) in [(Notification.Name.OsirixAddROI, viewer.view as Any?), (.OsirixRemoveROI, roi), (.OsirixROIRemovedFromArray, nil), (.OsirixROIChange, ROI(nil))] {
        post(name, object)
        turn(0.8)
        check(saves() == 1, "\(name.rawValue) is not saved")
    }
    post(.OsirixROIChange, ROI(other.view))
    turn(0.8)
    check(saves() == 0, "a ROI of another viewer is saved")
    ROIAutosaveProbe.preferences.saves = false
    post(.OsirixROIChange, roi)
    turn(0.8)
    check(saves() == 0, "saved with the ROIs not saved by preference")
    ROIAutosaveProbe.preferences.saves = true

    // A send or an export of the study: its viewers, before the pause ends.
    ViewerROIAutosave.seriesShown(in: other)
    ViewerController.viewerRegistry.viewers = [viewer, other]
    ROISaveJob.left = [viewer.image, other.image]
    for row in [viewer.study, viewer.image.series!, viewer.image] as [Any] {
        post(.OsirixROIChange, roi)
        ViewerROIAutosave.saveNow(studiesOf: [row, "a study of a node"])
        check(ViewerROIArchives.saved == [ObjectIdentifier(viewer)], "\(row): the ROIs of its viewer, and of no other, are not saved at once")
        check(ROISaveJob.finished == [viewer.image] && ROISaveJob.savesBefore == 1, "\(row): the saves under way are not finished after")
        turn(1.5)
        _ = saves()
    }
    ROISaveJob.finished = []
    ViewerROIAutosave.saveNow(studiesOf: [DicomStudy()])
    ViewerROIAutosave.saveNow(studiesOf: [])
    check(saves() == 0 && ROISaveJob.finished.isEmpty, "a study no viewer shows is saved")

    // The copies of ROIs that resampled images opened with: those of the files until one is changed.
    let ofFile = ROI(viewer.view), copy = ROI(viewer.view), edited = ROI(viewer.view)
    viewer.rois[0].add(ofFile); viewer.rois[1].addObjects(from: [copy, edited])
    ViewerROIAutosave.noteCopies(in: viewer)
    let drawn = ROI(viewer.view)
    viewer.rois[1].add(drawn)
    func copies() -> [Bool] { [ofFile, copy, edited, drawn].map { ViewerROIAutosave.isUntouchedCopy($0, in: viewer) } }
    check(copies() == [false, true, true, false], "the copies noted are \(copies())")
    post(.OsirixROIChange, edited)
    check(copies() == [false, true, false, false], "a copy that was changed is still one: \(copies())")
    turn(0.8)
    _ = saves()
    check(copies()[1] && !ViewerROIAutosave.isUntouchedCopy(copy, in: other), "a save, or another viewer, changes them")
    ViewerROIAutosave.seriesShown(in: viewer)
    check(!copies().contains(true), "the copies of the series left are those of the next one")
    turn(0.7)

    viewer.view.mouseDragging = true
    post(.OsirixROIChange, roi)
    turn(0.3)
    post(NSApplication.didResignActiveNotification, NSApp)
    check(saves() == 0, "saved in a drag")
    viewer.view.mouseDragging = false
    turn(0.1)
    check(saves() == 1, "not saved after the drag")
    post(.OsirixROIChange, roi)
    post(NSApplication.didResignActiveNotification, NSApp)
    check(saves() == 1, "leaving the application does not save at once")
    post(NSApplication.didResignActiveNotification, NSApp)
    check(saves() == 0, "leaving it saves without an edit")

    for wait in ["lengths", "shared"] {
        viewer.hasLengths = wait == "lengths"
        RemoteDicomDatabase.isShared = wait == "shared"
        turn(0.7)
        post(.OsirixROIChange, roi)
        turn(0.3)
        check(saves() == 0, "\(wait): saved while the application is used")
        post(NSApplication.didResignActiveNotification, NSApp)
        check(saves() == 1, "\(wait): not saved when the application is left")
    }
    RemoteDicomDatabase.isShared = false

    check(DatabaseIngest.announced.isEmpty, "announced while the series is shown")
    turn(0.7)
    post(.OsirixROIChange, roi)
    ViewerROIAutosave.seriesLeaves(viewer)
    ViewerROIAutosave.seriesLeft(viewer)
    ViewerROIAutosave.seriesLeft(viewer)
    check(DatabaseIngest.announced == ["/dev/null"], "announced when the series is left: \(DatabaseIngest.announced)")
    turn(0.3)
    check(saves() == 0, "an edit of the series left is saved in the next one")

    RemoteDicomDatabase.isShared = true
    ViewerROIAutosave.seriesShown(in: viewer)
    post(.OsirixROIChange, roi)
    post(NSApplication.didResignActiveNotification, NSApp)
    ViewerROIAutosave.seriesLeaves(viewer)
    ViewerROIAutosave.seriesLeft(viewer)
    check(saves() == 1 && DatabaseIngest.announced.count == 1, "a file of a shared database is sent again: \(DatabaseIngest.announced)")
    RemoteDicomDatabase.isShared = false

    ViewerROIAutosave.seriesShown(in: viewer)
    post(.OsirixROIChange, roi)
    viewer.horos_windowWillClose = true
    turn(0.3)
    check(saves() == 0, "a viewer that closes saves")
    ViewerROIAutosave.seriesLeaves(other)
    ViewerROIAutosave.seriesLeft(other)
    print(failures == 0 ? "ok" : "\(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
_ = NSApplication.shared
MainActor.assumeIsolated { run() }
'''


def main():
    schedule = (root / 'Modules/IsiXROI/Sources/ROIAutosaveSchedule.swift').read_text(encoding='utf-8')
    for name, seconds in (('pause', '0.1'), ('interval', '0.6'), ('longest', '2'), ('dragCheck', '0.02')):
        schedule, count = re.subn(r'(static let %s: TimeInterval = )\d+' % name, r'\g<1>' + seconds, schedule)
        assert count == 1, name
    autosave = (sources / 'ViewerROIAutosave.swift').read_text(encoding='utf-8').replace('import IsiXPreferences\n', '').replace('import IsiXROI\n', '')
    assert autosave.count('NSApp.isActive') == 1
    autosave = autosave.replace('NSApp.isActive', 'ROIAutosaveProbe.active')
    with tempfile.TemporaryDirectory(prefix='roi-autosave-') as folder:
        work = Path(folder)
        for name, text in {'schedule.swift': schedule, 'autosave.swift': autosave, 'doubles.swift': DOUBLES, 'main.swift': DRIVER}.items():
            (work / name).write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', *(str(work / name) for name in ('schedule.swift', 'autosave.swift', 'doubles.swift', 'main.swift')),
                                str(sources / 'DeferredCalls.swift'), str(sources / 'IdentityToken.swift'), '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the automatic save does not compile with its doubles\n' + '\n'.join(line for line in built.stderr.splitlines() if ' error: ' in line)[:6000])
            return 1
        ran = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        print((ran.stdout + ran.stderr).strip()[-3000:])
        if ran.returncode:
            return 1
    load = (sources / 'ViewerSeriesLoad.swift').read_text(encoding='utf-8')
    release = load[load.index('func finalize(viewerStays: Bool)'):]
    order = [release.find(part) for part in ('ViewerROIAutosave.seriesLeaves(viewer)', 'viewer.saveROI(movieIndex, later: true)', 'ViewerROIAutosave.seriesLeft(viewer)',
                                             'horos_setRoiList(nil')]
    shown = load[load.index('private func replace(_ given'):]
    if -1 in order or order != sorted(order) or not 0 <= shown.find('viewer.loadROI(0)') < shown.find('ViewerROIAutosave.seriesShown(in: viewer)'):
        print('FAIL: the series load does not tell the automatic save of the series it shows and leaves')
        return 1
    # The commands that send, route, export, burn or mail the files of the selection list them with SelectedFiles.
    selection = (sources / 'DICOMFolderExport.swift').read_text(encoding='utf-8')
    selection = selection[selection.index('@MainActor init(of browser: BrowserController, thumbnails: Bool, onlyImages: Bool) {'):]
    saved = selection.find('ViewerROIAutosave.saveNow(studiesOf:')
    if not selection.index('if !onlyImages {') < saved < selection.index('browser.files(forDatabaseMatrixSelection'):
        print('FAIL: the files of the selection are listed before the ROIs of the open viewers are written')
        return 1
    for name, count in {'BrowserController+Network.swift': 1, 'BrowserController+Autorouting.swift': 1, 'BrowserController+DICOMExport.swift': 1, 'MailExport.swift': 1, 'DICOMFolderExport.swift': 1}.items():
        text = (sources / name).read_text(encoding='utf-8')
        if len(re.findall(r'SelectedFiles\(of: .*onlyImages: false\)', text)) != count:
            print(f'FAIL: {name} no longer lists the files it takes out with SelectedFiles')
            return 1
    print('PASS: the ROIs of an open series are saved in a pause, when the application is left and when the files of its study are taken out, and at no other time')
    return 0


if __name__ == '__main__':
    sys.exit(main())
