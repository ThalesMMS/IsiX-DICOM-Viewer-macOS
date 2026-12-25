"""ROIManagerController.swift compiled whole over doubles of the viewer, its views and its ROIs, with a real window.

The window is made here in place of the nib, with the controller as its
delegate, as ROIManager.xib has it; everything else of the controller is the
application's. The doubles record, at each undo step, what the ROIs held then.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
SKIPPED = 2
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def members(name, *signatures):
    """The declarations of `signatures` in the source `name`, each from its line through its closing brace."""
    source = (SOURCES / name).read_text(encoding='utf-8')
    code = indicator.swift_code(source)
    taken = []
    for signature in signatures:
        at = source.rindex('\n', 0, source.index(signature)) + 1
        depth, index = 0, code.index('{', at)
        while True:
            depth += {'{': 1, '}': -1}.get(code[index], 0)
            index += 1
            if depth == 0:
                break
        taken.append(source[at:index] + '\n')
    return '\n'.join(taken)


DOUBLES = r'''
import AppKit
import IsiXImaging
import IsiXPreferences
import IsiXROI

public enum ToolMode: Int16 {
    case tMesure = 5, tROI = 6, tOval = 9, tOPolygon = 10, tCPolygon = 11, tAngle = 12, tText = 13, tPencil = 15
    case tPlain = 20, tAxis = 26, tDynAngle = 27, tTAGT = 29
}
let ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3
public struct RGBColor { public var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }

extension NSNotification.Name {
    static let OsirixCloseViewer = NSNotification.Name("closeViewer"), OsirixROIChange = NSNotification.Name("roiChange")
    static let OsirixRecomputeROI = NSNotification.Name("recompute"), OsirixRemoveROI = NSNotification.Name("removeROI")
    static let OsirixDCMUpdateCurrentImage = NSNotification.Name("currentImage"), OsirixROISelected = NSNotification.Name("roiSelected")
    static let OsirixUpdateView = NSNotification.Name("updateView"), OsirixROIRemovedFromArray = NSNotification.Name("removedFromArray")
}

public class MyPoint: NSObject {
    let point: NSPoint
    init(_ x: CGFloat, _ y: CGFloat) { point = NSPoint(x: x, y: y) }
}

public class DCMPix: NSObject {
    func computeROI(_ roi: ROI, _ mean: inout Float, _ total: inout Float, _ dev: inout Float, _ min: inout Float, _ max: inout Float) {}
}

@MainActor public class ROI: NSObject {
    var name: String!, comments: String!
    var type = ToolMode.tROI
    var hidden = false, locked = false, selectable = true
    var roImode = ROI_sleep
    var groupID: TimeInterval = 0
    var rgbcolor = RGBColor(), opacity: Float = 1
    var thickness: Float = 2 { didSet { thickness = min(max(thickness.rounded(), 1), 20) } }
    var displayTextualData = true
    var structureLink: ROIStructureLink?
    var points: NSMutableArray! = NSMutableArray()
    var hasPhysicalScale = true
    var measurementScaleLabel = "", measurementScaleCode = ""
    init(_ name: String, _ comments: String? = nil) { self.name = name; self.comments = comments }
    func setColor(_ color: RGBColor, globally: Bool) { rgbcolor = color }
    func setOpacity(_ value: Float, globally: Bool) { opacity = value }
    func setThickness(_ value: Float, globally: Bool) { thickness = min(max(value.rounded(), 1), 20) }
    func roiArea() -> Float { 1 }
    var measuredAngle: Float? { nil }
    func mesureLength(_ pixels: UnsafeMutablePointer<Float>?) -> Float { 1 }
    func isValidForVolume() -> Bool { false }
}
public class HorosVolumeLengthROI: ROI { let distanceMM = 1.0 }

public class DCMView: NSView {
    var curImage: Int16 = 0
    var flippedData = false
    weak var viewer: ViewerController?
    var horos_curRoiList: NSMutableArray? { viewer?.lists[Int(curImage)] as? NSMutableArray }
    func windowController() -> NSWindowController? { viewer }
    func deleteROIs(_ rois: [ROI]) { horos_curRoiList?.removeObjects(in: rois) }
    func stopROIEditingForce(_ force: Bool) {}
    func setIndex(_ index: Int16) { curImage = index }
}

@MainActor public class OSIWindowController: NSWindowController {
    func add(toUndoQueue kind: String!) {}
}

@MainActor public class ViewerController: OSIWindowController {
    /// The series shown, as the title of the window says it.
    var seriesTitle = ""
    var horos_maxMovieIndex: Int16 = 1, horos_curMovieIndex: Int16 = 0, horos_windowWillClose = false
    var horos_undoQueue: NSMutableArray? = NSMutableArray()
    let first = DCMView(), second = DCMView()
    let lists: NSMutableArray
    /// What each step recorded.
    var steps: [[String]] = []

    init(_ rois: [[ROI]]) {
        lists = NSMutableArray(array: rois.map { NSMutableArray(array: $0) })
        super.init(window: nil)
        first.viewer = self
        Self.alive.append(self)
    }
    required init?(coder: NSCoder) { nil }
    /// The controllers do not retain their viewer, which outlives them.
    private static var alive: [ViewerController] = []
    var rois: [ROI] { lists.flatMap { $0 as! [ROI] } }
    override func add(toUndoQueue kind: String!) {
        steps.append(rois.map(describe))
        horos_undoQueue?.add(NSObject())
    }
    /// The state recorded last is taken, as an undo does.
    func undone() { horos_undoQueue?.removeLastObject() }
    func horos_roiList(at index: Int) -> NSMutableArray? { lists }
    func imageView() -> DCMView! { first }
    func imageViews() -> NSArray! { [first, second] }
    func curMovieIndex() -> Int16 { 0 }
    func roiList() -> NSMutableArray! { lists }
    func pixList() -> NSMutableArray! { NSMutableArray(array: lists.map { _ in DCMPix() }) }
    func getNumberOfImages() -> Int16 { Int16(lists.count) }
    func needsDisplayUpdate() {}
    func renameSeriesROIwithName(_ name: String?, newName: String?) { for roi in rois where roi.name == name { roi.name = newName } }
}
/// The jump to the slice of a ROI chosen, which takes the synchronized viewers along.
@MainActor struct ViewerSlices {
    let viewer: ViewerController
    func show(index: Int, movingOthers: Bool) {
        precondition(movingOthers, "the jump to a ROI leaves the synchronized viewers behind")
        viewer.first.curImage = Int16(index)
    }
}
@MainActor func describe(_ roi: ROI) -> String {
    "\(roi.name ?? "")|\(roi.comments ?? "")|\(roi.opacity)|\(roi.thickness)|\(roi.rgbcolor.red)|\(roi.hidden)|\(roi.locked)|\(roi.groupID != 0)|\(roi.displayTextualData)"
}

// What the window shows or opens besides, which nothing here looks at.
struct PreferencesSource { let preferences = MemoryPreferences([:]); static let process = PreferencesSource() }
extension MemoryPreferences: @retroactive @unchecked Sendable {}
enum PaneFit { static func fitColumns(of table: NSTableView) {} }
enum LengthPresentation {
    static func string(millimetres: Double) -> String { "" }
    static func string(centimetres: Double) -> String { "" }
    static func string(pixels: Double) -> String { "" }
}
enum ROIObjectJoin { static func isUnnamed(_ name: String?) -> Bool { name == nil || name == "" || name == "Unnamed" } }
struct ROIGroupSlice: Sendable {
    @MainActor static func snapshot(_ rois: [Int: [ROI]], images: [DCMPix], areaOf: (ROI) -> Double) -> [ROIGroupSlice] { [] }
    @MainActor static func origins(_ images: [DCMPix]) -> [SIMD3<Double>] { [] }
}
struct ROIGroupMeasurements: Sendable {
    var volumeText: String?, gapText: String?, dimensionsText: String?
    static func measure(_ slices: [ROIGroupSlice], origins: [SIMD3<Double>]) -> Self { Self() }
}
@MainActor struct FormerROIManagerTable {
    init(viewer: ViewerController?) {}
    var count: Int { 0 }
    func value(column: String?, row: Int) -> Any? { nil }
}
struct ViewerRatioMember { let roi: ROI, slice: Int }
@MainActor enum ViewerLengthRatio {
    static let title = ""
    static func isRatio(_ a: ROI, over b: ROI) -> Bool { false }
    static func add(numerator: ViewerRatioMember, denominator: ViewerRatioMember, in viewer: ViewerController) -> ROI? { nil }
}
@MainActor enum ViewerROICSVExport {
    /// The viewer whose ROIs were exported last.
    static var exported: ViewerController?
    static func runExportPanel(for viewer: ViewerController, sheetOn window: NSWindow?) { exported = viewer }
    static func pixelArea(of roi: ROI) -> Double { 0 }
}
@MainActor enum ViewerROINames { static func seriesTitle(of viewer: ViewerController) -> String { viewer.seriesTitle } }
enum StudyMetadataExport {
    static func csv(fromRows rows: [[String]]) -> String { "" }
    static func data(forCSV text: String) -> Data { Data() }
}
@MainActor func horosWindowControllerIsClosing(_ controller: NSWindowController?) -> Bool { false }
extension NSWindowController {
    func loadWindowReadingCatalog() -> Bool { false }
    @objc func curROI() -> ROI! { nil }
}

/// The window of the nib: its delegate is the controller.
@MainActor func managerWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1136, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.title = "ROI Manager"
    return window
}

@MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

/// Runs the main run loop until the list was made again, which waits 0.12 s for more changes.
@MainActor func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3)) }

/// A ROI Manager on screen, driven as its user does.
@MainActor final class Manager {
    let controller: ROIManagerController, outline: NSOutlineView, comments: NSTextView
    let nameField: NSTextField, colorWell: NSColorWell, opacity: NSSlider, thickness: NSSlider
    var window: NSWindow { controller.window! }

    init(_ viewer: ViewerController) {
        // The reference the code that makes one leaves to it, given back when it closes.
        controller = Unmanaged.passRetained(ROIManagerController(viewer: viewer)).takeUnretainedValue()
        controller.window!.delegate = unsafeBitCast(controller, to: NSWindowDelegate.self)
        controller.window!.orderFront(nil)
        let all = views(controller.window!.contentView!)
        outline = all.first { $0 is NSOutlineView } as! NSOutlineView
        // The search field may have the first text view, its field editor.
        comments = all.first { ($0 as? NSTextView)?.isFieldEditor == false } as! NSTextView
        nameField = all.first { ($0 as? NSTextField)?.action == NSSelectorFromString("nameEdited:") } as! NSTextField
        colorWell = all.first { $0 is NSColorWell } as! NSColorWell
        opacity = all.first { ($0 as? NSSlider)?.action == NSSelectorFromString("opacityChanged:") } as! NSSlider
        thickness = all.first { ($0 as? NSSlider)?.action == NSSelectorFromString("thicknessChanged:") } as! NSSlider
        controller.fireUpdate(nil)
        settle()
    }

    /// The names of the rows selected.
    var selection: [String] { outline.selectedRowIndexes.map { ((outline.item(atRow: $0) as! ROIManagerRow).roi as! ROI).name } }
    func select(_ rows: Int...) { outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false) }
    func select(_ rois: [ROI]) {
        outline.selectRowIndexes(IndexSet((0..<outline.numberOfRows).filter { row in rois.contains { $0 === (outline.item(atRow: row) as? ROIManagerRow)?.roi } }),
                                 byExtendingSelection: false)
    }
    /// Clicks into the comments, and types `text` over what they have.
    func type(_ text: String) {
        window.makeFirstResponder(comments)
        comments.insertText(text, replacementRange: NSRange(location: 0, length: (comments.string as NSString).length))
    }
    func leaveField() { window.makeFirstResponder(outline) }
    /// The window is left for another, without the field ending its editing.
    func leaveWindow() { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window) }
}

@MainActor var failures = 0
@MainActor func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { print("FAIL: " + message()); failures += 1 } }
'''


# ROI Info, for a test that opens none.
NO_INFO = '''
import AppKit
final class ROIWindow: NSWindowController { convenience init(roi: ROI, _ viewer: ViewerController) { self.init(window: nil) } }
'''


def manager_source():
    source = (SOURCES / 'ROIManagerController.swift').read_text(encoding='utf-8')
    nib = 'self.init(windowNibName: "ROIManager")'
    assert source.count(nib) == 1, 'the controller no longer opens the ROIManager nib'
    return source.replace(nib, 'self.init(window: managerWindow())\n        windowDidLoad()')


def run(name, driver, extra=None):
    """Compiles the controller, its doubles, the sources of `extra` and `driver`, runs them, and returns the exit status."""
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    files = {'doubles.swift': DOUBLES + members('ViewerController+ROIState.swift', '@MainActor struct ViewerROISlices {'),
             'ROIManagerController.swift': manager_source(),
             'steps.swift': (SOURCES / 'ROIEditSteps.swift').read_text(encoding='utf-8'),
             'keys.swift': (SOURCES / 'TextEditingMenuKeys.swift').read_text(encoding='utf-8'),
             'ROIManagerModel.swift': (SOURCES / 'ROIManagerModel.swift').read_text(encoding='utf-8'),
             **({'info.swift': NO_INFO} if extra is None else extra), 'main.swift': driver}
    with tempfile.TemporaryDirectory(prefix=f'horos-{name}-') as directory:
        work = Path(directory)
        for file, text in files.items():
            (work / file).write_text(text, encoding='utf-8')
        flags = [flag for module in ('IsiXImaging', 'IsiXROI', 'IsiXPreferences') for flag in module_flags(module, work / 'modules')]
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '6', '-module-name', 'ROIEdits',
                                '-module-cache-path', str(work / 'cache'), *flags, *(str(work / file) for file in files),
                                '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            errors = [line for line in built.stderr.splitlines() if ' error: ' in line]
            print('FAIL: the ROI Manager does not compile with its doubles\n' + '\n'.join(errors)[:6000])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=120)
        if run.stdout.strip():
            print(run.stdout.strip())
        if run.returncode:
            print(f'FAIL: exit {run.returncode} ' + run.stderr.strip()[-1500:])
            return 1
    return 0
