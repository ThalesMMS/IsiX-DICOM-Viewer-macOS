#!/usr/bin/env python3
"""The 2D viewer's convolution filters: "apply on source" and saved filters.

The editor, the per-slice pass and the final ranges of the edited volume:

* "Apply on source" of a 4D colour series hung on a Mac with more than one
  core: the pass across the slices set a worker condition to the number of
  cores for each time point, and a colour series, which has no such pass,
  took one off it and waited for 0 forever. The passes now go to
  SeriesConvolution, which has no condition to wait on; a colour series must
  still skip the pass across its slices;
* the read of a saved filter took its coefficients and normalization with
  longValue, so a filter saved with 0.5 ran with 0; the Option click that
  opens a filter in the editor read the normalization the same way;
* directional filters must reopen in the same cells used for the preview;
* each time point has its own depth. Compare the source and preview, count
  each application and check the slice and series extrema after both passes;
* the volume check asked between both passes may leave an end slice of another
  matrix out: the pass across the slices is over the new volume, and inside it.

The convolution part of ViewerColourTables.swift, with the members it reads,
is compiled with xcrun swiftc into a class over stand-ins of the viewer, its
slices and its controls, with the IsiXImaging and IsiXPreferences modules. The
question asked before a saved filter is deleted is formatted by that part from
its literal, with viewerFormatArgument, which is compiled as written from
ViewerController+ImagePipelineSupport.swift; the sheet that shows it is a
stand-in. The hang showed only on a Mac with more than one core, as ProcessInfo
reports them.
"""
from pathlib import Path
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
import os
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_flags  # noqa: E402

root = Path(__file__).resolve().parents[1]
PATH = 'Horos/Sources/ViewerColourTables.swift'
source = (root / PATH).read_text(encoding='utf-8')
SUPPORT_PATH = 'Horos/Sources/ViewerController+ImagePipelineSupport.swift'
support_source = (root / SUPPORT_PATH).read_text(encoding='utf-8')
if os.cpu_count() is None or os.cpu_count() < 2:
    print('skipped: the hang needs a Mac with more than one core')
    sys.exit(2)


def block(pattern, text=source, path=PATH):
    """The declaration `pattern` starts, through its closing brace at the same indentation."""
    found = re.search(r'\n( *)' + pattern + r'.*?\n\1}\n', text, re.S)
    if not found:
        sys.exit('FAIL: %s has no %s' % (path, pattern))
    return found.group(0)


try:
    # The convolution filters are the class's last part, up to its closing brace.
    section = source[source.index('    // MARK: - The convolution filters'):source.rindex('\n}\n')] + '\n'
except ValueError:
    sys.exit('FAIL: %s has no convolution section' % PATH)
members = block(r'private var convolutionFilters:') + block(r'private func stored<')
snapshot = block(r'private struct ConvolvedSlices')
window_path = 'Horos/Sources/ViewerWindowLevel.swift'
window = (root / window_path).read_text()
refresh = block(r'func recomputePixMinMax\(', window, window_path) + block(r'private func forEachPETSlice\(', window, window_path)
pix_path = 'Horos/Sources/DCMPix.swift'
pix = (root / pix_path).read_text()
extrema = block(r'var minValueOfSeries:', pix, pix_path) + block(r'var maxValueOfSeries:', pix, pix_path)
# The `%@` argument of the question asked before a saved filter is deleted.
format_argument = block(r'func viewerFormatArgument\(', support_source, SUPPORT_PATH)

