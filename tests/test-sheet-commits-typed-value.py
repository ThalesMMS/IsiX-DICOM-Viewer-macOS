#!/usr/bin/env python3
"""The value typed last in a sheet counts when its button is clicked.

A click on a button does not end the edit of a text field: the field's action
and its binding run when the edit ends. The ends of the movie, print, DICOM
print, bone removal and workspace name sheets read the sliders, the
preferences or the name before that, and went on with the values of before,
without a word: a movie to the end of the series, every page printed, another
region of bone removed, a workspace named with the date.

The ends of the five are compiled as they stand, with
-[NSWindow endFieldEditing] and -[NSWindow orderOutAndEndSheetWithReturnCode:],
over doubles of what they work on, with real windows, fields and buttons: text
is typed in a field, which stays in edit, and a button is clicked. Checked:

- fields with an action (movie, print, DICOM print): the range typed is the one
  used, also for the question about the number of pages of the DICOM print;
- the movie is made from the image the viewer shows, not from the one that the
  end of a field's edit goes to;
- fields with a binding (bone removal, workspace name): the value typed is the
  one kept; Cancel puts the CT's values back, and nothing typed comes later;
- a text the field's formatter refuses keeps the sheet open and does nothing;
  Cancel still closes it.

    python3 tests/test-sheet-commits-typed-value.py [git revision]
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)


def source(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def method(text, signature, optional=False):
    """The method from its `func`, without the attributes, to its closing brace."""
    if optional and signature not in text:
        return ''
    start = text.index(signature)
    return '    ' + text[start:text.index('\n    }\n', start) + 7]


movie = source('Horos/Sources/ViewerMovieExport.swift')
printing = source('Horos/Sources/ViewerPrintJob.swift')
dicom = source('DICOMPrint/AYDicomPrintWindowController.swift')
archiver = source('Horos/Sources/ViewerWorkspaceArchiver.swift')
volume = source('Horos/Sources/VRController+Editing.swift')

# The print's end up to where Cancel leaves; what is printed comes after.
print_end = method(printing, 'func endSheet(_ sender: Any?)')
at = print_end.index('guard tag != 0 else {')
print_end = print_end[:print_end.index('\n        }\n', at) + 11] + '        used = viewer.horos_printTo?.intValue ?? 0\n    }\n'

PROGRAM = r'''
import AppKit

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { print("failed: " + what); failed = true } }

@MainActor func viewerActionTag(_ sender: Any?) -> Int { (sender as? NSControl)?.tag ?? 0 }

enum HorosAlertPanel {
    static let defaultResponse = 1
    static var asked = ""
    static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String, otherButton: String?) -> Int { asked = message; return 1 }
}
enum CTBoneRemoval { static let center: Float = 1125; static let interval: Float = 1750 }
enum VolumeRenderingPreferences { static let vrGrowingRegionValue = "value", vrGrowingRegionInterval = "interval" }
final class Preferences: NSObject {
    /// Objects, as the user defaults controller of the nib keeps them.
    @objc dynamic var valueObject: NSNumber? = 300, intervalObject: NSNumber? = 100
    var value: Float { valueObject?.floatValue ?? -1 }
    var interval: Float { intervalObject?.floatValue ?? -1 }
    func set(_ number: Float, for key: String) { setValue(NSNumber(value: number), forKey: key + "Object") }
}

/// A sheet with a field in edit and its two buttons.
@MainActor final class Sheet {
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 100, height: 22))
    let ok = NSButton(title: "OK", target: nil, action: nil), cancel = NSButton(title: "Cancel", target: nil, action: nil)
    var isOpen: Bool { window.sheetParent != nil }

    init(target: AnyObject, end: Selector) {
        parent.isReleasedWhenClosed = false
        window.isReleasedWhenClosed = false
        field.isEditable = true
        field.cell?.sendsActionOnEndEditing = true
        (ok.tag, cancel.tag) = (1, 0)
        for button in [ok, cancel] { button.target = target; button.action = end }
        for view in [field, ok, cancel] { window.contentView?.addSubview(view) }
    }
    func open() { parent.beginSheet(window, completionHandler: nil) }
    /// A field in edit already has the focus: giving it again would end the edit.
    func edit() { if field.currentEditor() == nil { window.makeFirstResponder(field) } }
    func type(_ text: String) {
        edit()
        guard let editor = field.currentEditor() as? NSTextView else { return check(false, "the field is in edit") }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }
}
func slider(_ value: Int32) -> NSSlider {
    let slider = NSSlider(value: 0, minValue: 1, maxValue: 100, target: nil, action: nil)
    slider.intValue = value
    return slider
}

// MARK: The movie

final class ImageView {
    var curImage = 0, flippedData = false
    func setIndex(_ index: Int) { curImage = index }
    func sendSyncMessage(_ inc: Int) {}
}
@MainActor final class Viewer {
    var horos_quicktimeWindow: NSWindow?
    var horos_quicktimeMode: NSMatrix?
    var horos_quicktimeFrom: NSSlider? = slider(1), horos_quicktimeTo: NSSlider? = slider(100), horos_quicktimeInterval: NSSlider? = slider(1)
    var horos_quicktimeFromText: NSTextField? = NSTextField(), horos_quicktimeToText: NSTextField? = NSTextField(), horos_quicktimeIntervalText: NSTextField? = NSTextField()
    var horos_quicktimeNumber: NSTextField?
    var horos_quicktimeAllViewers: NSButton?
    var horos_imageView: ImageView? = ImageView()
    var horos_curMovieIndex: Int16 = 0
    func horos_pixList(at index: Int) -> NSArray? { NSArray(array: Array(repeating: 0, count: 100)) }
    func adjustSlider() {}
    func checkEverythingLoaded() {}
    // The print's.
    var horos_printWindow: NSWindow?
    var horos_printTo: NSSlider? = slider(100)
    // The workspace's.
    var horos_saveWindowsStateWindow: NSWindow?
}
''' + movie[movie.index('struct ViewerMoviePlan'):movie.index('// MARK: - The export')] + r'''
@MainActor final class MovieExport: NSObject {
    let viewer = Viewer()
    var made: [Int] = [], madeAtImage = -1
    @objc func end(_ sender: Any?) { endSheet(sender) }
    @objc func follow(_ sender: Any?) { followSlider(sender) }
    func export(dimension: Int, from: Int, to: Int, interval: Int, allViewers: Bool, mode: String?) {
        made = [from, to, interval]
        madeAtImage = viewer.horos_imageView?.curImage ?? -1
    }
''' + method(movie, 'func updateImageCount()') + method(movie, 'func followSlider(_ sender: Any?)') \
    + method(movie, 'func endSheet(_ sender: Any?)') + method(movie, 'func showAgain(image: Int?)', optional=True) + r'''
}

// MARK: The print

@MainActor final class PrintJob: NSObject {
    let viewer = Viewer()
    var used: Int32 = 0, restored = false
    func restoreWindows() { restored = true }
    @objc func end(_ sender: Any?) { endSheet(sender) }
    @objc func field(_ sender: NSTextField) { viewer.horos_printTo?.intValue = sender.intValue }
''' + print_end + r'''
}

let eAllImages = 1
@MainActor final class DICOMPrint: NSObject {
    var window: NSWindow?
    var m_pages: NSTextField? = NSTextField()
    let m_ImageSelection: NSMatrix? = {
        let cell = NSButtonCell()
        cell.tag = 1
        let matrix = NSMatrix(frame: .zero, mode: .radioModeMatrix, prototype: cell, numberOfRows: 1, numberOfColumns: 1)
        matrix.cell(atRow: 0, column: 0)?.tag = 1
        matrix.selectCell(withTag: 1)
        return matrix
    }()
    let to = slider(100)
    var printed: Int32 = 0
    @objc func end(_ sender: Any?) { printImages(sender) }
    @objc func setPages(_ sender: Any?) {
        if let field = sender as? NSTextField { to.intValue = field.intValue }
        m_pages?.intValue = to.intValue
    }
    func _createPrintjobDCMTK() { printed = to.intValue }
    func cancel(_ sender: Any?) {}
''' + method(dicom, 'func printImages(_ sender: Any?)') + r'''
}

// MARK: The bone removal and the workspace's name

@MainActor final class Volume: NSObject {
    struct Graph { let preferences = Preferences() }
    let processGraph = Graph()
    var growingRegionWindow: NSWindow?
    @objc func end(_ sender: Any?) { endEditGrowingRegion(sender) }
''' + method(volume, 'func endEditGrowingRegion(_ sender: Any!)') + r'''
}
final class NamedViewer: NSObject {
    var horos_saveWindowsStateWindow: NSWindow?
    @objc dynamic var windowsStateName: String? = "today"
}
@MainActor final class Archiver: NSObject {
    typealias ViewerController = NamedViewer
    let viewer = NamedViewer()
    var saved: [String?] = []
    func save(asDICOMSR: Bool, name: String?) { saved.append(name) }
    @objc func end(_ sender: Any?) { endNaming(in: viewer, tag: viewerActionTag(sender)) }
''' + method(archiver, 'func endNaming(in viewer: ViewerController, tag: Int)') + r'''
}

@MainActor func run() {
    // Fields with an action.
    let movie = MovieExport()
    var sheet = Sheet(target: movie, end: #selector(MovieExport.end(_:)))
    movie.viewer.horos_quicktimeWindow = sheet.window
    movie.viewer.horos_quicktimeToText = sheet.field
    movie.viewer.horos_quicktimeFromText?.intValue = 1
    movie.viewer.horos_quicktimeIntervalText?.intValue = 1
    movie.viewer.horos_imageView?.curImage = 70
    sheet.field.target = movie
    sheet.field.action = #selector(MovieExport.follow(_:))
    sheet.field.intValue = 100
    sheet.open()
    sheet.type("40")
    sheet.ok.performClick(nil)
    check(movie.made == [0, 40, 1], "movie: the last image typed ends it, not \(movie.made)")
    check(movie.madeAtImage == 70, "movie: it is made from the image shown, not from \(movie.madeAtImage)")
    check(!sheet.isOpen, "movie: OK closes the sheet")
    sheet.open()
    sheet.edit()
    movie.madeAtImage = -1
    sheet.ok.performClick(nil)
    check(movie.madeAtImage == 70, "movie: a field with the focus and nothing typed leaves the viewer at its image, not at \(movie.madeAtImage)")

    let job = PrintJob()
    sheet = Sheet(target: job, end: #selector(PrintJob.end(_:)))
    job.viewer.horos_printWindow = sheet.window
    sheet.field.target = job
    sheet.field.action = #selector(PrintJob.field(_:))
    sheet.open()
    sheet.type("40")
    sheet.ok.performClick(nil)
    check(job.used == 40 && !sheet.isOpen, "print: the last image typed ends it, not \(job.used)")

    let dicom = DICOMPrint()
    sheet = Sheet(target: dicom, end: #selector(DICOMPrint.end(_:)))
    dicom.window = sheet.window
    sheet.field.target = dicom
    sheet.field.action = #selector(DICOMPrint.setPages(_:))
    sheet.type("40")
    sheet.ok.performClick(nil)
    check(dicom.printed == 40, "DICOM print: the last image typed ends it, not \(dicom.printed)")
    check(HorosAlertPanel.asked.contains("40"), "DICOM print: the question counts the pages typed: \(HorosAlertPanel.asked)")

    // Fields with a binding.
    let volume = Volume(), preferences = volume.processGraph.preferences
    sheet = Sheet(target: volume, end: #selector(Volume.end(_:)))
    volume.growingRegionWindow = sheet.window
    let formatter = NumberFormatter()
    formatter.formatterBehavior = .behavior10_4
    formatter.positiveFormat = "#"
    sheet.field.formatter = formatter
    sheet.field.bind(.value, to: preferences, withKeyPath: "valueObject", options: nil)
    sheet.open()
    sheet.type("150")
    sheet.ok.performClick(nil)
    check(preferences.value == 150 && !sheet.isOpen, "bone removal: the threshold is the one typed, not \(preferences.value)")
    sheet.open()
    sheet.type("abc")
    sheet.ok.performClick(nil)
    check(sheet.isOpen && preferences.value == 150, "bone removal: a text that is no number keeps the sheet open: \(sheet.isOpen), \(preferences.value)")
    sheet.cancel.performClick(nil)
    check(!sheet.isOpen && preferences.value == 1125 && preferences.interval == 1750, "bone removal: Cancel closes it with the CT's values")
    sheet.open()
    sheet.type("77")
    sheet.cancel.performClick(nil)
    sheet.window.makeFirstResponder(nil)
    check(preferences.value == 1125 && preferences.interval == 1750, "bone removal: what was typed before Cancel does not come later: \(preferences.value)")

    let archiver = Archiver()
    sheet = Sheet(target: archiver, end: #selector(Archiver.end(_:)))
    archiver.viewer.horos_saveWindowsStateWindow = sheet.window
    sheet.field.bind(.value, to: archiver.viewer, withKeyPath: "windowsStateName", options: nil)
    sheet.open()
    sheet.type("Before surgery")
    sheet.ok.performClick(nil)
    check(archiver.saved == ["Before surgery"] && !sheet.isOpen, "workspace: it has the name typed, not \(archiver.saved)")
    sheet.open()
    sheet.type("Another")
    sheet.cancel.performClick(nil)
    check(archiver.saved.count == 1 && !sheet.isOpen, "workspace: Cancel saves nothing")
}

NSApplication.shared.setActivationPolicy(.prohibited)
MainActor.assumeIsolated { run() }
if failed { exit(1) }
print("PASS: the value typed last counts in the five sheets")
'''

with tempfile.TemporaryDirectory(prefix='horos-sheet-typed-') as folder:
    d = Path(folder)
    (d / 'main.swift').write_text(PROGRAM)
    (d / 'Window.swift').write_text(source('Nitrogen/Sources/NSWindow+N2.swift'))
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(d / 'main.swift'), str(d / 'Window.swift'),
                            '-o', str(d / 'test')], capture_output=True, text=True)
    if build.returncode != 0:
        print('FAIL: the sheets do not compile:\n' + build.stderr[-4000:])
        sys.exit(1)
    run = subprocess.run([str(d / 'test')], capture_output=True, text=True, timeout=120)
    print(run.stdout.strip() + run.stderr.strip()[:1500])
    sys.exit(1 if run.returncode else 0)
