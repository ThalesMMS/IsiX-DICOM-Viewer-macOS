#!/usr/bin/env python3
"""A workspace that opens only part of its viewers tiles them anew.

A study's workspace can hold viewers of series no longer in the database,
or, if saved before each patient kept only its own viewers, of another
patient, which -databaseOpenStudy: skips. Opening that study restored the
remaining viewer at the frame its column had in the whole layout: a lone
viewer took the right half of the screen, the left column empty, unless the
deferred automatic tiling happened to run after it. A layout saved as part
of a larger one carries no frames at all. When fewer viewers are restored
than the workspace holds, or they have no frames, the loader
of the browser's ViewerOpener (ViewerOpener.swift) applies none of the saved
frames, keeps the tiling of the whole layout out of
LastWindowsTilingRowsColumns, and tiles the viewers it opened at the end.

The series of the entries are looked for by ViewerWorkspaceArchiver.series,
compiled here as it is on rows of an in-memory database. A copy of a study
made under another patient keeps its identifiers: the two series found by them
were taken for an ambiguity, and neither study opened again. Each study now
restores its own series, and a prior study of the same patient is still found,
while two equal series of one study stay ambiguous.

A layout of which no viewer can be restored leaves the study to its hanging
protocol: the opening stopped there, with an alert and no image. The frame of
an entry is chosen by ViewerWorkspaceArchiver.selection, run here on images of
a shared database, whose files are not on this computer before a viewer
downloads them, and of a local one, where a missing file still refuses. A
layout that came with its study, in a DICOM SR of another database or of the
index before it was rebuilt, names the images of this one.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ViewerOpener.swift').read_text(encoding='utf-8')
start = source.index('    private func restoreWorkspace(of currentStudy: DicomStudy?, request: ViewerOpeningRequest? = nil) -> Bool {')
loader = source[start:source.index('\n    }\n', start)]
assert loader.index('guard !seriesToOpen.isEmpty') < loader.index('ViewerController.closeAllWindows()')
assert 'ViewerWorkspaceArchiver.series(uid, of: dict, for: currentStudy, exactPatient: exactPatient)' in loader, \
    'the series of an entry are looked for in another way than the one checked below'
assert 'N2ManagedObjectContextPerformAndWait(currentStudy.managedObjectContext)' in loader and 'NSFetchRequest' not in loader, \
    'the series are looked for in the database shown, not in that of the study'
assert 'let exactPatient = dict["imageReference"] != nil' in loader
# A series saved without how it was shown keeps the window and the framing it
# opens with: absent numbers read as zeros.
assert 'let presented = ViewerWorkspaceEntry.hasPresentation(dict)' in loader and 'if presented { v?.cancelOpeningScaleToFit() }' in loader
assert '} else if presented {\n                v?.setImageIndex(' in loader and '            if presented {\n                wl = ' in loader
assert loader.index('if !presented {') < loader.index('v?.setScaleValue(scale * factor)')
assert loader.count('v?.setWL(') == 1 and source.count('contains(where: ViewerWorkspaceEntry.isExplicit)') == 1
assert 'defer {' in loader and 'alert.beginSheetModal(' in loader
assert loader.count('return false') == 2 and 'return restored > 0 && explicit' in loader and not [l for l in loader.splitlines() if l.strip() == 'return'], \
    'the restore does not say whether a viewer is on screen'
# The user may keep the viewers there are, for the ROIs drawn on slices that no file has: nothing opens, nor is said to be missing.
kept = loader[loader.index('if !ViewerUnstoredROIs.allowsLeaving('):loader.index('ViewerController.closeAllWindows()')]
assert loader.index('incomplete = explicit && ') < loader.index(kept) and kept.index('incomplete = false') < kept.index('return true'), \
    'a study opens over the viewers the user keeps, or its layout is said to be restored in part'
failed = loader.index('v.window?.close()')
assert failed < loader.index('restored += 1'), 'a viewer closed for want of its image counts as restored'
opening = source[source.index('    func openStudy('):]
opening = opening[:opening.index('\n    }\n')]
fallback = opening.index('if restoreWorkspace(of: currentStudy, request: request) { return }')
assert fallback < opening.index('openByHangingProtocol(currentStudy, request: request)'), 'a study without a viewer to restore does not open'
# The layout of a study opened in part is kept while its viewers close, with
# the other ways to close them all: only a request replaces it (the decision is
# ViewerWindowsState.replacesLayout, tested in its module).
saving = (root / 'Horos/Sources/ViewerWorkspaceArchiver.swift').read_text(encoding='utf-8')
registry = (root / 'Horos/Sources/ViewerRegistry.swift').read_text(encoding='utf-8')
navigation = (root / 'Horos/Sources/ViewerOpener+Navigation.swift').read_text(encoding='utf-8')
patient = navigation[navigation.index('    private func changePatient('):]
patient = patient[:patient.index('\n    }\n')]
for closing, name in ((patient, 'the next patient'), (registry[registry.index('func closeAllWindows('):], 'the closing of every viewer')):
    assert 'ViewerWorkspaceArchiver(processGraph: processGraph).save(for: .automatic)' in closing and 'saveWindowsState' not in closing, \
        f'{name} saves the layout as if the user had asked for it'
    assert closing.index('.save(for: .automatic)') < closing.index('orderOut('), f'{name} saves the layout of windows already gone'
assert saving.count('ViewerWindowsState.replacesLayout(savedFor: reason, automaticSave: automaticSave, isProtected: ') == 2
assert 'isClosingAllWindows' not in saving, 'the reason of a save is guessed from the windows'
facade = (root / 'Horos/Sources/ViewerController+WindowsState.swift').read_text(encoding='utf-8')
assert 'ViewerWorkspaceArchiver(processGraph: processGraph).save()' in facade and '.automatic' not in facade, \
    'Save Workspace State no longer saves on request'
preview = (root / 'Horos/Sources/StudyPreview.swift').read_text(encoding='utf-8')
assert 'ViewerWorkspaceArchiver' not in preview and 'windowsState' not in preview
assert 'let viewers = savedWorkspaceViewers(of: currentStudy)' in loader

restore = loader[loader.index('let displayedViewers = ViewerController.getDisplayed2DViewers() as? [Any] ?? []'):]
assert 'let partialWorkspace = viewersToLoad.count != viewers.count ||' in restore, 'a partial workspace is not detected'
assert 'viewersToLoad.contains { $0["window position"] == nil }' in restore, 'a layout saved without frames is not tiled'
assert 'var validWindowsPosition = !partialWorkspace' in restore, 'a partial workspace still applies its saved frames'
frame = restore.index('v?.setWindowFrame(frame, showWindow: false)')
assert 'if validWindowsPosition, let frame {' in restore[frame - 120:frame], 'saved frames are not gated by validWindowsPosition'
# The zoom and the pan follow the window once (ViewerWindowsState.presentationFactor),
# from its restored size, or from the size the tiling gave it.
assert 'let scale = plistFloat(dict["scale"])\n' in restore and 'v?.setScaleValue(scale * factor)' in restore
assert 'v?.setOrigin(NSMakePoint(CGFloat(x * factor), CGFloat(y * factor)))' in restore, 'the pan does not follow the window'
assert 'transformsAfterTiling.append { restoreTransform(v?.window?.frame.size) }' in restore, 'a tiled viewer keeps the zoom of another size'
assert 'if validWindowsPosition { restoreTransform(frame?.size) }' in restore
assert restore.count('ViewerWindowsState.fits(') == 2 and 'NSIntersectionRect' not in restore, 'a window out by a rounding has the windows tiled'
assert 'if let tiling = dict["LastWindowsTilingRowsColumns"], !partialWorkspace {' in restore, \
    "a partial workspace overwrites LastWindowsTilingRowsColumns with the whole layout's tiling"
tile = restore[restore.index('if validWindowsPosition == false {'):]
tile = tile[:tile.index('arranger.tileWindows(request)') + 30]
assert 'let rw = partialWorkspace ? nil : preferences[ViewerPreferences.lastWindowsTilingRowsColumns]' in tile, \
    "a partial workspace is tiled with the whole layout's rows and columns"
assert restore.index('arranger.tileWindows(request)') < restore.index('for restore in transformsAfterTiling { restore() }')
# The viewers restored are the ones whose series were found, in the order saved.
assert 'for (i, dict) in viewersToLoad.enumerated() where i < displayedViewers.count {' in restore

if shutil.which('xcrun') is None:
    print('skipped: the series of the entries need xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

archiver = (root / 'Horos/Sources/ViewerWorkspaceArchiver.swift').read_text(encoding='utf-8')


def function(signature):
    start = archiver.index(signature)
    return archiver[start:archiver.index('\n    }\n', start) + 7]


ROWS = r'''
import CoreData
import Foundation

@objc(DicomStudy) final class DicomStudy: NSManagedObject {
    @NSManaged var studyInstanceUID: String!
    @NSManaged var patientUID: String!
}
@objc(DicomSeries) final class DicomSeries: NSManagedObject {
    @NSManaged var seriesInstanceUID: String!
    @NSManaged var seriesDICOMUID: String!
    @NSManaged var study: DicomStudy!
}
@objc(DicomImage) final class DicomImage: NSManagedObject {
    var series: DicomSeries?
    var uid = "", path: String?, frameID: NSNumber? = 0
    /// How many times the image was asked for its file on this computer.
    var asked = 0
    func sopInstanceUID() -> String! { uid }
    func completePathWithNoDownloadAndLocalOnly() -> String! { asked += 1; return path }
}
/// Which images are of the shared database of another computer.
enum RemoteDicomDatabase {
    nonisolated(unsafe) static var shared: NSManagedObjectContext?
    static func database(of object: NSManagedObject?) -> RemoteDicomDatabase.Type? { object?.managedObjectContext === shared ? self : nil }
}

func entity(_ type: NSManagedObject.Type, _ name: String, _ keys: [String]) -> NSEntityDescription {
    let entity = NSEntityDescription()
    entity.name = name
    entity.managedObjectClassName = NSStringFromClass(type)
    entity.properties = keys.map {
        let attribute = NSAttributeDescription()
        attribute.name = $0
        attribute.attributeType = .stringAttributeType
        attribute.isOptional = true
        return attribute
    }
    return entity
}

/// One database: a context on a store of its own.
@MainActor final class Rows {
    static let model: NSManagedObjectModel = {
        let study = entity(DicomStudy.self, "Study", ["studyInstanceUID", "patientUID"])
        let series = entity(DicomSeries.self, "Series", ["seriesInstanceUID", "seriesDICOMUID"])
        let owner = NSRelationshipDescription(), children = NSRelationshipDescription()
        owner.name = "study"; owner.destinationEntity = study; owner.maxCount = 1; owner.isOptional = true
        children.name = "series"; children.destinationEntity = series; children.isOptional = true
        owner.inverseRelationship = children; children.inverseRelationship = owner
        study.properties.append(children)
        series.properties.append(owner)
        let model = NSManagedObjectModel()
        model.entities = [study, series, entity(DicomImage.self, "Image", [])]
        return model
    }()
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    init() {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: Self.model)
        _ = try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
    }
    func study(_ uid: String, _ patient: String?, series: [(String, String?)]) -> (study: DicomStudy, series: [DicomSeries]) {
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context) as! DicomStudy
        study.studyInstanceUID = uid
        study.patientUID = patient
        let rows = series.map { key, dicom in
            let row = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context) as! DicomSeries
            row.seriesInstanceUID = key
            row.seriesDICOMUID = dicom
            row.study = study
            return row
        }
        try! context.save()
        return (study, rows)
    }
    func image(_ uid: String, of series: DicomSeries, path: String?) -> DicomImage {
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
        try! context.save()
        image.uid = uid
        image.series = series
        image.path = path
        return image
    }
}

@MainActor enum ViewerWorkspaceArchiver {
ARCHIVER
}
'''

MAIN = r'''
import CoreData
import Foundation

var failures: [String] = []
@MainActor func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }

/// The entry of a viewer that showed `series`.
func entry(_ study: String, _ series: String, _ dicom: String? = nil) -> [String: Any] {
    var entry: [String: Any] = ["studyInstanceUID": study, "seriesInstanceUID": series]
    if let dicom { entry["seriesDICOMUID"] = dicom }
    return entry
}
@MainActor func find(_ entry: [String: Any], _ study: DicomStudy, exact: Bool = true) -> DicomSeries? {
    ViewerWorkspaceArchiver.series(entry["seriesInstanceUID"] as! String, of: entry, for: study, exactPatient: exact)
}

let rows = Rows()
let original = rows.study("S", "ALVARO-1", series: [("a", "1.1"), ("b", "1.2"), ("only", "1.3")])
let copy = rows.study("S", "ANONYMOUS-0", series: [("a", "1.1"), ("b", "1.2")])
let prior = rows.study("P", "ALVARO-1", series: [("p", "2.1")])
_ = rows.study("P", "ANONYMOUS-0", series: [("p", "2.1")])

// What the identifiers alone find, as the former code looked for them.
let request = NSFetchRequest<DicomSeries>(entityName: "Series")
request.predicate = NSPredicate(format: "study.studyInstanceUID == %@ AND seriesInstanceUID == %@", "S", "a")
check((try? rows.context.count(for: request)) == 2, "the two copies do not share their identifiers: the case measures nothing")

for exact in [true, false] {
    let kind = exact ? "with an image reference" : "of an older version"
    check(find(entry("S", "a"), original.study, exact: exact) === original.series[0], "a layout \(kind) does not restore the series of the original")
    check(find(entry("S", "a"), copy.study, exact: exact) === copy.series[0], "a layout \(kind) does not restore the series of the copy")
    check(find(entry("P", "p"), original.study, exact: exact) === prior.series[0], "a layout \(kind) does not restore the prior study of the patient")
    check(find(entry("S", "only"), copy.study, exact: exact) == nil, "a layout \(kind) of the copy takes a series of the original")
    check(find(entry("S", "renamed", "1.2"), copy.study, exact: exact) === copy.series[1], "a layout \(kind) does not find a series by its DICOM UID")
}

// Two equal series of the patient: neither stands for the other.
let twice = rows.study("T", "ALVARO-1", series: [("t", "3.1"), ("t", "3.1")])
check(find(entry("T", "t"), twice.study) == nil, "one of two equal series of the study was chosen")
check(find(entry("T", "t"), original.study) == nil, "one of two equal series of a prior study was chosen")

// The patient written another way does for a layout without references only.
let accented = rows.study("Q", "\u{C1}lvaro-1", series: [("q", nil)])
check(find(entry("Q", "q"), original.study, exact: false) === accented.series[0], "an older layout compares the patients with their accents")
check(find(entry("Q", "q"), original.study) == nil, "a layout with references takes the study of a patient written another way")

// A study of another database than the one shown has its series there.
let elsewhere = Rows()
let found = elsewhere.study("S", "ALVARO-1", series: [("a", "1.1")])
check(find(entry("S", "a"), found.study) === found.series[0], "the series of a study of another database is not found there")

// The frame of an entry, in a local database and in a shared one.
let readable = CommandLine.arguments[0], missing = readable + "-missing"
@MainActor func entry(_ image: DicomImage) -> [String: Any] {
    let reference = ViewerWorkspaceArchiver.reference(for: image)!
    var saved = entry("S", "a")
    saved["imageReference"] = ["storeID": reference.storeID, "seriesUID": reference.seriesUID,
                               "sopInstanceUID": reference.sopInstanceUID, "frame": reference.frame] as [String: Any]
    return saved
}
for shared in [false, true] {
    let base = Rows()
    RemoteDicomDatabase.shared = shared ? base.context : nil
    let kind = shared ? "shared" : "local"
    let series = base.study("S", "ALVARO-1", series: [("a", "1.1")]).series[0]
    let here = base.image("1.1.1", of: series, path: readable), absent = base.image("1.1.2", of: series, path: missing)
    let list = [[here, absent] as [Any]]
    check(ViewerWorkspaceArchiver.selection(entry(here), in: list) == .image(phase: 0, index: 0), "\(kind): an image with its file is not chosen")
    check(ViewerWorkspaceArchiver.selection(entry(absent), in: list) == (shared ? .image(phase: 0, index: 1) : .unavailable),
          shared ? "shared: an image not downloaded yet is refused" : "local: an image whose file is missing is chosen")
    check(ViewerWorkspaceArchiver.selection(entry(here), in: [[here, here]]) == .unavailable, "\(kind): one of two equal images was chosen")
    check(shared == (absent.asked == 0), "\(kind): the image was asked for a file of this computer \(absent.asked) times")

    // The same layout, brought by the study from another database.
    var brought = entry(here)
    var reference = brought["imageReference"] as! [String: Any]
    reference["storeID"] = "the store of another database"
    brought["imageReference"] = reference
    check(ViewerWorkspaceArchiver.selection(brought, in: list) == .unavailable, "\(kind): the reference to another database is not refused as it stands")
    let adopted = ViewerWorkspaceArchiver.viewers([brought], savedWith: series.study)
    check(ViewerWorkspaceArchiver.selection(adopted[0], in: list) == .image(phase: 0, index: 0), "\(kind): a layout brought from another database finds no image")
}

for failure in failures { print("FAIL: \(failure)") }
exit(failures.isEmpty ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-workspace-partial-') as tmp:
    tmp = Path(tmp)
    taken = '\n'.join(function(f'    static func {name}(') for name in ('series', 'reference', 'viewers', 'selection'))
    (tmp / 'Rows.swift').write_text(ROWS.replace('ARCHIVER', taken), encoding='utf-8')
    entry = (root / 'Modules/IsiXImaging/Sources/ViewerWorkspace/ViewerWorkspaceEntry.swift').read_text(encoding='utf-8')
    entry = entry[entry.index('public struct ViewerWorkspaceEntry'):entry.index('\nextension ViewerWindowsState')]
    (tmp / 'Entry.swift').write_text('import Foundation\n' + entry, encoding='utf-8')
    (tmp / 'main.swift').write_text(MAIN, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', str(tmp / 'Rows.swift'), str(tmp / 'Entry.swift'), str(tmp / 'main.swift'),
                            '-o', str(tmp / 'probe')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe did not build: ' + built.stderr[-3000:])
    run = subprocess.run([str(tmp / 'probe')], capture_output=True, text=True, timeout=60)
    if run.returncode:
        sys.exit(run.stdout + run.stderr[-2000:])
print('PASS: each of two copies of a study restores its own series; two equal series stay ambiguous; '
      'a shared or brought layout finds its images, and a missing local file refuses')
print('PASS: a partial workspace tiles the viewers it opens instead of placing them at the saved frames')
