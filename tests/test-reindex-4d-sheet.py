#!/usr/bin/env python3
"""«Re-Index in 4D in DB» acts only when the sub-series have as many images each.

The 3D/4D sheet cuts a series into sub-series. When they differ in size the cut is
not 4D: a series per image of the first one would leave images in the original
series, which the reparse used to delete with the images and their files.

- sheet: the sheet's code (ViewerOpener), its buttons' actions (BrowserController)
  and the write (IsiXDatabase's SeriesReparse), compiled as they are, over a window
  and an in-memory database of the test's own. The same sheet, as in the
  application, is shown for sub-series of different sizes, for a 4D cut and for
  different sizes again: with different sizes the button is disabled, and neither
  the button, nor -reparseIn4D: sent by a plugin, nor the sheet ended with that
  choice writes anything; the 4D cut in between is written, one series per
  column of the sheet's 4D row, and «all 4D» works too after a sheet that had none.
- nibs: in every language the button that sends reparseIn4D: is where the sheet's
  code looks for it, directly in the content of the sheet's window.

`<git revision>` as an optional argument reads the sources of the application from
that revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


# ---------------------------------------------------------------- nibs

nibs = sorted((root / 'Horos/Resources').glob('*.lproj/MainMenu.xib'))
if len(nibs) < 12:
    failures.append(f'only {len(nibs)} languages of MainMenu.xib found')
for nib in nibs:
    tree = ET.parse(nib)
    windows = {outlet.get('destination') for outlet in tree.iter('outlet') if outlet.get('property') == 'subOpenWindow'}
    found = [button for window in tree.iter('window') if window.get('id') in windows
             for button in window.findall("view[@key='contentView']/subviews/button")
             if button.find("connections/action[@selector='reparseIn4D:']") is not None]
    if len(found) != 1:
        failures.append(f'{nib.parent.name}: {len(found)} buttons send reparseIn4D: directly in the content of the 3D/4D sheet, not one')

# ---------------------------------------------------------------- sheet

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

opener = source('Horos/Sources/ViewerOpener.swift')
sheets = source('Horos/Sources/BrowserController+SubSeriesSheets.swift')

STUBS = r'''
import AppKit
import CoreData

typealias DicomImage = NSManagedObject
extension NSManagedObject {
    var frameID: NSNumber? { nil }
    var series: NSManagedObject? { value(forKey: "series") as? NSManagedObject }
    var id: NSNumber? { nil }
    var windowWidth: NSNumber? { nil }
    var windowLevel: NSNumber? { nil }
    func completePath() -> String? { nil }
}
enum RemoteDicomDatabase { static func database(of image: NSManagedObject?) -> AnyObject? { nil } }
final class DCMPix {
    init?(path: String?, _ position: Int, _ total: Int, _ volume: AnyObject?, _ frame: Int, _ series: Int, isBonjour: Bool, imageObj: NSManagedObject?) {}
    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { level }
    func generateThumbnailImage(withWW ww: Float, wl: Float) -> NSImage? { NSImage(size: NSSize(width: 8, height: 8)) }
}
enum HorosAlertPanel {
    static let defaultResponse = 1
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 1 }
}
enum HorosObjCException { static func caught(_ work: () -> Void) -> NSException? { work(); return nil } }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ place: String) {} }
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ work: () -> Void) { work() }
final class ViewerController {}
@MainActor final class DicomDatabase {
    let managedObjectContext: NSManagedObjectContext?
    init(_ context: NSManagedObjectContext) { managedObjectContext = context }
    func save(_ error: Any?) -> Bool { (try? managedObjectContext?.save()) != nil }
}

/// The browser: the outlets of the sheet.
@MainActor final class BrowserController: NSObject {
    var horos_subOpenWindow: NSWindow?, horos_subOpenMatrix3D: NSMatrix?, horos_subOpenMatrix4D: NSMatrix?, horos_supOpenButtons: NSMatrix?
    var refreshed = 0
    func refreshDatabase(_ sender: Any?) { refreshed += 1 }
    func refreshMatrix(_ sender: Any?) {}
}

@MainActor final class ViewerOpener {
    let browser: BrowserController
    var database: DicomDatabase?
    var opened = 0
    init(_ browser: BrowserController) { self.browser = browser }
    func showWaitWindow() {}
    func openViewer(_ lists: [[Any]], movie: Bool, viewer: ViewerController?, keyImagesOnly: Bool) { opened += 1 }
}
'''

DRIVER = r'''
import AppKit
import CoreData

setvbuf(stdout, nil, _IOLBF, 0)
var failed = false
/// Told at once: a cut that is not 4D used to end in an exception.
func fail(_ message: String) { failed = true; print("FAIL: \(message)") }

@MainActor func matrix(_ cells: Int) -> NSMatrix {
    let prototype = NSButtonCell()
    prototype.setButtonType(.onOff)
    return NSMatrix(frame: NSRect(x: 0, y: 0, width: 400, height: 40), mode: .radioModeMatrix, prototype: prototype, numberOfRows: 1, numberOfColumns: cells)
}

@MainActor func run() throws {
    let browser = BrowserController()
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let in3D = NSButton(title: "3D", target: browser, action: #selector(BrowserController.reparseIn3D(_:)))
    let in4D = NSButton(title: "4D", target: browser, action: #selector(BrowserController.reparseIn4D(_:)))
    let choices = matrix(3)
    for tag in 1...3 { choices.cell(atRow: 0, column: tag - 1)?.tag = tag }
    browser.horos_subOpenWindow = window
    browser.horos_subOpenMatrix3D = matrix(1)
    browser.horos_subOpenMatrix4D = matrix(1)
    browser.horos_supOpenButtons = choices
    [in3D, in4D, browser.horos_subOpenMatrix3D!, browser.horos_subOpenMatrix4D!, choices].forEach { window.contentView!.addSubview($0) }

    /// Shows the sheet for sub-series of these sizes, acts on it, and cancels it if it is still there.
    func show(_ sizes: [Int], _ name: String, act: @escaping @MainActor () -> Void, check: (Set<NSManagedObject>, [NSManagedObject], ViewerOpener) throws -> Void) throws {
        func expect(_ condition: Bool, _ message: String) { if !condition { fail("\(name) \(sizes): \(message)") } }
        let context = try makeDatabaseContext()
        let study = NSEntityDescription.insertNewObject(forEntityName: "Study", into: context)
        let series = NSEntityDescription.insertNewObject(forEntityName: "Series", into: context)
        series.setValue("1.2.3", forKey: "seriesInstanceUID")
        series.setValue(study, forKey: "study")
        let groups = sizes.map { size in
            (0..<size).map { _ in
                let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context)
                image.setValue(series, forKey: "series")
                return image
            }
        }
        try context.save()
        let opener = ViewerOpener(browser)
        opener.database = DicomDatabase(context)
        let fourD = Set(sizes).count == 1
        let timer = Timer(timeInterval: 0.05, repeats: false) { _ in
            MainActor.assumeIsolated {
                expect(in4D.isEnabled == fourD, "the button is \(in4D.isEnabled ? "enabled" : "disabled")")
                expect(in3D.isEnabled, "the 3D button is disabled")
                expect(choices.cell(withTag: 3)?.isEnabled == fourD, "the 4D Viewer choice does not follow the cut")
                act()
            }
        }
        // Ends the sheet nothing ended, as a choice of nothing: a no-op once it is gone.
        let cancel = Timer(timeInterval: 0.6, repeats: false) { _ in
            MainActor.assumeIsolated { if NSApp.modalWindow != nil { choices.selectCell(withTag: 1); NSApp.stopModal(withCode: .init(rawValue: 1)) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(cancel, forMode: .common)
        _ = opener.chooseSubSeries(groups, movie: false, viewer: nil)
        cancel.invalidate()
        let images = Set(groups.joined())
        expect(Set(try fetch("Image", in: context)) == images, "\(images.count) images, \(try fetch("Image", in: context).count) left in the database")
        try check(images, try fetch("Series", in: context), opener)
    }
    func untouched(_ name: String) -> (Set<NSManagedObject>, [NSManagedObject], ViewerOpener) throws -> Void {
        { images, series, _ in
            if series.count != 1 || (series[0].value(forKey: "images") as? Set<NSManagedObject>) != images { fail("\(name): the reparse wrote \(series.count) series") }
        }
    }

    for sizes in [[3, 7], [4, 5, 5], [7, 3]] {
        try show(sizes, "the button", act: { in4D.performClick(nil) }, check: untouched("the button \(sizes)"))
        try show(sizes, "-reparseIn4D:", act: { browser.reparseIn4D(nil) }, check: untouched("-reparseIn4D: \(sizes)"))
        if sizes[0] <= sizes[1] {
            try show(sizes, "the sheet ended with 4D", act: { NSApp.stopModal(withCode: .init(rawValue: 11)) }, check: untouched("the sheet ended with 4D \(sizes)"))
        }
        // The same sheet, then, for a 4D cut.
        try show([4, 4, 4], "the button, after a sheet without 4D", act: { in4D.performClick(nil) }) { images, series, _ in
            let counts = series.map { ($0.value(forKey: "images") as? Set<NSManagedObject>)?.count ?? 0 }
            if counts != [3, 3, 3, 3] { fail("the 4D cut after \(sizes) made series of \(counts) images") }
        }
        try show(sizes, "between two 4D cuts", act: {}, check: untouched("cancel"))
        try show([4, 4, 4], "all 4D, after a sheet without 4D", act: { browser.selectAll4DSeries(nil) }) { _, series, opener in
            if series.count != 1 || opener.opened != 4 { fail("«all 4D» after \(sizes) opened \(opener.opened) viewers, not 4") }
        }
    }
    try show([3, 7], "the 3D button", act: { in3D.performClick(nil) }) { _, series, _ in
        let counts = series.map { ($0.value(forKey: "images") as? Set<NSManagedObject>)?.count ?? 0 }.sorted()
        if counts != [3, 7] { fail("the 3D cut made series of \(counts) images") }
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
do { try MainActor.assumeIsolated { try run() } } catch { fail("\(error)") }
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='horos-reindex-4d-sheet-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(DRIVER)
    (work / 'stubs.swift').write_text(STUBS)
    (work / 'opener.swift').write_text(
        'import AppKit\nimport CoreData\n'
        + between(opener, 'nonisolated private func element(', '\n/// What the 3D/4D sheet chose.')
        + between(opener, 'enum SubSeriesChoice {', '\n/// Which studies a hanging protocol opens')
        + 'extension ViewerOpener {\n' + between(opener, '    func chooseSubSeries(', '    // MARK: - Sub-series sheet') + '}\n')
    (work / 'sheets.swift').write_text(
        'import AppKit\nextension BrowserController {\n' + between(sheets, '    // MARK: 3D/4D sheet', '    // MARK: Sub-series sheet') + '}\n')
    for path in ('Modules/IsiXDatabase/Sources/SeriesReparse.swift', 'Modules/IsiXImaging/Sources/ViewerOpening/ViewerOpeningRules.swift'):
        (work / Path(path).name).write_text(source(path))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *map(str, sorted(work.glob('*.swift'))),
                            str(root / 'Modules/IsiXDatabase/Tests/DatabaseTestStore.swift'), '-o', str(work / 'probe')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        failures.append('the sheet does not build: ' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=120)
        if ran.returncode:
            failures.extend([line[len('FAIL: '):] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
                            or [f'the sheet ended with {ran.returncode}: {(ran.stdout + ran.stderr)[-1500:]}'])

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: «Re-Index in 4D in DB» writes a 4D cut and nothing else, and its button says so')
