#!/usr/bin/env python3
"""Exercise the Set Pixels sheet's target checks without opening a viewer.

Compile the production preparation, restore-choice and confirmation methods
against stand-ins for the controls. Record which requests reach the pixel
writer. The raster and phase plans are covered by ROISetPixelsJobTests.

The values typed in the sheet are read whole in the user's region, by the
production reader of typed numbers: run once in a region with a decimal comma
and once in one with a point. One that is not a number is said, sets no pixel
and leaves the sheet open.
"""
from pathlib import Path
import subprocess
import tempfile


sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
editing = (sources / 'ViewerController+ROI+Editing.swift').read_text()
start = editing.index('@MainActor enum ViewerROISetPixels {')
sheet = editing[start:editing.index('    static func recomputeROIs(', start)]
text = editing.index('fileprivate func sameText(')
same_text = editing[text:editing.index('\n}', text) + 2]

def inline(path):
    """A source of the app or of a module, for a program compiled as one module."""
    return (Path(__file__).resolve().parents[1] / path).read_text().replace('import IsiXImaging\n', '')


driver = r'''
import AppKit

final class ROI {
    var name: String? = "Pair"
    var hidden = false, selectable = true, selected = false
}

struct ViewerShownROIs {
    let selected: [ROI]
    init(_ viewer: ViewerController) { selected = viewer.rois.filter(\.selected) }
}

final class Cell {
    var isEnabled = true
    let tag: Int
    init(_ tag: Int) { self.tag = tag }
}

final class Control {
    enum State: Int { case off, on }
    var state = State.off
    var isEnabled = true
    var floatValue: Float = 0 { didSet { objectValue = NSNumber(value: floatValue) } }
    var objectValue: Any?
    var stringValue: String { objectValue.map { "\($0)" } ?? "" }
    let cells = (0...2).map(Cell.init)
    var tag = 0
    func cell(withTag t: Int) -> Cell? { cells[t] }
    func selectedCell() -> Cell? { cells[tag] }
    func selectedTag() -> Int { tag }
    func selectCell(withTag t: Int) { tag = t }
    func orderOut(_ sender: Any?) {}
    func getWLWW(_ l: inout Float, _ w: inout Float) {}
    func setWLWW(_ l: Float, _ w: Float) {}
}

extension Control: TypedNumberSource {}
@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { messages.append(message ?? ""); return 0 }
}

final class ViewerController: NSObject {
    var rois = [ROI()]
    var horos_curMovieIndex = 0, horos_maxMovieIndex = 2
    var horos_postprocessed = false
    var horos_maxValueText: Control? = Control(), horos_minValueText: Control? = Control()
    var horos_newValueText: Control? = Control(), horos_newValueMatrix: Control? = Control()
    var horos_checkMinValue: Control? = Control(), horos_checkMaxValue: Control? = Control()
    var horos_setROI4DSeries: Control? = Control(), horos_roiSetPixWindow: Control? = Control()
    var horos_InOutROI: Control? = Control(), horos_AllROIsRadio: Control? = Control()
    var horos_imageView: Control? = Control()
    var requests: [Int16] = [], values: [Float] = []
    func horos_pixList(at index: Int) -> Int { index }
    func selectedROI() -> ROI? {
        if rois.count == 1 {
            // The viewer can return a lone ROI even if it refused selection.
            rois[0].selected = !rois[0].hidden
            return rois[0]
        }
        return rois.last(where: \.selected)
    }
    @MainActor func roiSetPixelsCheckButton(_ sender: ViewerController) {
        ViewerROISetPixels.updateRestoreChoice(in: self)
    }
    func saveROI(_ movie: Int) {}
    func roiSetPixels(_ roi: ROI?, _ scope: Int16, _ propagate: Bool, _ outside: Bool,
                      _ low: Float, _ high: Float, _ value: Float, _ restore: Bool) {
        if scope != 2 { precondition(roi === rois.last(where: \.selected)) }
        requests.append(scope)
        values = [low, high, value]
    }
}

func viewerPix(_ v: ViewerController, _ movie: Int, _ slice: Int) -> (maxValueOfSeries: Float, minValueOfSeries: Float)? { (100, 0) }
@MainActor enum ViewerROIPanels {
    static func beginSheet(_ sheet: Control?, in viewer: ViewerController) {}
    static var ends = 0
    static func endSheet(_ sheet: Control?, _ tag: Int) { ends += 1 }
}
enum ViewerROIEdits {
    enum Event { case OsirixUpdateVolumeData }
    static func post(_ event: Event, _ list: Int) {}
}

SAME_TEXT
SHEET
    static func recomputeROIs(in viewer: ViewerController, level: Float, width: Float) {}
}

@main struct Check {
    @MainActor static func main() {
        let viewer = ViewerController()
        let scope = viewer.horos_AllROIsRadio!, side = viewer.horos_InOutROI!
        func begin() {
            viewer.requests = []
            ViewerROISetPixels.beginSheet(in: viewer)
        }
        func confirm(_ tag: Int = 1) {
            ViewerROISetPixels.endSheet(tag, sender: nil, in: viewer)
        }
        viewer.rois[0].hidden = true
        begin()
        precondition(!side.isEnabled && !scope.cells[0].isEnabled && !scope.cells[1].isEnabled)
        precondition(scope.tag == 2 && scope.cells[2].isEnabled)
        scope.tag = 0
        confirm()
        precondition(viewer.requests.isEmpty)
        begin()
        confirm()
        precondition(viewer.requests == [2])

        for choice in [0, 1] {
            for mutation in 0...7 {
                let roi = ROI()
                viewer.rois = [roi]
                viewer.horos_curMovieIndex = 0
                begin()
                precondition(side.isEnabled && scope.cells[choice].isEnabled && scope.tag == 0)
                scope.tag = choice
                side.tag = 1
                switch mutation {
                case 0: roi.hidden = true
                case 1: roi.selected = false
                case 2: roi.selectable = false
                case 3: viewer.rois = []
                case 4: viewer.rois = [ROI()]; viewer.rois[0].selected = true
                case 5: roi.name = "Other"
                case 6: viewer.horos_curMovieIndex = 1
                default: break
                }
                confirm()
                precondition(viewer.requests == (mutation == 7 ? [Int16(choice)] : []))
            }
        }
        begin()
        confirm(0)
        precondition(viewer.requests.isEmpty)

        // The values typed: whole, with the region's decimal separator or a point.
        let comma = Locale.current.decimalSeparator == ","
        let new = viewer.horos_newValueText!, low = viewer.horos_minValueText!, high = viewer.horos_maxValueText!
        func set(_ texts: (new: Any, low: Any, high: Any)) -> Bool {
            begin()
            scope.tag = 2
            (viewer.horos_checkMinValue!.state, viewer.horos_checkMaxValue!.state) = (.on, .on)
            (new.objectValue, low.objectValue, high.objectValue) = texts
            ViewerROIPanels.ends = 0
            HorosAlertPanel.messages = []
            confirm()
            precondition(viewer.requests.count == ViewerROIPanels.ends && viewer.requests.count + HorosAlertPanel.messages.count == 1)
            return viewer.requests == [2]
        }
        precondition(set(("0.5", "-2.25", "1250.5")) && viewer.values == [-2.25, 1250.5, 0.5])
        precondition(set(("0,5", "-2,25", "1250,5")) == comma && (!comma || viewer.values == [-2.25, 1250.5, 0.5]))
        // What the sheet opened with is used to its last bit.
        precondition(set((NSNumber(value: Float(0.1)), NSNumber(value: Float.pi), "8")) && viewer.values == [Float.pi, 8, 0.1])
        for bad in ["abc", "", "0.5x", "1.250,5"] {
            for texts in [(bad, "0", "1"), ("0", bad, "1"), ("0", "0", bad)] { precondition(!set(texts), "\(texts)") }
        }
        // A value that is not used may hold anything, and Cancel reads none.
        (viewer.horos_checkMinValue!.state, viewer.horos_checkMaxValue!.state) = (.off, .off)
        begin()
        scope.tag = 2
        (new.objectValue, low.objectValue, high.objectValue) = ("4", "abc", "")
        confirm()
        precondition(viewer.requests == [2] && viewer.values == [-Float.greatestFiniteMagnitude, .greatestFiniteMagnitude, 4])
        begin()
        new.objectValue = "abc"
        confirm(0)
        precondition(viewer.requests.isEmpty)
        print("PASS: hidden, stale and valid ROI targets, explicit whole image, cancellation, typed values in \(Locale.current.identifier)")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='roi-pixel-sheet-') as folder:
    check = Path(folder) / 'Check.swift'
    check.write_text(driver.replace('SAME_TEXT', same_text).replace('SHEET', sheet))
    typed = Path(folder) / 'Typed.swift'
    typed.write_text(inline('Horos/Sources/TypedNumber.swift') + inline('Modules/IsiXImaging/Sources/Calibration/CalibrationNumber.swift'))
    binary = Path(folder) / 'check'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library',
                    sources / 'IdentityToken.swift', check, typed, '-o', binary], check=True)
    for region in ('pt_BR', 'en_US'):
        subprocess.run([binary, '-AppleLocale', region, '-AppleICUNumberSymbols', '{}'], check=True)
