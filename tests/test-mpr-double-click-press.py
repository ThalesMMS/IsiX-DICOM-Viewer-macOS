#!/usr/bin/env python3
"""The double click that fills the window with a plane of the 3D MPR or of the orthogonal MPR spends its press.

A double click on a plane fills the window with it, and another brings the
three planes back. The view moves and changes size under the pointer, while
the point a press started at is kept in the view's coordinates. A move of the
mouse between the second press and its release was then measured from that
point as a drag of hundreds of points: with the window tool, the width fell
to almost nothing or the level left the image's range, and the window went to
the three planes.

* The branch of the double click that changes the layout marks the press.
* A marked press ignores the moves of the mouse and ends at its release
  without ending a tool.
* The next press starts unmarked.
* Each window of the 3D MPR and of the curved MPR knows for itself whether one
  of its views fills it, and where its dividers go back to; Reset and Views,
  which lay the window out anew, end that. ReconstructionPaneZoom.swift is
  compiled over stand-ins of the two controllers, with real split views: the
  mark was one for the app, so that filling a window took the lines of the
  planes off the others, and opening one kept another from coming back.
* A plane that fills the curved MPR leaves the views of the curve and of its
  sections without a size, and they come back with the zoom and the pan they
  had, on a Retina screen or not, by a double click as by Reset and Views: a
  view scales its zoom by its change of size, and came back at a hundredth of
  it. The change of size is compiled from DCMView+Geometry.swift, and the
  places of the views from CPRClusterView.swift.

    python3 tests/test-mpr-double-click-press.py [<git revision>]

A revision reads the source from it instead of the tree: the negative control.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
PATH = 'Horos/Sources/MPRDCMView.swift'


def read(path):
    if revision:
        shown = subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True)
        return shown.stdout.decode('utf-8') if shown.returncode == 0 else ''
    return (ROOT / path).read_text(encoding='utf-8')


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening + 1:index]
    return ''


def statements(body):
    """The body without comments and blank lines, one statement a line."""
    lines = [re.sub(r'\s*//.*$', '', line).strip() for line in body.splitlines()]
    return [line for line in lines if line]


source = read(PATH)
down = block(source, 'public override dynamic func mouseDown(with theEvent: NSEvent)')
dragged = statements(block(source, 'public override dynamic func mouseDragged(with theEvent: NSEvent)'))
up = statements(block(source, 'public override dynamic func mouseUp(with theEvent: NSEvent)'))
failures = []


def check(name, condition):
    if not condition:
        failures.append(name)


check('the view has the three mouse methods', bool(down and dragged and up))

# The double click: its branch that moves the dividers marks the press, the one that opens a ROI's information does not.
double = block(down, 'if clickCount == 2 && self.horos_drawingROI == false')
single = down[down.find(double) + len(double):] if double else ''
layout = double[double.find('} else {'):] if double else ''
information = double[:double.find('} else {')] if double else ''
check('the double click that moves the dividers marks the press',
      'togglePaneZoom(ofPlane: viewID)' in layout and re.search(r'\bpressChangedLayout = true\b', layout) is not None)
check('the double click on a ROI does not mark it', 'pressChangedLayout' not in information)
check('a single press starts unmarked',
      re.search(r'\bpressChangedLayout = false\b', single) is not None
      and single.find('pressChangedLayout = false') < single.find('super.mouseDown'))

# A marked press: no move reaches a tool, and the release ends none.
check('a move of a marked press does nothing', bool(dragged) and dragged[0] == 'if pressChangedLayout { return }')
guard = next((i for i, line in enumerate(up) if line.startswith('if pressChangedLayout')), None)
tool = next((i for i, line in enumerate(up) if 'super.mouseUp' in line or '_vrView?.mouseUp' in line), None)
check('the release of a marked press ends no tool', guard is not None and tool is not None and guard < tool
      and up[guard + 1:guard + 4] == ['pressChangedLayout = false', 'dontCheckRoiChange = false', 'return'])
ended = next((i for i, line in enumerate(up) if 'planePressEnded' in line), None)
check('the release still ends the press of the plane', ended is not None and guard is not None and ended < guard)

# The orthogonal MPR: the same press, in its view.
orthogonal = read('Horos/Sources/OrthogonalMPRView.swift')
o_down = block(orthogonal, 'public override dynamic func mouseDown(with event: NSEvent)')
o_double = block(o_down, 'if event.clickCount == 2')
o_single = o_down[o_down.find(o_double) + len(o_double):] if o_double else ''
o_dragged = statements(block(orthogonal, 'public override dynamic func mouseDragged(with event: NSEvent)'))
o_up = statements(block(orthogonal, 'public override dynamic func mouseUp(with event: NSEvent)'))
check('orthogonal: the double click marks the press',
      'doubleClick' in o_double and re.search(r'\bpressChangedLayout = true\b', o_double) is not None)
check('orthogonal: a single press starts unmarked',
      'pressChangedLayout = false' in o_single and o_single.find('pressChangedLayout = false') < o_single.find('super.mouseDown'))
check('orthogonal: a move of a marked press does nothing',
      bool(o_dragged) and o_dragged[0] == 'if pressChangedLayout { return }')
check('orthogonal: the release unmarks the press and ends as any other',
      o_up[:3] == ['pressChangedLayout = false', 'if IsiXPluginHost.shared.mpr.take(event, in: self) { return }',
                   'super.mouseUp(with: event)'])

# Whether a view fills the window is read from the window, and the layouts that place every divider end it.
for name in ('MPRDCMView', 'CPRMPRDCMView', 'CPRStretchedView', 'CPRStraightenedView', 'CPRTransverseView'):
    view = '\n'.join(statements('\n' + read(f'Horos/Sources/{name}.swift')))
    check(f'{name}: the double click goes through the window', 'togglePaneZoom(ofPlane:' in view)
    check(f'{name}: the state of the window is the app\'s', re.search(r'\b(frameZoomed|splitPosition|mprFrameZoomed|mprSplitPosition)\b', view) is None)
check('Reset and Views of the 3D MPR leave a plane marked as filling the window',
      'paneZoom.layoutReplaced()' in block(read('Horos/Sources/MPRController.swift'), 'private func applyViewsPosition()'))
check('Reset and Views of the curved MPR leave a view marked as filling the window',
      'paneLayoutReplaced()' in block(read('Horos/Sources/CPRController.swift'), 'private func setViewsPositionValue(_ newViewsPosition: ViewsPosition)'))
globals_ = read('Horos/Sources/MPRDCMView+CAPI.m')
check('the C globals of the plugin SDK are gone',
      '__attribute__((used)) BOOL frameZoomed' in globals_ and '__attribute__((used)) int splitPosition[3];' in globals_)

STANDINS = '''
import AppKit

@MainActor var frameZoomed: ObjCBool = false
@MainActor var splitPosition: (Int32, Int32, Int32) = (0, 0, 0)

final class DCMPix {
    let pwidth: Int, pheight: Int
    init(_ size: NSSize) { (pwidth, pheight) = (Int(size.width * 1.2), Int(size.height * 1.2)) }
}
/// The zoom of a view, scaled by its changes of size as the image view does.
class DCMView: NSView {
    var curDCM: DCMPix?, scaleValue: Float = 1, origin = NSPoint.zero, previous = NSSize.zero
    override var frame: NSRect { didSet { previous = frame.size } }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if @@CHANGES@@ {
            let yChanged = ViewTransform.resizeFactor(from: previous, to: size)
            scaleValue *= yChanged
            origin.x *= CGFloat(yChanged)
            origin.y *= CGFloat(yChanged)
        }
    }
    /// A picture made for the size of the view when it is drawn: one of the size it had keeps the zoom.
    func draw(standard: Float) {
        guard frame.width > 0, frame.height > 0 else { return }
        let made = DCMPix(frame.size)
        if made.pwidth != curDCM?.pwidth || made.pheight != curDCM?.pheight { (scaleValue, origin) = (standard, .zero) }
        curDCM = made
    }
}
enum ViewTransform {
@@FACTOR@@
}
final class CPRTransverseView: DCMView {}
final class CPRStretchedView: DCMView {}
/// The view of the curve: the reformation shown and the other one, of its size.
final class CPRView: NSView {
    let shown = CPRStretchedView(), other = CPRStretchedView(), delegate: AnyObject? = nil
    override var frame: NSRect { didSet { for view in [shown, other] { view.frame = bounds } } }
    override init(frame: NSRect) { super.init(frame: frame); addSubview(shown) }
    required init?(coder: NSCoder) { nil }
    func stenosisReformationViews() -> [NSView] { [shown, other] }
}

final class Camera { var forceUpdate = false }
final class CPRMPRDCMView: NSView {
    let camera: Camera? = Camera()
    var updates = 0
    func restoreCamera() {}
    func updateViewMPR(onLoading: Bool) { updates += 1 }
}

@MainActor func split(_ vertical: Bool, _ panes: [NSView]) -> NSSplitView {
    let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
    split.isVertical = vertical
    split.dividerStyle = .thin
    for pane in panes { split.addSubview(pane) }
    split.adjustSubviews()
    return split
}

@MainActor final class MPRController {
    let paneZoom = ReconstructionPaneZoom(), planes = (0..<3).map { _ in NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100)) }
    let horizontalSplit: NSSplitView?, verticalSplit: NSSplitView?
    init() {
        horizontalSplit = split(false, [planes[0], planes[1]])
        verticalSplit = split(true, [horizontalSplit!, planes[2]])
        layOut()
    }
    /// What Reset and Views do.
    func layOut() {
        paneZoom.layoutReplaced()
        verticalSplit?.setPosition(700, ofDividerAt: 0)
        horizontalSplit?.setPosition(300, ofDividerAt: 0)
    }
    var sizes: [NSSize] { planes.map(\\.frame.size) }
}

@MainActor final class CPRController {
    let paneZoom = ReconstructionPaneZoom()
    let mprView1: CPRMPRDCMView? = CPRMPRDCMView(), mprView2: CPRMPRDCMView? = CPRMPRDCMView(), mprView3: CPRMPRDCMView? = CPRMPRDCMView()
    let curve = CPRClusterView()
    let cprView: CPRView? = CPRView(frame: .zero)
    let topTransverseView: CPRTransverseView? = CPRTransverseView(), middleTransverseView: CPRTransverseView? = CPRTransverseView()
    let bottomTransverseView: CPRTransverseView? = CPRTransverseView()
    var curveViews: [DCMView] { [cprView!.shown, cprView!.other, topTransverseView!, middleTransverseView!, bottomTransverseView!] }
    let horizontalSplit1: NSSplitView?, horizontalSplit2: NSSplitView?, verticalSplit: NSSplitView?
    init() {
        for view in [cprView!, topTransverseView!, middleTransverseView!, bottomTransverseView!] as [NSView] { curve.addSubview(view) }
        (curve.mainView, curve.topView, curve.middleView, curve.bottomView) = (cprView, topTransverseView, middleTransverseView, bottomTransverseView)
        for view in [mprView1!, mprView2!, mprView3!, curve] { view.frame = NSRect(x: 0, y: 0, width: 100, height: 100) }
        horizontalSplit1 = split(false, [mprView1!, mprView2!])
        horizontalSplit2 = split(false, [mprView3!, curve])
        verticalSplit = split(true, [horizontalSplit1!, horizontalSplit2!])
        horizontalSplit1?.setPosition(260, ofDividerAt: 0)
        layOut()
    }
    /// What Reset and Views do.
    func layOut() {
        paneLayoutReplaced()
        verticalSplit?.setPosition(600, ofDividerAt: 0)
        horizontalSplit2?.setPosition(400, ofDividerAt: 0)
    }
    var sizes: [NSSize] { [mprView1!, mprView2!, mprView3!, curve].map(\\.frame.size) }
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }

    static func main() {
        let first = MPRController(), second = MPRController(), laidOut = first.sizes
        check(laidOut[0] == NSSize(width: 700, height: 300) && laidOut[2].width > 490, "the 3D MPR is not laid out: \\(laidOut)")
        for plane in 1...3 {
            first.togglePaneZoom(ofPlane: Int32(plane))
            let filled = first.sizes[plane - 1]
            check(first.paneZoom.isZoomed && filled.width > 1190 && filled.height > 790, "plane \\(plane) does not fill its window: \\(filled)")
            check(!second.paneZoom.isZoomed && second.sizes == laidOut, "plane \\(plane) of a window changed another one")
            // Another window opens, and one of its planes comes and goes.
            let third = MPRController()
            third.togglePaneZoom(ofPlane: 1)
            third.togglePaneZoom(ofPlane: 1)
            check(first.paneZoom.isZoomed && third.sizes == laidOut, "a window opened since changed the first, or did not come back")
            first.togglePaneZoom(ofPlane: Int32(plane))
            check(!first.paneZoom.isZoomed && first.sizes == laidOut, "the planes did not come back from plane \\(plane): \\(first.sizes)")
            // Reset or Views, then a double click again.
            first.togglePaneZoom(ofPlane: Int32(plane))
            first.layOut()
            check(!first.paneZoom.isZoomed && first.sizes == laidOut, "Reset leaves plane \\(plane) marked as filling the window")
        }

        let curved = CPRController(), other = CPRController(), curvedLayout = curved.sizes
        for view in [1, 2, 3, nil] as [Int32?] {
            curved.togglePaneZoom(ofPlane: view)
            let filled = curved.sizes[Int(view ?? 4) - 1], name = view.map { "plane \\($0)" } ?? "the curve"
            check(filled.width > 1190 && filled.height > 790, "\\(name) does not fill its curved MPR: \\(filled)")
            check(frameZoomed.boolValue && splitPosition == (600, 260, 400), "the globals of the plugin SDK are not the window's: \\(splitPosition)")
            check(!other.paneZoom.isZoomed && other.sizes == curvedLayout, "\\(name) of a curved MPR changed another one")
            other.togglePaneZoom(ofPlane: 2)
            other.togglePaneZoom(ofPlane: 2)
            check(curved.paneZoom.isZoomed && other.sizes == curvedLayout, "the second curved MPR did not come back by itself")
            let updates = curved.mprView1!.updates
            curved.togglePaneZoom(ofPlane: view)
            check(!curved.paneZoom.isZoomed && !frameZoomed.boolValue && curved.sizes == curvedLayout,
                  "the curved MPR did not come back from \\(name): \\(curved.sizes)")
            check(curved.mprView1!.updates == updates + 1, "the planes were not reconstructed at their size")
            curved.togglePaneZoom(ofPlane: view)
            curved.layOut()
            check(!curved.paneZoom.isZoomed && curved.sizes == curvedLayout, "Views leaves \\(name) filling the curved MPR: \\(curved.sizes)")
        }

        // The zoom and the pan of the views of the curve, each its own, as the user left them.
        for backing in [1, 2] as [Float] {
            let window = CPRController(), standards = [0.8 * backing, 0.8 * backing, 1, 1, 1], names = ["the curve", "the other reformation", "A", "B", "C"]
            func draw() { for (view, standard) in zip(window.curveViews, standards) { view.draw(standard: standard) } }
            draw()
            for (i, view) in window.curveViews.enumerated() { (view.scaleValue, view.origin) = (standards[i] * (1.25 + Float(i)), NSPoint(x: 10 + i, y: -20 - i)) }
            let framed = window.curveViews.map { ($0.scaleValue, $0.origin) }
            for plane in [1, 2, 3] as [Int32] {
                for (way, back) in [("a double click", { window.togglePaneZoom(ofPlane: plane) }), ("Views", { window.layOut() })] {
                    window.togglePaneZoom(ofPlane: plane)
                    check(window.curveViews.allSatisfy { $0.frame.width * $0.frame.height == 0 }, "plane \\(plane) leaves the views of the curve a size")
                    draw()
                    back()
                    draw()
                    for (i, view) in window.curveViews.enumerated() {
                        check((view.scaleValue, view.origin) == framed[i],
                              "\\(names[i]) comes back from plane \\(plane) by \\(way) with scale \\(view.scaleValue) at \\(view.origin), not \\(framed[i])")
                    }
                }
            }
            // The window changes size while a plane fills it: the pictures are made anew, at their own scale.
            for plane in [1, 2, 3] as [Int32] {
                window.togglePaneZoom(ofPlane: plane)
                window.verticalSplit!.setFrameSize(NSSize(width: 1000 + 50 * CGFloat(plane), height: 700))
                window.togglePaneZoom(ofPlane: plane)
                draw()
                check(window.curveViews.map(\\.scaleValue) == standards && window.curveViews.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 },
                      "a window resized while plane \\(plane) fills it shows the curve at \\(window.curveViews.map(\\.scaleValue))")
            }
        }
        exit(failed ? 1 : 0)
    }
}
'''

geometry, transform = read('Horos/Sources/DCMView+Geometry.swift'), read('Modules/IsiXImaging/Sources/ViewGeometry/ViewTransform.swift')
changes = re.search(r'\} else if (previous\.width[^{]*?) \{\s*let yChanged = ViewTransform\.resizeFactor\(from: previous, to: rect\.size\)', geometry)
factor = block(transform, 'func resizeFactor(from previous: CGSize, to size: CGSize) -> Float')
check('the change of size of a view was not found', changes is not None and bool(factor))

if not failures:
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        (folder / 'StandIns.swift').write_text(
            STANDINS.replace('@@CHANGES@@', changes.group(1))
            .replace('@@FACTOR@@', 'static func resizeFactor(from previous: CGSize, to size: CGSize) -> Float {' + factor + '}'), encoding='utf-8')
        (folder / 'CPRClusterView.swift').write_text(read('Horos/Sources/CPRClusterView.swift'), encoding='utf-8')
        (folder / 'ReconstructionPaneZoom.swift').write_text(read('Horos/Sources/ReconstructionPaneZoom.swift'), encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-o', folder / 'probe', *sorted(folder.glob('*.swift'))],
                               capture_output=True, text=True)
        if built.returncode:
            failures.append('the probe does not compile:\n' + built.stderr)
        else:
            ran = subprocess.run([folder / 'probe'], capture_output=True, text=True, timeout=60)
            if ran.returncode:
                failures.append(ran.stdout + ran.stderr)

check('the curved MPR sets a zoom of its own as a plane gives the window back',
      re.search(r'cprView\?\.scaleValue\s*=', read('Horos/Sources/CPRMPRDCMView.swift')) is None)

if failures:
    print('FAIL: ' + '; '.join(failures))
    sys.exit(1)
print('PASS: the double click that changes the layout of the 3D MPR and of the orthogonal MPR spends its press, and is the window\'s own')