harness = r'''
import Foundation
import IsiXImaging
import IsiXPreferences

func check(_ c: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !c() { fputs("FAIL: \(message) (line \(line))\n", stderr); exit(1) }
}
extension Notification.Name {
    static let OsirixUpdateVolumeData = Notification.Name("OsirixUpdateVolumeData")
    static let OsirixUpdateConvolutionMenu = Notification.Name("OsirixUpdateConvolutionMenu")
}
func NSLocalizedString(_ key: String, comment: String) -> String { key }
func viewerIsEqualToString(_ a: String?, _ b: String?) -> Bool { a != nil && a == b }
FORMAT_ARGUMENT
nonisolated(unsafe) var alerts = 0
enum HorosAlertPanel {
    @discardableResult static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { alerts += 1; return 1 }
}
enum ViewerSender {
    static func tag(_ sender: Any?) -> Int { (sender as? MenuItem)?.tag ?? 0 }
    static func string(_ sender: Any?, _ name: String) -> String? { (sender as? MenuItem)?.title }
    static func selectedCellTag(_ sender: Any?) -> Int { 0 }
}
struct ModifierFlags: OptionSet { let rawValue: UInt; static let shift = ModifierFlags(rawValue: 1); static let option = ModifierFlags(rawValue: 2) }
final class Event { var modifierFlags = ModifierFlags() }
@MainActor final class NSApplication {
    static let shared = NSApplication()
    var currentEvent: Event? = Event()
    struct ModalResponse { let rawValue: Int; init(rawValue: Int) { self.rawValue = rawValue } }
}
@MainActor final class NSWindow {
    var sheets = 0
    func beginSheet(_ sheet: NSWindow, completionHandler: ((Int) -> Void)?) { sheets += 1 }
    var ended = 0
    func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) { ended += 1 }
}
enum Alignment { case center }
/// What a control holds: a number given to it, or the text typed over it.
@MainActor class Holder: TypedNumberSource {
    var objectValue: Any?
    var floatValue: Float {
        get { (objectValue as? NSNumber)?.floatValue ?? (stringValue as NSString).floatValue }
        set { objectValue = NSNumber(value: newValue) }
    }
    var stringValue: String { get { objectValue.map { "\($0)" } ?? "" } set { objectValue = newValue as NSString } }
}
@MainActor final class Cell: Holder { var isEnabled = true; var alignment = Alignment.center; var tag = 0 }
@MainActor final class Matrix {
    var cells = (0..<25).map { _ in Cell() }
    var selected = Cell()
    func cell(atRow r: Int, column c: Int) -> Cell? { cells[r * 5 + c] }
    func cell(withTag t: Int) -> Cell? { cells[t] }
    func selectCell(withTag t: Int) { selected.tag = t }
    func selectedCell() -> Cell? { selected }
}
@MainActor final class TextField: Holder {}
final class MenuItem { var title: String?; var tag = 0; init(_ t: String?) { title = t } }
@MainActor final class Menu { let first = MenuItem(nil); func item(at i: Int) -> MenuItem? { first } }
@MainActor final class Popup { var menu: Menu? = Menu() }
@MainActor final class ImageView { var curImage = 0; func setIndex(_ i: Int) {} }

/// A slice: its pixels point into the volume of its time point, as the
/// viewer's slices do.
final class DCMPix: @unchecked Sendable {
    let isRGB: Bool
    let pwidth = 4, pheight = 3
    let fImage: UnsafeMutablePointer<Float>
    let kernelStorage = UnsafeMutablePointer<Float>.allocate(capacity: 25)
    var size: Int16 = 3
    var norm: Float = 9
    private let lock = NSLock()
    private var filtered = 0
    weak var horos_pixArray: NSArray?
    var horos_minValueOfSeries: Float = 0, horos_maxValueOfSeries: Float = 0
    private var seriesMinimumKnown = false, seriesMaximumKnown = false
    var fullwl: Float = 0, fullww: Float = 0
    var samples: [Float] { Array(UnsafeBufferPointer(start: fImage, count: pwidth * pheight)) }
    func computePixMinPixMax() {
        (fullwl, fullww) = ImageWindow.full(fImage, count: pwidth * pheight, isRGB: isRGB)
    }
EXTREMA
    init(rgb: Bool, pixels: UnsafeMutablePointer<Float>) {
        isRGB = rgb
        fImage = pixels
        kernelStorage.initialize(repeating: 1, count: 25)
        computePixMinPixMax()
    }
    deinit { kernelStorage.deallocate() }
    func kernel() -> UnsafeMutablePointer<Float>! { kernelStorage }
    func normalization() -> Float { norm }
    func kernelsize() -> Int16 { size }
    func setConvolutionKernel(_ weights: UnsafeMutablePointer<Float>!, _ size: Int16, _ norm: Float) {
        guard let weights else { return }
        self.size = size
        self.norm = norm
        kernelStorage.update(from: weights, count: Int(size) * Int(size))
    }
    func preview() -> [Float] {
        let filter = ImageConvolution(weights: kernelStorage, size: Int(size), normalization: norm)
        let output = filter.filtered(fImage, width: pwidth, height: pheight)!
        defer { free(output) }
        return Array(UnsafeBufferPointer(start: output, count: pwidth * pheight))
    }
    func applyConvolutionOnSourceImage() {
        lock.lock()
        defer { lock.unlock() }
        filtered += 1
        if !isRGB { fImage.update(from: preview(), count: pwidth * pheight) }
    }
    var timesFiltered: Int { lock.lock(); defer { lock.unlock() }; return filtered }
}

@MainActor final class PresetMenuCache {
    func announce(_ menu: Notification.Name, current: String?, presetsChanged: Bool) {}
}

@MainActor final class Graph {
    unowned let viewer: ViewerController
    init(viewer: ViewerController) { self.viewer = viewer }
    var colourTables: ViewerColourTables { viewer.tables }
}

@MainActor final class ViewerController {
    var horos_curConvMenu: String? = "Blur"
    var horos_curMovieIndex: Int16 = 0
    var volumes: [NSMutableData]
    var frames: [[DCMPix]]
    var lists: [NSArray]
    var leavesFirstSliceOut = false
    var horos_imageView: ImageView? = ImageView()
    var horos_convPopup: Popup? = Popup()
    var horos_matrixName: TextField? = TextField()
    var horos_matrixNorm: TextField? = TextField()
    var horos_sizeMatrix: Matrix? = Matrix()
    var horos_convMatrix: Matrix? = Matrix()
    var horos_addConvWindow: NSWindow? = NSWindow()
    var window: NSWindow? = NSWindow()
    var conv: (size: Int16, norm: Float, matrix: [Float])? = nil
    var volumeDataPosts = 0
    lazy var tables = ViewerColourTables(preferences: preferences, menus: PresetMenuCache())
    var sessionGraph: Graph { Graph(viewer: self) }
    let preferences: MemoryPreferences

    init(rgb: Bool, preferences: MemoryPreferences, depths: [Int] = [5, 5, 5]) {
        self.preferences = preferences
        volumes = depths.enumerated().map { frame, depth in
            let data = NSMutableData(length: depth * 12 * MemoryLayout<Float>.size)!
            let floats = data.mutableBytes.assumingMemoryBound(to: Float.self)
            for i in 0..<(depth * 12) { floats[i] = Float(100 + i * 7 + frame) }
            return data
        }
        frames = zip(volumes, depths).map { data, depth in
            let floats = data.mutableBytes.assumingMemoryBound(to: Float.self)
            return (0..<depth).map { DCMPix(rgb: rgb, pixels: floats + $0 * 12) }
        }
        lists = frames.map { $0 as NSArray }
        for (frame, list) in zip(frames, lists) { for slice in frame { slice.horos_pixArray = list } }
    }
    var viewer: ViewerController { self }
    var horos_maxMovieIndex: Int { frames.count }
REFRESH
    var horos_movieCount: Int { frames.count }
    func horos_pixArray(_ i: Int) -> [DCMPix] { frames[i] }
    func horos_pixList(at i: Int) -> [DCMPix]? { frames[i] }
    func horos_volumeData(at i: Int) -> NSObject? { volumes[i] }
    func isDataVolumicIn4D(_ checkEverythingLoaded: Bool) -> Bool {
        if leavesFirstSliceOut {
            // As the volume check does with an end slice of another matrix: copies
            // without the filter, in a new volume, here with a slice of guard after it.
            leavesFirstSliceOut = false
            let kept = Array(frames[0].dropFirst()), volume = NSMutableData(length: (kept.count + 1) * 12 * MemoryLayout<Float>.size)!
            let floats = volume.mutableBytes.assumingMemoryBound(to: Float.self)
            let copies = kept.enumerated().map { i, slice in
                (floats + i * 12).update(from: slice.fImage, count: 12)
                return DCMPix(rgb: slice.isRGB, pixels: floats + i * 12)
            }
            for i in 0..<12 { floats[kept.count * 12 + i] = -7 }
            (frames, volumes, lists) = ([copies], [volume], [copies as NSArray])
            for slice in copies { slice.horos_pixArray = lists[0] }
        }
        return frames.allSatisfy { $0.count > 4 }
    }
    static func getDisplayed2DViewers() -> NSMutableArray! { [] }
    func applyConvString(_ str: String!) { tables.applyFilter(str, in: self) }
    func setConv(_ m: UnsafeMutablePointer<Float>!, _ s: Int16, _ norm: Float) {
        conv = m == nil ? nil : (s, norm, (0..<Int(s) * Int(s)).map { m[$0] })
        tables.setFilter(m, size: s, normalization: norm, in: self)
    }
    func convMatrixAction(_ sender: Any!) { tables.editorChanged(in: self) }
    func getMatrix(_ size: Int16) -> NSMutableArray! {
        NSMutableArray(array: tables.editorWeights(size: Int(size), in: self).map { NSNumber(value: $0) })
    }
}

SNAPSHOT

@MainActor final class ViewerColourTables {
    private let preferences: any PreferenceStore
    private let menus: PresetMenuCache

    init(preferences: any PreferenceStore, menus: PresetMenuCache) {
        self.preferences = preferences
        self.menus = menus
    }
MEMBERS
SECTION
    private func askToDelete(title: String, message: String, name: String?, in viewer: ViewerController,
                             delete: @escaping @Sendable @MainActor (ViewerController, String) -> Void) {}
}

@MainActor func run() {
    let cores = ProcessInfo.processInfo.processorCount
    // A saved filter with fractional coefficients and normalization.
    let matrix: [Double] = [0.5, 1, 0.5, 1, 2.25, 1, 0.5, 1, 0.5]
    let preferences = MemoryPreferences(registered: ["Convolution": ["Half": ["Size": 3, "Normalization": 7.25, "Matrix": matrix]]])
    let viewer = ViewerController(rgb: false, preferences: preferences)
    viewer.applyConvString("Half")
    check(alerts == 0, "the saved filter was not found")
    check(viewer.conv?.size == 3, "the filter's size is \(String(describing: viewer.conv?.size))")
    check(viewer.conv?.matrix == matrix.map { Float($0) }, "the coefficients \(String(describing: viewer.conv?.matrix)) are not the saved ones \(matrix)")
    check(viewer.conv?.norm == 7.25, "the normalization \(String(describing: viewer.conv?.norm)) is not the saved 7.25")
    check(viewer.horos_curConvMenu == "Half", "the filter is not the current one")

    // Option click on the filter opens it in the editor with its normalization.
    NSApplication.shared.currentEvent?.modifierFlags = .option
    viewer.tables.filterChosen(MenuItem("Half"), in: viewer)
    NSApplication.shared.currentEvent?.modifierFlags = []
    check(viewer.horos_matrixNorm?.floatValue == 7.25, "the editor shows the normalization \(viewer.horos_matrixNorm?.floatValue ?? -1), not 7.25")
    check(viewer.window?.sheets == 1, "the editor did not open")

    for size in [3, 5] {
        let name = "Above \(size)"
        let grid = viewer.horos_convMatrix!
        viewer.horos_sizeMatrix?.selectCell(withTag: size)
        viewer.horos_matrixNorm?.floatValue = 1
        viewer.horos_matrixName?.stringValue = name
        for cell in grid.cells { cell.floatValue = 0 }
        grid.cell(atRow: 1, column: 2)?.floatValue = 1
        viewer.convMatrixAction(nil)
        let slot = (size / 2 - 1) * size + size / 2
        check(viewer.conv?.matrix.firstIndex(of: 1) == slot, "preview transposed the \(size) × \(size) kernel")
        let save = MenuItem(name)
        save.tag = 1
        viewer.tables.endFilterEditor(save, in: viewer)
        check(viewer.conv?.matrix.firstIndex(of: 1) == slot, "saving transposed the kernel")
        for cell in grid.cells { cell.floatValue = 0 }
        NSApplication.shared.currentEvent?.modifierFlags = .option
        viewer.tables.filterChosen(MenuItem(name), in: viewer)
        NSApplication.shared.currentEvent?.modifierFlags = []
        check(grid.cell(atRow: 1, column: 2)?.floatValue == 1 && grid.cell(atRow: 2, column: 1)?.floatValue == 0,
              "reopening put the weight in a different cell")
    }

    // The weights typed, with the region's decimal separator or a point: shown, summed and saved whole.
    do {
        let grid = viewer.horos_convMatrix!, save = MenuItem("Typed")
        save.tag = 1
        viewer.horos_sizeMatrix?.selectCell(withTag: 3)
        viewer.horos_matrixName?.stringValue = "Typed"
        for half in ["0.5", "0,5"] where half == "0.5" || Locale.current.decimalSeparator == "," {
            for cell in grid.cells { cell.stringValue = "" }
            grid.cell(atRow: 1, column: 1)?.stringValue = half
            grid.cell(atRow: 2, column: 2)?.stringValue = "1"
            viewer.tables.sumEditorWeights(in: viewer)
            check(viewer.horos_matrixNorm?.floatValue == 1.5, "Sum of \(half) and 1 is \(viewer.horos_matrixNorm?.floatValue ?? -1)")
            check(viewer.conv?.matrix.max() == 1 && viewer.conv?.matrix.contains(0.5) == true && viewer.conv?.norm == 1.5, "\(half) is shown as \(String(describing: viewer.conv))")
            viewer.tables.endFilterEditor(save, in: viewer)
            viewer.applyConvString("Typed")
            check(viewer.conv?.matrix.contains(0.5) == true && viewer.conv?.norm == 1.5, "\(half) is saved as \(String(describing: viewer.conv))")
        }
        // Not a number: said, and the editor stays open with the normalization it had. Cancel leaves it.
        let ended = viewer.horos_addConvWindow!.ended, said = alerts
        grid.cell(atRow: 1, column: 1)?.stringValue = "abc"
        viewer.tables.sumEditorWeights(in: viewer)
        viewer.tables.endFilterEditor(save, in: viewer)
        check(alerts == said + 2 && viewer.horos_addConvWindow!.ended == ended && viewer.horos_matrixNorm?.floatValue == 1.5, "a weight that is not a number is taken")
        save.tag = 0
        viewer.tables.endFilterEditor(save, in: viewer)
        check(alerts == said + 2 && viewer.horos_addConvWindow!.ended == ended + 1, "Cancel asks for a number")
        alerts = 0
    }

    // Apply on source, a 4D colour series: every slice filtered once, no pass
    // across the slices, and it returns.
    let colour = ViewerController(rgb: true, preferences: preferences)
    let before = colour.volumes.map { Data($0) }
    colour.tables.applyFilterToPixels(in: colour)
    check(colour.frames.allSatisfy { $0.allSatisfy { $0.timesFiltered == 1 } }, "a colour series' slices were not each filtered once")
    check(zip(colour.volumes, before).allSatisfy { Data($0.0) == $0.1 }, "a colour series went through the pass across its slices")
    check(colour.horos_curConvMenu == "No Filter", "the filter stays on after apply on source")

    // A non-idempotent filter distinguishes an omitted slice from a repeated one.
    for depths in [[3], [3, 3], [3, 4], [4, 3], [5, 6], [6, 5], [5, 5, 5]] {
        let scalar = ViewerController(rgb: false, preferences: preferences, depths: depths)
        let original = scalar.frames.map { $0.map(\.samples) }
        let limits = scalar.frames.map { ($0[0].minValueOfSeries, $0[0].maxValueOfSeries) }
        var weights: [Float] = [0, 0, 0, 0, 2, 0, 0, 0, 0]
        scalar.setConv(&weights, 3, 1)
        let preview = scalar.frames.map { $0.map { $0.preview() } }
        for (t, frame) in scalar.frames.enumerated() {
            check(frame.map(\.samples) == original[t], "the preview edited time point \(t)")
            check(limits[t] == (frame[0].minValueOfSeries, frame[0].maxValueOfSeries), "the preview changed the range")
            for (i, slice) in frame.enumerated() {
                check(preview[t][i].dropFirst(slice.pwidth).elementsEqual(original[t][i].dropFirst(slice.pwidth).map { 2 * $0 }),
                      "incorrect preview at \(t), \(i)")
            }
        }
        scalar.tables.applyFilterToPixels(in: scalar)
        let across = scalar.isDataVolumicIn4D(true)
        for (t, frame) in scalar.frames.enumerated() {
            for (i, slice) in frame.enumerated() {
                check(slice.timesFiltered == 1, "filtered \(t), \(i) in \(depths) \(slice.timesFiltered) times")
                let expected = across ? Array(repeating: original[t][0][0], count: slice.pwidth)
                    + preview[t][i].dropFirst(slice.pwidth).map { 2 * $0 } : preview[t][i]
                check(slice.samples == expected, "wrong volume at \(t), \(i) in \(depths)")
                check(slice.fullwl - slice.fullww / 2 == expected.min() && slice.fullwl + slice.fullww / 2 == expected.max(),
                      "stale slice range at \(t), \(i)")
            }
            let values = frame.flatMap(\.samples)
            check(frame.allSatisfy { $0.minValueOfSeries == values.min() && $0.maxValueOfSeries == values.max() },
                  "stale series range at time point \(t)")
        }
    }

    // The volume check leaves the first slice out, of another matrix: the pass
    // across the slices is over the volume there is now, by the filter chosen.
    do {
        let mixed = ViewerController(rgb: false, preferences: preferences, depths: [6])
        let original = mixed.frames[0].map(\.samples)
        var weights: [Float] = [0, 0, 0, 0, 2, 0, 0, 0, 0]
        mixed.setConv(&weights, 3, 1)
        mixed.leavesFirstSliceOut = true
        mixed.tables.applyFilterToPixels(in: mixed)
        check(mixed.frames[0].count == 5, "the first slice was not left out")
        for (i, slice) in mixed.frames[0].enumerated() {
            let expected = Array(repeating: original[1][0], count: 4) + original[i + 1].dropFirst(4).map { 4 * $0 }
            check(slice.samples == expected, "slice \(i) without the first one: \(slice.samples), not \(expected)")
        }
        let floats = mixed.volumes[0].bytes.assumingMemoryBound(to: Float.self)
        check((60..<72).allSatisfy { floats[$0] == -7 }, "the pass across the slices wrote past the end of the volume")
    }

    // Without a filter: said so, nothing filtered.
    let none = ViewerController(rgb: false, preferences: preferences)
    none.horos_curConvMenu = "No Filter"
    none.tables.applyFilterToPixels(in: none)
    check(alerts == 1 && none.frames.allSatisfy { $0.allSatisfy { $0.timesFiltered == 0 } }, "apply on source ran without a filter")
    print("ok on \(cores) cores")
}
MainActor.assumeIsolated { run() }
'''
harness = harness.replace('FORMAT_ARGUMENT', format_argument).replace('SNAPSHOT', snapshot).replace('MEMBERS', members).replace('SECTION', section)
harness = harness.replace('EXTREMA', extrema).replace('REFRESH', refresh)

with tempfile.TemporaryDirectory() as work:
    program = Path(work) / 'main.swift'
    program.write_text(harness)
    flags = module_flags('IsiXImaging', Path(work) / 'modules') + module_flags('IsiXPreferences', Path(work) / 'modules')
    binary = Path(work) / 'convolution'
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(program), str(root / 'Horos/Sources/TypedNumber.swift'), *flags, '-o', str(binary)],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not build:\n' + built.stderr[-4000:])
    try:
        # A region with a decimal comma, where a point is read too.
        ran = subprocess.run([str(binary), '-AppleLocale', 'pt_BR', '-AppleICUNumberSymbols', '{}'], capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        sys.exit('FAIL: apply on source never returns')
    if ran.returncode:
        sys.exit(ran.stderr.strip() or 'FAIL: the harness exited with %d' % ran.returncode)

print('ok: editor round trip, fractional presets, seven scalar series layouts, volume and slice ranges, 4D colour completion')
