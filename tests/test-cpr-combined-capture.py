#!/usr/bin/env python3
"""Compile the curved MPR capture with a view that records the pixels requested.

Exercise both reformations, a hidden section, the single-view path, a missing
image and an unsuccessful write. The container has no pixel capture method.

The lines of the sections, their letters and distances, which an export without
the sections hides, are asked of the container: its property is compiled over
stand-ins of its two views, and reaches the stretched view as the straightened
one. The export puts back the state it found.
"""
from pathlib import Path
import subprocess
import tempfile

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
controller = (sources / 'CPRController.swift').read_text()
container = (sources / 'CPRView.swift').read_text()
at = container.index('    @objc public dynamic var displayTransverseLines: Bool {')
lines = container[at:container.index('\n    }\n', at) + 7].replace('@objc public dynamic ', '')
start = controller.index('    private func captureCPR(')
method = controller[start:controller.index('\n    }', start) + 6]
capture = (sources / 'CPRCapture.swift').read_text()
export = controller[controller.index('func endDCMExportSettings('):controller.index('@objc(imageForFrame:maxFrame:)')]
assert export.count('captureCPR(') == 2, 'current image and rotation need the same capture'
assert 'GeneratedSeriesImport.process.add(producedFiles)' in export and 'producedFiles.value(' not in export
rotation = export[export.index('let initialAngle = _curvedPath'):export.index('NSLog("Export Rotation:')]
assert 'cprViewWillEditCurvedPath' not in rotation and 'cprViewDidEditCurvedPath' not in rotation
assert 'setStretchedProjection(requestStretched, angle: initialAngle + angle)' in rotation
kept = export.index('let copyDisplayTransverseLines = cprView?.displayTransverseLines ?? false')
hidden = export.index('if !includeTransverse {\n                cprView?.displayTransverseLines = false')
assert kept < hidden < export.index('cprView?.displayTransverseLines = copyDisplayTransverseLines')
assert export.count('displayTransverseLines = ') == 2, 'the export leaves the lines in another state than it found'
for view in ('CPRStraightenedView', 'CPRStretchedView'):
    text = (sources / f'{view}.swift').read_text()
    textual = text[text.index('func drawTextualData('):][:200]
    assert 'if _displayTransverseLines {' in textual and '} else if _displayTransverseLines {' in text, view
assert export.count('interpolationMode = self.selectedInterpolationMode') == 4
setup = rotation[:rotation.index('let progress = Wait(')]
present = rotation[rotation.index('rotationPath.angle ='):rotation.index('guard let path = self.captureCPR(')]

