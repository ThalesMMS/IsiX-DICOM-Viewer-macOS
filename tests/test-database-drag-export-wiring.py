#!/usr/bin/env python3
"""Database drags reach Finder through file promises, on the real routes.

Source level, with `<git revision>` as an optional argument for the negative
control:

* the outline no longer advertises the legacy `NSFilesPromisePboardType` nor
  spins the main thread waiting for the export thread; it hands AppKit one
  promise per row through `pasteboardWriterForItem:`, skips a series whose
  study is selected, and switches to JPEG with Option;
* the promise captures object identifiers, the database and the export
  settings before the drop; its worker resolves the identifiers on an
  independent database, writes to staging and commits only when something was
  produced; an export to be protected and without a password asks what to do
  before any of it, from the main run loop, never writes in clear by itself nor
  sends the user to another command, and a failure is shown after the drop is
  answered;
* the export core honours the captured settings and stays silent (no modal
  alert) when asked, reporting the error through the parameters instead;
* album and Sources drops read every pasteboard item;
* the thumbnail matrix drags a DICOM promise and, with Option, a JPEG of the
  captured frame or a JPEG/PDF folder; the Carbon promise fulfilment is gone.

The frame of that JPEG is compiled and run (BrowserPreviewPane.frame(of:)), over
the preview list that scrolling to the third image and back to the second leaves,
with a neighbour in the place of the thumbnail: what is exported is the frame on
screen when it is the thumbnail's image, and that image's file otherwise.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]


def read(path):
    if len(sys.argv) > 1:
        # A revision older than the file has none of its code.
        result = subprocess.run(['git', '-C', str(root), 'show', sys.argv[1] + ':' + path], capture_output=True)
        return result.stdout.decode('latin1') if result.returncode == 0 else ''
    return (root / path).read_bytes().decode('utf-8' if path.endswith('.swift') else 'latin1')


header = read('Horos/Sources/BrowserController.h')
# BrowserController and its extensions are Swift.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_path, class_text  # noqa: E402
browser = class_text('BrowserController') if len(sys.argv) == 1 else read('Horos/Sources/BrowserController.m')
# The Sources drop is SourceList's (SourceList.swift).
sources = read(str(source_path('SourceList').relative_to(root)))
# The database drag export block is Swift.
drag = read('Horos/Sources/BrowserController+DatabaseDragExport.swift')
drag_selection = read('Horos/Sources/BrowserController+DatabaseDragExport+Selection.swift')
# The promises and their worker are DatabaseFilePromiseWriter's, which the
# browser's selectors hand them to.
promises = read('Horos/Sources/DatabaseFilePromiseWriter.swift')
# The album drop is the albums table's, in StudyListContent.swift.
albums = read('Horos/Sources/StudyListContent.swift')
# BrowserMatrix is Swift.
matrix = read(str(source_path('BrowserMatrix').relative_to(root)))
failures = []


def method(source, signature, terminator='\n}\n'):
    start = source.find(signature)
    if start < 0:
        return ''
    return source[start:source.find(terminator, start) + len(terminator)]


# --- outline drag source ------------------------------------------------------
outline_sources = browser + drag + drag_selection
if 'namesOfPromisedFiles' in outline_sources:
    failures.append('the outline still fulfils the legacy file promise')
if 'NSFilesPromisePboardType' in outline_sources or 'filesPromise' in drag + drag_selection:
    failures.append('the outline still advertises NSFilesPromisePboardType')
if 'fourSeconds' in outline_sources:
    failures.append('a drop still waits up to four seconds on the main thread')
SWIFT_END = '\n    }\n'
writer = method(drag, '@objc(outlineView:pasteboardWriterForItem:)\n', SWIFT_END)
if 'func outlineView(_ outlineView: NSOutlineView!, pasteboardWriterForItem item: Any!)' not in writer:
    failures.append('the outline has no pasteboardWriterForItem:')
else:
    if 'isRowSelected(parentRow)' not in writer:
        failures.append('a series under a selected study is not skipped')
    if 'NSEvent.ModifierFlags.option' not in writer:
        failures.append('Option does not switch the row drag to JPEG')

facade = method(drag, '@objc(filePromiseForDatabaseObjects:asJPEG:)\n', SWIFT_END)
if 'DatabaseFilePromiseWriter(browser: self' not in facade or '.promise(forDatabaseObjects: items, asJPEG: jpeg)' not in facade:
    failures.append('the browser does not hand its drag to DatabaseFilePromiseWriter')
promise = method(promises, '    func promise(forDatabaseObjects items: [Any]?, asJPEG jpeg: Bool)', SWIFT_END)
for key in ('rootObjectIDs:', 'database:', 'folderTreeTag:', 'compressionTag:', 'addDICOMDIR:', 'encrypt:', 'password:', 'decisions:'):
    if key not in promise:
        failures.append('the promise snapshot lacks %s' % key)
if 'BatchExportPlan.exportName(itemNames:' not in promise:
    failures.append('the promised name is not built by the plan')
if 'promise.extraTypes = BrowserController.databaseObjectXIDsPasteboardTypes()' not in promise:
    failures.append('a DICOM promise does not carry the object identifiers for internal drops')
if 'PromiseCompletionGuard(completion:' not in promise or 'watch(thread: thread)' not in promise:
    failures.append('the promise writer has no completion guard for a thread that never starts')
if 'DatabaseFilePromiseActivity {' not in promise or 'Self.write(snapshot' not in promise or 'addThreadAndStart' not in promise:
    failures.append('the promise writer does not run on an activity thread')

answered = promise.find('completionGuard.fire(error: error)')
if not 0 < answered < promise.find('snapshot.decisions.shows(error) { DICOMFolderExport.presentError(error) }'):
    failures.append('a failed drag is not shown, or is shown before the drop is answered')
if '= { onMainRunLoopSync { DragPasswordAlert().run() } }' not in promises:
    failures.append('the password of a drag is not asked from the main run loop')

worker = method(promises, '    nonisolated private static func write(', SWIFT_END)
# userCancelledError() is the file's NSCocoaErrorDomain/NSUserCancelledError error.
cancelled = method(promises, 'nonisolated private func userCancelledError() -> NSError {', '\n}\n')
if 'NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)' not in cancelled:
    worker = worker.replace('userCancelledError()', '')
for needed in ('privateQueueIndependentDatabase()', 'objects(withIDs:', 'ExportStaging.stagingDirectory(for:', 'ExportStaging.commit(staging:',
               'ExportStaging.discard(staging:', 'ExportStaging.stagingHasContent(', 'quietErrors: true', '.run(request, in: database).error', 'userCancelledError()',
               'isDeleted', 'DICOMExportPackage.protectedZIP(password: $0', 'packaging: packaging'):
    if needed not in worker:
        failures.append('the promise worker lacks %s' % needed)
if worker.find('ExportStaging.commit(staging:') < worker.find('writeReportFileExports(reportExports'):
    failures.append('reports must be written before the staging is committed')

if not 0 < worker.find('snapshot.decisions.password(encrypt: snapshot.encrypt, given: snapshot.password, asking: askProtection)') < worker.find('privateQueueIndependentDatabase()'):
    failures.append('the password is asked while a context\'s queue is held, or not at all')
if 'Use Export to DICOM Files' in promises:
    failures.append('a drag still sends the user to set a password that the export forgets')

# --- export core honours the snapshot and can be quiet -----------------------
# The browser's -exportDICOMFileInt: turns the snapshot into the typed request
# of the export core (DICOMFolderExport.swift).
facade = read('Horos/Sources/BrowserController+DICOMExport.swift')
facade = facade[facade.find('    @objc(exportDICOMFileInt:)\n'):facade.find('    @objc(exportDICOMFile:)\n')] if facade else ''
for needed in ('flag("addDICOMDIR")', 'flag("encrypt")', 'options["password"]',
               'options["folderTreeTag"]', 'options["compressionTag"]', 'flag("quietErrors")'):
    if needed not in facade:
        failures.append('the export request ignores %s' % needed)
if 'reply["exportError"] = error' not in facade:
    failures.append('the export does not report its error through the parameters')
export = read('Horos/Sources/DICOMFolderExport.swift')
core = export[export.find('    private func export('):export.find('    // MARK: Names')] if export else ''
if 'if !request.quietErrors && error.code != NSUserCancelledError { Self.presentError(error) }' not in core \
        or any('!request.quietErrors' not in line for line in core.splitlines() if 'Self.presentError(' in line) or 'showGUI: !request.quietErrors' not in core:
    failures.append('the export core still shows a modal alert on a quiet export')
if 'outcome.result.error = error' not in core or 'fail(exportError)' not in core or 'catch { fail(error as NSError); return }' not in core:
    failures.append('the export core does not report its error in its result')

# --- drops read every item ----------------------------------------------------
if 'BrowserController.databaseObjectXIDs(on: info.draggingPasteboard)' not in albums:
    failures.append('the album drop reads the first pasteboard item only')
if 'BrowserController.databaseObjectXIDs(on: info.draggingPasteboard)' not in sources:
    failures.append('the Sources drop reads the first pasteboard item only')
if 'PasteboardObjectIdentifiers.identifiers(on: pasteboard, types: BrowserController.databaseObjectXIDsPasteboardTypes()' not in drag:
    failures.append('the aggregation is not delegated to HorosPasteboardObjectIdentifiers')

# --- thumbnail matrix -----------------------------------------------------------
if 'kPasteboardTypeFileURLPromise' in matrix or 'PasteboardCopyPasteLocation' in matrix:
    failures.append('the matrix still fulfils the Carbon promise')
if 'startDragOriginalFrame' in matrix:
    failures.append('the Option+Shift original-frame drag is still there')
if 'filePromise(forDatabaseObjects: objects' not in matrix:
    failures.append('the matrix drag is not a database promise')
jpeg = method(matrix, 'func startDragJPEG(_ event: NSEvent)', '\n    }\n')
if 'filePromise(forJPEGData: jpeg, name: name)' not in jpeg or 'asJPEG: true' not in jpeg:
    failures.append('Option-drag of a thumbnail does not promise a JPEG or a JPEG/PDF folder')
if 'browser.previewPane.frame(of: selectedImage)' not in jpeg or 'previewPix(' in jpeg:
    failures.append('the frame of the image thumbnail JPEG is not chosen by its image')

# The frame of the JPEG: one series of three files and one file of two frames.
PROBE = r'''
import Foundation
final class Series { let id = NSNumber(value: 7) }
final class DicomImage {
    let path: String, frameID: NSNumber?
    let series: Series? = Series()
    init(_ path: String, frame: Int32? = nil) { self.path = path; frameID = frame.map { NSNumber(value: $0) } }
    func completePath() -> String? { path }
}
final class DCMPix {
    let srcFile: String?, frameNo: Int
    var read = false
    init(_ path: String, _ frame: Int = 0) { srcFile = path; frameNo = frame }
    init?(path: String?, _ index: Int, _ count: Int, _ data: Any?, _ frame: Int, _ series: Int, isBonjour: Bool, imageObj: DicomImage?) {
        srcFile = path; frameNo = frame
    }
    func checkLoad() { read = true }
}
enum BrowserObjC { static func literallyEqual(_ a: String?, _ b: String?) -> Bool { a != nil && a == b } }
func intValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
final class View { var curDCM: DCMPix? }
final class Browser { var horos_imageView: View? = View(); var horos_previewPix: [DCMPix] = [] }
struct Pane {
    let browser: Browser
    let isRemote = false
@@FRAME@@
}
var failed = false
func check(_ pix: DCMPix?, _ path: String, _ frame: Int, read: Bool, _ what: String) {
    guard let pix, pix.srcFile == path, pix.frameNo == frame, pix.read == read else {
        failed = true
        return print("\(what): \(pix?.srcFile ?? "none") frame \(pix?.frameNo ?? -1)")
    }
}
let images = ["/1", "/2", "/3"].map { DicomImage($0) }
let browser = Browser()
// Thumbnails 1, 2, 3 after the images 1, 2, 3, 2 were shown by the wheel.
browser.horos_previewPix = [DCMPix("/2"), DCMPix("/3"), DCMPix("/2")]
browser.horos_imageView?.curDCM = browser.horos_previewPix[2]
check(Pane(browser: browser).frame(of: images[1]), "/2", 0, read: false, "the thumbnail on screen")
check(Pane(browser: browser).frame(of: images[0]), "/1", 0, read: true, "a thumbnail that is not on screen")
browser.horos_imageView?.curDCM = DCMPix("/m", 1)
check(Pane(browser: browser).frame(of: DicomImage("/m", frame: 1)), "/m", 1, read: false, "the frame on screen")
check(Pane(browser: browser).frame(of: DicomImage("/m", frame: 0)), "/m", 0, read: true, "another frame of the file on screen")
browser.horos_imageView = nil
check(Pane(browser: browser).frame(of: images[2]), "/3", 0, read: true, "without a preview")
exit(failed ? 1 : 0)
'''
choice = method(read('Horos/Sources/BrowserPreviewPane.swift'), '    func frame(of image: DicomImage) -> DCMPix? {', '\n    }\n')
if not choice:
    failures.append('the preview does not choose the frame of an image')
else:
    with tempfile.TemporaryDirectory(prefix='horos-drag-frame-') as folder:
        source, program = Path(folder) / 'main.swift', Path(folder) / 'probe'
        source.write_text(PROBE.replace('@@FRAME@@', choice))
        built = subprocess.run(['xcrun', 'swiftc', '-o', str(program), str(source)], capture_output=True, text=True, timeout=300)
        ran = subprocess.run([str(program)], capture_output=True, text=True, timeout=60) if not built.returncode else built
        if ran.returncode:
            failures.append('the drag exports another frame:\n' + (ran.stdout + ran.stderr)[-2000:])
mouse = method(matrix, 'public override func mouseDown(with event: NSEvent)', '\n    }\n')
if 'modifierFlags.contains(.option)' not in mouse or 'self.startDragJPEG(event)' not in mouse or 'dx * dx + dy * dy < 16.0' not in mouse:
    failures.append('mouseDown does not route Option to JPEG after a four-point drag')
# The one-second click-hold and its periodic pump are A297 behaviour the new
# drag routing must not displace; test-event-capture-pauses.py owns them too.
if 'NSEvent.startPeriodicEvents(afterDelay: 0, withPeriod: 0.001)' not in mouse or 'start.timeIntervalSinceNow >= -1' not in mouse:
    failures.append('mouseDown lost the one-second click-hold or its periodic pump')
if mouse.count('NSEvent.stopPeriodicEvents()') < 4:
    failures.append('every exit from mouseDown must stop the periodic pump')

# Objective-C sees the Swift methods through the generated interface BrowserController.h imports.
if '#import "Horos-Swift.h"' not in header:
    failures.append('BrowserController.h does not import the generated interface')
for selector in ('filePromiseForDatabaseObjects:asJPEG:', 'databaseObjectXIDsOnPasteboard:', 'isReportSeriesForFileExport:'):
    if '@objc(%s)\n' % selector not in drag:
        failures.append('the Swift extension does not export %s' % selector)

if failures:
    for failure in failures:
        print('FAIL:', failure)
    raise SystemExit(1)
print('ok: database drags are file promises with captured selection, staging and quiet errors')