source = r'''
import CoreGraphics
import Foundation

struct DICOMExport {}
struct CPR8BitRGBExportImageFormat { static let rawValue = 1 }
typealias CPRExportImageFormat = Int
class CPRCurvedPath {
    var angle: CGFloat = 0.27
    func copy() -> Any { CPRCurvedPath() }
}
enum ViewSecondaryCapture {
    static var failures = 0
    static func reportFailure() { failures += 1 }
}
class NSWindow {
    func convertToBacking(_ r: NSRect) -> NSRect { r.applying(.init(scaleX: 2, y: 2)) }
}
class DCMView {
    var curvedPath: CPRCurvedPath?
    /// The ROIs of a section are put back once it shows the path as it was.
    var lent: [CPRCurvedPath?] = [], putBack: [CPRCurvedPath?] = []
    func lendROICopies() -> () -> Void { lent.append(curvedPath); return { self.putBack.append(self.curvedPath) } }
    var window: NSWindow?
    var isHiddenOrHasHiddenAncestor = false
    var visibleRect: NSRect
    var bounds: NSRect { NSRect(origin: .zero, size: visibleRect.size) }
    let origin: NSPoint
    var captured: [DCMView] = []
    var frames: [NSRect] = []
    var geometry = false
    var succeeds = true
    init(_ window: NSWindow, _ x: Int, _ y: Int, _ width: Int, _ height: Int) {
        self.window = window
        origin = NSPoint(x: x, y: y)
        visibleRect = NSRect(x: 0, y: 0, width: width, height: height)
    }
    func convert(_ r: NSRect, to: DCMView?) -> NSRect { r.offsetBy(dx: origin.x, dy: origin.y) }
    func exportDCMCurrentImage(_ exporter: DICOMExport?, size: Int32, views: [Any], viewsRect: [Any],
                               exportSpacingAndOrigin: Bool) -> [AnyHashable: Any]? {
        captured = views as! [DCMView]
        frames = (viewsRect as! [NSValue]).map { $0.rectValue }
        geometry = exportSpacingAndOrigin
        return succeeds ? ["file": "image.dcm"] : [:]
    }
}
class Reformation { var displayTransverseLines = true }
class ReformationContainer {
    let _straightenedView: Reformation? = Reformation(), _stretchedView: Reformation? = Reformation()
    var isStretched = false
    var reformationViewMessages: Reformation? { isStretched ? _stretchedView : _straightenedView }
''' + lines + r'''
}
class Container {
    var curvedPath: CPRCurvedPath?
    func waitUntilPixUpdate() {}
    var active: DCMView?
    func reformationView() -> Any? { active }
}
class Controller {
    var _curvedPath: CPRCurvedPath? = CPRCurvedPath()
    let exportImageFormat = 1
    func rotate(_ cancel: Bool) {
''' + setup + r'''
        for i in 0..<24 {
            guard let rotationPath else { fatalError("missing rotation path") }
            let angle = CGFloat(i) * 0.09
''' + present + r'''
            precondition(cprView?.curvedPath?.angle == 0.27 + angle)
            precondition(bottomTransverseView?.curvedPath?.angle == 0.27 + angle)
            precondition(_curvedPath?.angle == 0.27)
            if cancel && i == 4 { return }
        }
    }
    var cprView: Container? = Container()
    var topTransverseView: DCMView?, middleTransverseView: DCMView?, bottomTransverseView: DCMView?
    func isPlaneMeasurable() -> Bool { true }
    func capture(_ all: Bool) -> String? { captureCPR(DICOMExport(), size: 0, includeTransverse: all) }
''' + method + r'''
}
let both = ReformationContainer()
for stretched in [false, true] {
    both.isStretched = stretched
    let found = both.displayTransverseLines
    both.displayTransverseLines = false
    precondition(both._stretchedView?.displayTransverseLines == false, "the stretched view keeps the lines in the capture")
    precondition(both._straightenedView?.displayTransverseLines == false && !both.displayTransverseLines)
    both.displayTransverseLines = found
    precondition(both._stretchedView?.displayTransverseLines == true && both._straightenedView?.displayTransverseLines == true)
}
let c = Controller(), w = NSWindow()
let curve = DCMView(w, 10, 15, 60, 25), stretched = DCMView(w, 10, 10, 60, 30)
let upper = DCMView(w, 70, 30, 10, 10), mid = DCMView(w, 70, 20, 10, 10), lower = DCMView(w, 70, 10, 10, 10)
c.topTransverseView = upper
c.middleTransverseView = mid
c.bottomTransverseView = lower
for cancelled in [false, true] {
    c.rotate(cancelled)
    precondition(c.cprView?.curvedPath === c._curvedPath && lower.curvedPath === c._curvedPath)
}
precondition(lower.lent.count == 2 && lower.putBack.count == 2 && lower.putBack.allSatisfy { $0 === c._curvedPath })
precondition(c.capture(true) == nil)
c.cprView?.active = curve
precondition(c.capture(false) == "image.dcm" && curve.captured.isEmpty && curve.geometry)
precondition(c.capture(true) == "image.dcm" && !curve.geometry)
precondition(curve.captured.elementsEqual([curve, upper, mid, lower], by: { $0 === $1 }))
precondition(curve.frames == [NSRect(x: 20, y: 30, width: 120, height: 50),
                              NSRect(x: 140, y: 60, width: 20, height: 20),
                              NSRect(x: 140, y: 40, width: 20, height: 20),
                              NSRect(x: 140, y: 20, width: 20, height: 20)])
c.cprView?.active = stretched
mid.isHiddenOrHasHiddenAncestor = true
precondition(c.capture(true) == "image.dcm")
precondition(stretched.captured.elementsEqual([stretched, upper, lower], by: { $0 === $1 }))
precondition(stretched.frames == [NSRect(x: 20, y: 20, width: 120, height: 60), curve.frames[1], curve.frames[3]])
stretched.succeeds = false
precondition(c.capture(true) == nil)
stretched.succeeds = true
upper.visibleRect = .zero
lower.window = nil
precondition(c.capture(true) == nil && ViewSecondaryCapture.failures == 2)
precondition(c.capture(false) == "image.dcm" && stretched.geometry)
'''
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(source)
    (work / 'CPRCapture.swift').write_text(capture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor',
                    str(work / 'main.swift'), str(work / 'CPRCapture.swift'), '-o', str(work / 'check')], check=True)
    subprocess.run([str(work / 'check')], check=True)
print('Combined CPR capture uses the active image and matched frames for visible sections.')
