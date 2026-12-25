#!/usr/bin/env python3
"""The CPR views edit the curve and tell their delegate as they should.

The three plane views of the Curved MPR (CPRMPRDCMView):
- the assisted-path message is sent to a delegate that answers it, not to
  one that answers -CPRViewDidEditCurvedPath:, which raised an unrecognized
  selector without the assisted method;
- Delete posts OsirixDeletedCurvedPathNotification only when the curve was
  deleted, not when the alert was cancelled;
- the mouse up moves the cross to a dragged node only, not to the node index
  -1 of a transverse section token;
- a node pressed and deleted, or let go by Return, before the button is
  released leaves no edit open: the insertion that follows reaches the window
  and each edit has its own undo (the press, the keys, the release and the
  insertion are compiled from the source over a window that keeps count);
- a flipped image swaps the arrows once: the key test is compiled from the
  source and run for each arrow and flip, where the second test swapped them
  back and both arrows moved the same way;
- the ROI manager and the 2D points are released: nothing is retained by hand.

The stretched and transverse views:
- a click on an end node of the stretched view sends no «will edit», and its
  mouse up now sends no «did edit»: the count went to -1 and undo stopped;
- without a centerline, the stretched view finds no node near the mouse,
  where a zero vector made a click near the origin insert one;
- a node dragged in the stretched view is placed from the picture shown at
  the mouse down (path, centerline, normal, mid-height and spacing), never at
  the origin, and the nodes stay drawn while it is dragged;
- the vectors and tangents of the transverse export lines are freed;
- the lines of the planes and of the transverse sections free the two Bezier
  paths each one is computed from, and the sections' are computed again only
  when the path, a section or the width they show changed, not at every draw
  when none of them is vertical: the methods run on synthetic paths, where the
  lines are known;
- only the left button starts an edit of the path, in the stretched and the
  straightened views, and the Stenosis tool takes only that button: a node or a
  line taken by the right button was never let go, as its release does not reach
  -mouseUp:, and the next left drag moved it;
- the transverse view copies its display info, as its header declares, asks
  for a new slice only when the path's sections differ (the comparison is run
  by test-cpr-archive-and-fill.py), and leaves out a plane whose buffer it
  cannot acquire instead of releasing it and adding an empty DCMPix;
- a ROI copied and pasted on the same transverse section lands on the original,
  whatever the direction of the section; copied from a section and pasted on
  another, or on the same one once it turned, it lands as far from the middle,
  in mm, while a ROI copied from an image of another kind is placed by its
  origin (what draws, copies and pastes the ROIs is compiled from the source);
- a ROI drawn on the vessel in the stretched and the straightened views stays
  on it when the view changes shape, as the window or the Stenosis strip does
  (-followPath, which both views send, is compiled from the source).

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import n3_geometry_harness  # noqa: E402

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        try:
            return subprocess.check_output(['git', '-C', str(root), 'show', revision + ':' + path],
                                           stderr=subprocess.DEVNULL).decode('utf-8')
        except subprocess.CalledProcessError:
            return ''
    full = root / path
    return full.read_text(encoding='utf-8') if full.exists() else ''


def code(text):
    """Without comments, so that what they recall is not taken for a call."""
    text = '\n'.join(line.split('//')[0] for line in text.split('\n'))
    return re.sub(r'/\*.*?\*/', '', text, flags=re.S)


def block(text, signature):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth = 0
    for index in range(opening, len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[opening:index + 1]
    return ''


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


mpr = code(read('Horos/Sources/CPRMPRDCMView.swift'))
if not mpr:
    print('FAIL: no CPRMPRDCMView.swift')
    sys.exit(1)

# The assisted message goes to a delegate that answers it.
assisted = block(mpr, 'func sendDidEditAssistedCurvedPath()')
check('responds(to: #selector(CPRViewDelegate.cprViewDidEditAssistedCurvedPath(_:)))' in assisted
      and 'cprViewDidEditCurvedPath' not in assisted,
      'the assisted-path message is sent to a delegate asked for -CPRViewDidEditCurvedPath:')

# Delete notifies only a deletion.
delete = block(mpr, 'func deleteCurrentCurvedPath()')
check('-> Bool' in mpr[mpr.find('func deleteCurrentCurvedPath()'):][:80] and 'return true' in delete
      and 'return false' in delete,
      'deleteCurrentCurvedPath does not say whether the curve was deleted')
key_down = block(mpr, 'override dynamic func keyDown(with theEvent: NSEvent)')
posting = re.search(r'if\s+self\.deleteCurrentCurvedPath\(\)\s*\{[^{}]*OsirixDeletedCurvedPath', key_down)
check(posting is not None,
      'Delete posts OsirixDeletedCurvedPathNotification although the deletion was cancelled')

# The mouse up reads a node only for a node token.
mouse_up = block(mpr, 'override dynamic func mouseUp(with theEvent: NSEvent)')
at = mouse_up.find('nodes.object(at:')
guard = mouse_up[max(0, at - 400):at]
check(at >= 0 and 'controlTokenIsNode(draggedToken)' in guard and 'nodeIndex < nodes.count' in guard,
      'the mouse up reads the node of a transverse section token (index -1)')

# A press on a node, Delete or Return, and the release, run over a window that keeps count of the edits.
EDITS = r'''
import Foundation

typealias CPRCurvedPathControlToken = Int
let controlTokenNone = -1
struct N3Vector { var x = 0.0 }
extension NSValue { func n3VectorValue() -> N3Vector { N3Vector(x: (self as! NSNumber).doubleValue) } }
extension NSNotification.Name { static let OsirixUpdateCurvedPathCost = NSNotification.Name("cost"), OsirixDeletedCurvedPath = NSNotification.Name("deleted") }

final class CPRCurvedPath {
    var nodes: NSMutableArray
    init(_ nodes: [Double]) { self.nodes = NSMutableArray(array: nodes) }
    var values: [Double] { nodes.map { ($0 as! NSNumber).doubleValue } }
    static func controlTokenIsNode(_ token: Int) -> Bool { token >= 0 }
    static func nodeIndexForToken(_ token: Int) -> Int { token }
    func relativePosition(forControlToken token: Int) -> Double { 0 }
    func removeNode(at index: Int) { nodes.removeObject(at: index) }
    func insertNode(atRelativePosition x: Double) -> Int { nodes.add(x); return nodes.count - 1 }
    func clearPath() { nodes.removeAllObjects() }
}
final class DisplayInfo { var draggedPositionHidden = false, mouseCursorHidden = false, draggedPosition = 0.0, mouseCursorPosition = 0.0 }
@objc protocol CPRViewDelegate: NSObjectProtocol {
    @objc optional func cprViewWillEditCurvedPath(_ view: Any!)
    @objc optional func cprViewDidUpdateCurvedPath(_ view: Any!)
    @objc optional func cprViewDidEditCurvedPath(_ view: Any!)
}
struct Decision { let accepted: Bool }
final class Session { let nodes: Int; init(_ nodes: Int) { self.nodes = nodes }; func complete() -> Decision { Decision(accepted: nodes >= 3) } }
final class Lifecycle { func markCurveReady() -> Bool { true } }

/// The window: the path the other views show, an undo for each edit, the edits open.
final class Window: NSObject, CPRViewDelegate {
    var curvedPathCreationMode = false, renderLifecycle: Lifecycle? = Lifecycle()
    var shown: [Double] = [], undo: [[Double]] = [], open = 0, crosses = 0
    func cprViewWillEditCurvedPath(_ view: Any!) { open += 1; undo.append(shown) }
    func cprViewDidUpdateCurvedPath(_ view: Any!) { shown = (view as! Plane)._curvedPath!.values }
    func cprViewDidEditCurvedPath(_ view: Any!) { open -= 1; shown = (view as! Plane)._curvedPath!.values }
    func cprView(_ view: Plane, setCrossCenter node: N3Vector) { crosses += 1 }
}

final class Plane: NSObject {
    weak var _delegate: CPRViewDelegate?
    weak var windowControllerIvar: Window?
    var _curvedPath: CPRCurvedPath?, _displayInfo: DisplayInfo? = DisplayInfo(), needsDisplay = false
@@STORED@@
    init(_ window: Window, _ nodes: [Double]) {
        (_delegate, windowControllerIvar, _curvedPath, draggedToken) = (window, window, CPRCurvedPath(nodes), controlTokenNone)
        window.shown = nodes
    }
    func horosCurvedPathSession() -> Session { Session(_curvedPath!.nodes.count) }
    func setClosedHandCursor() {}
    func sendWillEditDisplayInfo() {}
    func sendDidEditDisplayInfo() {}
    func deleteCurrentCurvedPath() -> Bool { false }
    func sendWillEditCurvedPath() @@WILL@@
    func sendDidUpdateCurvedPath() @@UPDATE@@
    func sendDidEditCurvedPath() @@DID@@
    func beginDraggingNode() @@BEGIN@@
    func returnKey() @@RETURN@@
    func deleteKey() @@DELETE@@
    func press(_ token: Int) {
        draggedToken = token
        if CPRCurvedPath.controlTokenIsNode(draggedToken) { self.beginDraggingNode() }
    }
    func release() {
@@RELEASE@@
    }
    func click(at relativePositionOnCurve: Double) @@INSERT@@
    var count: Int { editingCurvedPathCount }
}

var wrong: [String] = []
func check(_ ok: Bool, _ what: String) { if !ok { wrong.append(what) } }

for key in ["Delete", "Return", "Return with two nodes", "no key", "a second press"] {
    let window = Window(), nodes = key == "Return with two nodes" ? [1.0, 2] : [1.0, 2, 3, 4, 5], plane = Plane(window, nodes)
    window.curvedPathCreationMode = key.hasPrefix("Return")
    plane.press(1)
    check(window.open == 1, "\(key): the press on a node opens no edit")
    switch key {
    case "Delete": plane.deleteKey()
    case "no key": break
    case "a second press": plane.press(2) // The other button, before the first is released.
    default: plane.returnKey()
    }
    check(window.open == 1, "\(key): the edit is closed before the button is released")
    plane.release()
    check(plane.count == 0 && window.open == 0, "\(key): the release leaves \(plane.count) edits counted and \(window.open) open in the window")
    check(window.crosses == (["no key", "a second press"].contains(key) ? 1 : 0), "\(key): the cross goes to a node that was let go")
    let left = key == "Delete" ? [1.0, 3, 4, 5] : key == "Return with two nodes" ? [] : nodes
    check(window.shown == left && window.undo == [nodes], "\(key): the window shows \(window.shown), with undo of \(window.undo)")
    plane.click(at: 9)
    check(window.shown == left + [9], "\(key): a node inserted afterwards does not reach the window, which shows \(window.shown)")
    check(window.undo == [nodes, left], "\(key): the insertion has no undo of its own: \(window.undo)")
    plane.release()
    check(plane.count == 0 && window.open == 0, "\(key): the release after an insertion unbalances the edits")
}
print(wrong.joined(separator: "\n"))
'''
release = mouse_up[mouse_up.find('if draggedToken != controlTokenNone {'):mouse_up.find('if (_displayInfo?.draggedPositionHidden')]
mouse_down = block(mpr, 'override dynamic func mouseDown(with theEvent: NSEvent)')
edits = {'STORED': '\n'.join(re.findall(r'^    private var (?:editingCurvedPathCount|draggedToken|pressEditsPath)\b.*$', mpr, re.M)),
         'WILL': block(mpr, 'func sendWillEditCurvedPath()'), 'UPDATE': block(mpr, 'func sendDidUpdateCurvedPath()'),
         'DID': block(mpr, 'func sendDidEditCurvedPath()'), 'BEGIN': block(mpr, 'func beginDraggingNode()'),
         'RETURN': block(mpr, 'func stopCurvedPathCreationMode()'),
         'DELETE': block(key_down, 'else if tool == .tCurvedROI && (c == NSDeleteCharacter'),
         'RELEASE': release, 'INSERT': block(mouse_down, 'if distanceToCurve < 5')}
missing = [name for name, text in edits.items() if not text.strip()]
if missing:
    failures.append('the edits of a press on a node were not found: ' + ', '.join(missing))
elif shutil.which('xcrun') is None:
    print('skipped the edits of a press: needs xcrun (swiftc)', file=sys.stderr)
else:
    program = EDITS
    for name, text in edits.items():
        program = program.replace('@@%s@@' % name, text)
    with tempfile.TemporaryDirectory(prefix='horos-cpr-edits-') as tmp:
        tmp = Path(tmp)
        (tmp / 'main.swift').write_text(program)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', str(tmp / 'main.swift'), '-o', str(tmp / 'edits')],
                               capture_output=True, text=True)
        if built.returncode:
            failures.append('the edits of a press on a node did not compile: ' + built.stderr[-2500:])
        else:
            result = subprocess.run([str(tmp / 'edits')], capture_output=True, text=True)
            failures += [line for line in result.stdout.split('\n') if line.strip()]
            if result.returncode:
                failures.append('the edits of a press on a node ended with %d' % result.returncode)

# The ROI manager and the 2D points are not retained by hand.
check('passRetained' not in mpr, 'CPRMPRDCMView still retains an object by hand (ROI manager or 2D point)')
check(re.search(r'unowned\(unsafe\)\s+var\s+_ROIManager', mpr) is None,
      'the ROI manager is still held unretained, leaked')

# The stretched view pairs its edits.
stretched = code(read('Horos/Sources/CPRStretchedView.swift'))
down = block(stretched, 'override dynamic func mouseDown(with event: NSEvent)')
up = block(stretched, 'override dynamic func mouseUp(with event: NSEvent)')
end_node = block(down, 'if i == 0 || i == (_curvedPath?.nodes.count ?? 0) - 1')
check(end_node != '' and '_sendWillEditCurvedPath' not in end_node,
      'a click on an end node of the stretched view now sends «will edit»; the test expects none')
flags = down.count('_isEditingDraggedNode = true')
check(flags == 2, 'the stretched view does not record which node drags sent «will edit» (%d of 2)' % flags)
did = re.search(r'if\s+_isEditingDraggedNode\s*\{\s*self\._sendDidEditCurvedPath\(\)\s*\}', up)
check(did is not None, 'the stretched view sends «did edit» after a click on an end node, which sent no «will edit»')
check('_isEditingDraggedNode = false' in up, 'the stretched view keeps the edit flag of the last drag')
# mouseDown and mouseMoved measure the distance to the centerline through one
# helper, which finds no point without a centerline.
closest = block(stretched, 'private func _closestCenterlinePoint(toPixVector')
check('relativePositionClosest' in closest and 'guard let centerlinePath = _centerlinePath else { return nil }' in closest,
      'the stretched view measures the distance to a missing centerline from a zero vector')
nodes_shown = block(stretched, 'private func _updateDrawAllNodes(forPixVector')
check('self._closestCenterlinePoint(toPixVector:' in nodes_shown,
      'the stretched view shows its nodes without measuring the distance to the centerline')
for name, signature, helper in [('mouseDown', 'override dynamic func mouseDown(with event: NSEvent)', 'self._closestCenterlinePoint(toPixVector:'),
                                ('mouseMoved', 'override dynamic func mouseMoved(with theEvent: NSEvent)', 'self._updateDrawAllNodes(forPixVector:')]:
    body = block(stretched, signature)
    check('relativePositionClosest' not in body and helper in body,
          'the stretched view\'s %s measures the distance to the centerline without the helper that knows it can be missing' % name)
# A node drag places the node from the picture shown at the mouse down only
# (the arithmetic is tested by StretchedReformatGeometryTests of IsiXGeometry).
check('_nodeDragPicture = _isDraggingNode && _draggedNode >= 0 ? _shownPicture : nil' in down,
      'the stretched view does not keep, at the mouse down, the picture a node drag reads its positions from')
node_drag = block(block(stretched, 'override dynamic func mouseDragged(with event: NSEvent)'), 'if _isDraggingNode {')
check('_nodeDragPicture?.point(atColumn:' in node_drag and 'bezierPath' not in node_drag and 'N3VectorZero' not in node_drag,
      'the stretched view moves a dragged node from the path the drag has changed, or to the origin')
check('_nodeDragPicture = nil' in up and '_nodeDragPicture = nil' in block(stretched, 'override dynamic func keyDown(with theEvent: NSEvent)'),
      'the stretched view keeps the picture of a node drag after the mouse up or the node\'s deletion')
check('_nodeDragPicture.map { N3Vector($0.midHeightPoint) }' in block(stretched, 'private func _sendNewRequest()'),
      'the pictures made during a node drag do not keep the mid-height of the picture the drag reads its rows from')
check('_isDraggingNode ||' in nodes_shown, 'the stretched view hides its nodes while one is dragged off the centerline shown')
export_lines = stretched[stretched.find('if exportTransverseSliceInterval > 0 {'):]
export_lines = block(export_lines, 'if exportTransverseSliceInterval > 0 {')
check(re.search(r'defer\s*\{\s*free\(vectors\)\s*free\(tangents\)\s*\}', export_lines) is not None,
      'the stretched view leaks the vectors and tangents of the transverse export lines')

# The lines of the planes and of the sections, on synthetic paths.
LINES = r'''
import AppKit
import IsiXGeometry

/// Every path a Create function handed over, and how many.
struct Weak { weak var core: BezierCore? }
var created: [Weak] = [], creations = 0
func tracked(_ handle: OpaquePointer?) -> OpaquePointer? {
    creations += 1
    created.append(Weak(core: Unmanaged<BezierCore>.fromOpaque(UnsafeRawPointer(handle!)).takeUnretainedValue()))
    return handle
}

final class Pix { var pwidth = 100, pheight = 100, pixelSpacingX = 1.0 }
final class Transverse {
    var curDCM: Pix? = Pix(), zoom: Float = 5
    func pixelsPerMm() -> Float { zoom }
}
final class Controller { var middleTransverseView: Transverse? = Transverse() }
final class CPRCurvedPath: NSObject, NSCopying {
    var bezierPath: N3MutableBezierPath?
    var transverseSectionPosition: CGFloat = 0.5, leftTransverseSectionPosition: CGFloat = 0.4, rightTransverseSectionPosition: CGFloat = 0.6
    init(_ points: [N3Vector]) {
        let path = N3MutableBezierPath()
        for (i, point) in points.enumerated() { if i == 0 { path.move(to: point) } else { path.line(to: point) } }
        bezierPath = path
    }
    func copy(with zone: NSZone? = nil) -> Any {
        let copy = CPRCurvedPath([])
        copy.bezierPath = bezierPath?.mutableCopy() as? N3MutableBezierPath
        copy.transverseSectionPosition = transverseSectionPosition
        return copy
    }
    func hasSameTransverseSections(as other: CPRCurvedPath) -> Bool {
        transverseSectionPosition == other.transverseSectionPosition && bezierPath!.isEqual(to: other.bezierPath!)
    }
}

@@RUN@@

final class View: NSObject {
    var curDCM: Pix? = Pix(), pixelSpacingY = 1.0
    var cprController: Controller? = Controller()
    var _curvedPath: CPRCurvedPath?
    var _projectionNormal = N3VectorMake(0, 1, 0), _midHeightPoint = N3VectorZero
    var _transverseVerticalLines: NSMutableDictionary? = NSMutableDictionary(), _transversePlaneRuns: NSMutableDictionary? = NSMutableDictionary()
@@STORED@@
    init(_ path: CPRCurvedPath) { _curvedPath = path }
    func draw() {
@@DRAW@@
    }
@@METHODS@@

    // MARK: The checks

    func planeRuns(_ plane: N3Plane) -> (runs: [_CPRStretchedViewPlaneRun], vertical: [Int]) {
        var lines: NSArray?
        let runs = _runs(forPlane: plane, verticalLineIndexes: &lines)
        return (runs as! [_CPRStretchedViewPlaneRun], lines as? [Int] ?? [])
    }
    func section(_ position: CGFloat, length: CGFloat) -> (run: _CPRStretchedViewPlaneRun?, vertical: UInt) {
        var index: UInt = 0
        let run = _limitedRun(forRelativePosition: position, verticalLineIndex: &index, lengthFromCenterline: length)
        return (run, index)
    }
}

/// Whether the columns of a run but `ends` at each end lie where `line` puts them.
func lies(_ run: _CPRStretchedViewPlaneRun, ends: Int, on line: (Double) -> Double) -> Bool {
    let distances = run.distances as! [Double]
    guard distances.count == run.range.length, distances.count > 2 * ends else { return false }
    return (ends..<distances.count - ends).allSatisfy { abs(distances[$0] - line(Double(run.range.location + $0))) < 1e-6 }
}

@main struct Main {
    static func main() {
        func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what) } }

        // A path that climbs 1 mm every 2 in the picture's plane, 100 columns of 1 mm.
        let climbing = View(CPRCurvedPath([N3VectorMake(0, 0, 0), N3VectorMake(100, 50, 0)]))
        // One that runs level: its sections are vertical in the picture.
        let level = View(CPRCurvedPath([N3VectorMake(0, 0, 0), N3VectorMake(100, 0, 0)]))
        autoreleasepool {
            for _ in 0..<20 {
                // Its middle section is the plane across it at (50, 25).
                let section = climbing.section(0.5, length: 60)
                check(section.run.map { lies($0, ends: 1) { 25 - 2 * ($0 - 50) } && $0.range.contains(50) } ?? false,
                      "the line of a section of a climbing path is not where the section crosses the picture")
                let vertical = level.section(0.5, length: 60)
                check(vertical.run == nil && abs(Int(vertical.vertical) - 50) <= 1, "the section of a level path is not a vertical line at its column")
                // A plane at 45°, which leaves the picture's 100 rows at both ends.
                let runs = climbing.planeRuns(N3PlaneMake(N3VectorMake(50, 0, 0), N3VectorNormalize(N3VectorMake(1, 1, 0)))).runs
                check(runs.count == 1 && lies(runs[0], ends: 1) { 50 - $0 }, "the line of a plane is not where the plane crosses the picture")
                let across = climbing.planeRuns(N3PlaneMake(N3VectorMake(30.5, 0, 0), N3VectorMake(1, 0, 0)))
                check(across.runs.isEmpty && across.vertical == [31], "the line of an upright plane is not vertical at its column")
            }
        }
        // Before the first picture there are no columns, and no line.
        level.curDCM?.pwidth = 0
        autoreleasepool { check(level.section(0.5, length: 60).run?.range.length == 0, "a view without a picture has the line of a section") }
        level.curDCM?.pwidth = 100
        let live = created.filter { $0.core != nil }.count
        check(live == 0, "\(live) of the \(creations) Bezier paths made for the lines of the stretched view are never freed")

        for (name, view) in [("climbing", climbing), ("level", level)] {
            func computed(_ what: () -> Void = {}) -> Int {
                what()
                creations = 0
                autoreleasepool { view.draw() }
                return creations
            }
            func entries() -> Int { view._transverseVerticalLines!.count + view._transversePlaneRuns!.count }
            check(computed() == 6 && entries() == 3, "the first draw of a \(name) path does not make the lines of its three sections")
            check(computed() == 0, "the sections' lines of a \(name) path are computed again at a draw where nothing changed")
            // The view that edits the path changes it in place, and shows the edit before any new picture.
            check(computed { view._curvedPath!.transverseSectionPosition = 0.55 } == 6 && entries() == 3, "a section moved along a \(name) path keeps its former line")
            check(computed { view._curvedPath!.bezierPath!.line(to: N3VectorMake(120, 60, 0)) } == 6 && entries() == 3, "the sections of an edited \(name) path keep their former lines")
            check(computed { view.cprController!.middleTransverseView!.zoom = 2 } == 6 && entries() == 3, "the sections' lines of a \(name) path keep their length when the transverse view is zoomed")
            check(computed() == 0, "the sections' lines of a \(name) path are computed again after an edit already shown")
        }
        print("done")
    }
}
'''
source_text = read('Horos/Sources/CPRStretchedView.swift')
drawn = source_text[source_text.find('} else if _displayTransverseLines {'):]
drawn = drawn[drawn.index('{') + 1:drawn.index('roiColor4d(')]
signatures = ('private func _limitedRun(forRelativePosition', 'private func _runs(forPlane plane: N3Plane',
              'private func _buildTransverseVerticalLinesAndPlaneRuns()', 'private func _clearTransversePlanes()')
if shutil.which('xcrun') is None:
    print('skipped the lines of the stretched view: needs xcrun (swiftc)', file=sys.stderr)
else:
    methods = []
    for signature in signatures:
        at = source_text.index(signature)
        methods.append(source_text[at:source_text.index('{', at)] + block(source_text, signature))
    methods = re.sub(r'(N3BezierCoreCreate\w+\(.*\))$', r'tracked(\1)', '\n'.join(methods), flags=re.M)
    check(methods.count('tracked(') == 4, 'the stretched view makes its lines from other Bezier paths; this test needs a new look')
    run_class = source_text[source_text.index('final class _CPRStretchedViewPlaneRun'):]
    run_class = run_class[:run_class.index('\n}\n') + 3]
    stored = '\n'.join(re.findall(r'^    private var _transverseSections\w+: .*$', source_text, re.M))
    program = LINES
    for mark, text in (('@@RUN@@', run_class), ('@@STORED@@', stored), ('@@DRAW@@', drawn), ('@@METHODS@@', methods)):
        program = program.replace(mark, text)
    with tempfile.TemporaryDirectory(prefix='horos-cpr-lines-') as tmp:
        tmp = Path(tmp)
        n3_geometry_harness.build(tmp / 'n3')
        (tmp / 'lines.swift').write_text(program)
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *n3_geometry_harness.TARGET, '-I', str(tmp / 'n3'),
                                '-import-objc-header', str(tmp / 'n3/N3Bridge.h'), '-Xcc', '-I' + str(tmp / 'n3/include'),
                                str(tmp / 'lines.swift'), *n3_geometry_harness.libraries(tmp / 'n3'), *n3_geometry_harness.FRAMEWORKS,
                                '-o', str(tmp / 'lines')], capture_output=True, text=True, timeout=300)
        if built.returncode:
            failures.append('the lines of the stretched view did not compile: ' + built.stderr[-2500:])
        else:
            result = subprocess.run([str(tmp / 'lines')], capture_output=True, text=True, timeout=120)
            found = [line[6:] for line in result.stdout.splitlines() if line.startswith('FAIL: ')]
            failures.extend(dict.fromkeys(found))
            if result.returncode or not result.stdout.endswith('done\n'):
                failures.append('the lines of the stretched view ended with %d: %s' % (result.returncode, result.stderr[-1500:]))

# Only the left button edits the path: what starts an edit is in a branch that asks for it.
def headers_around(text, at):
    """The statements that open the blocks around a position."""
    depth, found = 0, []
    for index in range(at, -1, -1):
        depth += {'}': 1, '{': -1}.get(text[index], 0)
        if depth < 0:
            depth = 0
            found.append(text[max(text.rfind(c, 0, index) for c in '\n{'):index])
    return found


straightened = code(read('Horos/Sources/CPRStraightenedView.swift'))
for name, body, starts in [
        ('stretched', down, {r'_sendWillEditCurvedPath\(\)': 4, '_isDraggingNode = true': 4, '_draggingTransverse = true': 1,
                             '_draggingTransverseSpacing = true': 1, r'insertNode\(': 1}),
        ('straightened', block(straightened, 'override dynamic func mouseDown(with event: NSEvent)'),
         {r'_sendWillEditCurvedPath\(\)': 2, '_clickedNode = true': 1, '_draggingTransverse = true': 1,
          '_draggingTransverseSpacing = true': 1})]:
    check('let edits = event.type == .leftMouseDown' in body, f'the {name} view does not tell the left button from the others')
    for start, count in starts.items():
        places = [match.start() for match in re.finditer(start, body)]
        check(len(places) == count, f'the {name} view starts an edit in {len(places)} places with {start}; the test expects {count}')
        check(all(any('edits && ' in header for header in headers_around(body, at)) for at in places),
              f'the {name} view starts an edit with any button: {start}')
stenosis = block(code(read('Horos/Sources/StenosisTool.swift')), 'private func handle(_ event: NSEvent, _ phase: Phase')
check('[.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type)' in stenosis[:stenosis.find('return false')],
      'the Stenosis tool takes the right and middle buttons')

# The transverse view.
transverse = code(read('Horos/Sources/CPRTransverseView.swift'))
display_info = block(transverse, 'var displayInfo: CPRDisplayInfo!')
check('_displayInfo = displayInfo?.copy() as? CPRDisplayInfo' in display_info,
      'the transverse view retains the display info its header declares copy')
curved_path = block(transverse, 'var curvedPath: CPRCurvedPath!')
check('hasSameTransverseSections(as:' in curved_path and re.search(r'if\s+sameSections\s*==\s*false\s*\{\s*self\._setNeedsNewRequest\(\)', curved_path),
      'the transverse view asks for a new slice for every path, compared by identity with its copy')
generated = block(transverse, 'func generator(_ generator: CPRGenerator?, didGenerateVolume')
check('DCMPix()' not in generated and 'assert(false)' not in generated,
      'the transverse view adds an empty DCMPix for a plane without data')
acquire = generated.find('aquireInlineBuffer(&inlineBuffer)')
release = generated.find('releaseInlineBuffer(&inlineBuffer)')
check(acquire >= 0 and 'guard' in generated[max(0, acquire - 80):acquire] and 'continue' in generated[acquire:release],
      'the transverse view releases an inline buffer it never acquired')

# The arrows of a flipped image, compiled from keyDown.
start = key_down.find('if self.xFlipped {')
end = key_down.find('if c == NSDownArrowFunctionKey || c == NSUpArrowFunctionKey {')
if start < 0 or end < start:
    failures.append('the arrow flip of keyDown was not found')
elif shutil.which('xcrun') is None:
    print('skipped arrow run: needs xcrun (swiftc)', file=sys.stderr)
else:
    flip = key_down[start:end].replace('self.xFlipped', 'xFlipped').replace('self.yFlipped', 'yFlipped')
    driver = '''import AppKit

func arrow(_ key: Int, xFlipped: Bool, yFlipped: Bool) -> Int {
    var c = key
    %s
    return c
}

let left = NSLeftArrowFunctionKey, right = NSRightArrowFunctionKey
let up = NSUpArrowFunctionKey, down = NSDownArrowFunctionKey
let names = [left: "left", right: "right", up: "up", down: "down"]
var wrong: [String] = []
for xFlipped in [false, true] {
    for yFlipped in [false, true] {
        let expected = [left: xFlipped ? right : left, right: xFlipped ? left : right,
                        up: yFlipped ? down : up, down: yFlipped ? up : down]
        for (key, want) in expected {
            let got = arrow(key, xFlipped: xFlipped, yFlipped: yFlipped)
            if got != want {
                wrong.append("\\(names[key]!) with x flipped \\(xFlipped), y flipped \\(yFlipped) moves \\(names[got] ?? "?"), not \\(names[want]!)")
            }
        }
    }
}
print(wrong.sorted().joined(separator: "\\n"))
''' % flip
    with tempfile.TemporaryDirectory(prefix='horos-cpr-arrows-') as tmp:
        tmp = Path(tmp)
        (tmp / 'main.swift').write_text(driver)
        built = subprocess.run(['xcrun', 'swiftc', str(tmp / 'main.swift'), '-o', str(tmp / 'arrows')],
                               capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the arrow flip did not compile: ' + built.stderr[-1500:])
        else:
            result = subprocess.run([str(tmp / 'arrows')], capture_output=True, text=True, check=True)
            for line in result.stdout.split('\n'):
                if line.strip():
                    failures.append('flipped arrows: ' + line)

# The ROIs of a transverse section, over doubles of the view, the image and the ROI.
draw = block(transverse, 'override func drawFrame(_ aRect: NSRect)')
kind = re.search(r'private static let sectionOriginType = .*', transverse)
follow = block(code(read('Horos/Sources/ROI+Brush.swift')), 'final func followPath(from previous: DCMPix?, to next: DCMPix?)')
check(bool(follow), 'a ROI has no way to follow the pictures of a curved path')
for name, text in (('stretched', stretched), ('straightened', straightened)):
    received = block(text, 'public func generator(_ generator: CPRGenerator, didGenerateVolume')
    check(re.search(r'let previousPix = self\.curDCM\b.*self\.setPixels\(.*r\.followPath\(from: previousPix, to: self\.curDCM\)', received, re.S)
          and 'setOriginAndSpacing' not in received,
          f'the {name} view does not keep its ROIs as far from the middle of its new picture')
parts = [(signature, block(transverse, signature)) for signature in (
    'static func fromMiddle(_ pix: DCMPix?) -> NSPoint', 'override func copy(_ sender: Any!)', 'func willPlacePastedROI(_ roi: ROI)')]
clipboard = '\n    '.join([kind.group(0)] + [f'{signature} {body}' for signature, body in parts]) if kind and all(body for _, body in parts) else ''
pasted = block(code(read('Horos/Sources/DCMView+ROIEditing.swift')), 'dynamic func paste(_ sender: Any!)')
if not re.search(r'r\.pix = self\.curDCM\s+\(self as\? PastedROIPlacement\)\?\.willPlacePastedROI\(r\)\s+ViewerROIInterchange\.place\(r, on: self\.curDCM', pasted):
    failures.append('a paste does not ask the view where a ROI goes before placing it')
if not clipboard:
    failures.append('the transverse view does not place a ROI copied from another section')
elif not draw:
    failures.append('the transverse view does not draw its frame')
elif shutil.which('xcrun') is None:
    print('skipped section ROI run: needs xcrun (swiftc)', file=sys.stderr)
else:
    driver = '''import AppKit
import simd

var CLUTBARS: Int32 = 0
let barHide = 0, annotGraphics = 1
enum ToolMode { case tCPolygon, t2DPoint, t3Dpoint }
extension NSNotification.Name { static let OsirixRemoveROI = NSNotification.Name("removeROI") }

final class DCMPix {
    let originX, originY: Double, pixelSpacingX: Double, pixelSpacingY: Double, row: SIMD3<Double>, column: SIMD3<Double>
    var pheight = 0
    /// The picture of a path of 120 mm in a view of this size: its origin is at the top.
    init(view width: Double, _ height: Double) {
        let columns = (width * 1.2).rounded(.down)
        (originX, originY, pixelSpacingX, pixelSpacingY) = (0, 0, 120 / columns, 120 / columns)
        (row, column, pheight) = (SIMD3(1, 0, 0), SIMD3(0, 1, 0), Int(height * 1.2))
    }
    /// The picture of a section, as the view makes it: the origin is half its size before the middle.
    init(width: Double, height: Double, spacing: Double, _ row: SIMD3<Double>, _ column: SIMD3<Double>) {
        (originX, originY, pixelSpacingX, pixelSpacingY) = (-spacing * width / 2, -spacing * height / 2, spacing, spacing)
        self.row = row
        self.column = column
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        guard let pix else { return .zero }
        let origin = SIMD3(pix.originX, pix.originY, 0)
        return NSPoint(x: dot(origin, pix.row), y: dot(origin, pix.column))
    }
}
final class ROI: NSObject {
    var type = ToolMode.tCPolygon, displayCMOrPixels = false, imageOrigin = NSPoint.zero, pix: DCMPix?
    var pixelSpacingX = 0.0, pixelSpacingY = 0.0, points: [NSPoint]
    init(_ points: [NSPoint], on pix: DCMPix) {
        (self.points, self.pix, pixelSpacingX, pixelSpacingY) = (points, pix, pix.pixelSpacingX, pix.pixelSpacingY)
        imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
    }
    func duplicate() -> ROI { let c = ROI(points, on: pix!); c.imageOrigin = imageOrigin; return c }
    let brushGrid = (centres: true, spare: 0)
    func moveImageOrigin(by offset: NSPoint) { imageOrigin.x += offset.x; imageOrigin.y += offset.y }
    func followPath(from previous: DCMPix?, to next: DCMPix?) FOLLOW
    func setOriginAndSpacing(_ sx: Float, _ sy: Float, _ origin: NSPoint, _ notify: Bool = true, _ check: Bool = true) {
        let old = CGSize(width: pixelSpacingX, height: pixelSpacingY), new = CGSize(width: Double(sx), height: Double(sy))
        if old == new && origin == imageOrigin { return }
        let shift = ROIPlanarGeometry.translation(from: imageOrigin, spacing: old, to: origin, newSpacing: new, centres: true)
        points = points.map { NSPoint(x: ($0.x + shift.x) * old.width / new.width, y: ($0.y + shift.y) * old.height / new.height) }
        (pixelSpacingX, pixelSpacingY, imageOrigin) = (new.width, new.height, origin)
    }
}
/// The clipboard of the probe, not the user's.
final class NSPasteboard {
    typealias PasteboardType = AppKit.NSPasteboard.PasteboardType
    static let general = NSPasteboard()
    var types: [PasteboardType]?, lists: [PasteboardType: Any] = [:], rois: [ROI] = []
    func declare(_ new: [PasteboardType]) { (types, lists, rois) = (new, [:], []) }
    func addTypes(_ new: [PasteboardType], owner: Any?) { types! += new }
    func setPropertyList(_ list: Any, forType type: PasteboardType) { if types!.contains(type) { lists[type] = list } }
    func propertyList(forType type: PasteboardType) -> Any? { lists[type] }
}
let roiObjectType = NSPasteboard.PasteboardType("ROIObject")
protocol PastedROIPlacement { func willPlacePastedROI(_ roi: ROI) }
class DCMView {
    var horos_annotationType: Int32 = 2, curRoiList: NSMutableArray?, curDCM: DCMPix?
    func drawFrame(_ rect: NSRect) {}
    /// The ROIs of the view, or its picture when it has none.
    func copy(_ sender: Any!) {
        let rois = (curRoiList ?? []).map { ($0 as! ROI).duplicate() }
        NSPasteboard.general.declare(rois.isEmpty ? [.tiff] : [roiObjectType])
        NSPasteboard.general.rois = rois
    }
    /// What the paste does with each ROI of the clipboard.
    func pasted() -> [ROI] {
        NSPasteboard.general.rois.map { archived in
            let roi = archived.duplicate()
            roi.pix = curDCM
            (self as? PastedROIPlacement)?.willPlacePastedROI(roi)
            roi.setOriginAndSpacing(Float(curDCM!.pixelSpacingX), Float(curDCM!.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: curDCM))
            return roi
        }
    }
}
final class CPRTransverseView: DCMView, PastedROIPlacement {
    override func drawFrame(_ aRect: NSRect) DRAW
    /// A ROI on another section, as far from the middle.
    static func move(_ roi: ROI, from previous: DCMPix?, to section: DCMPix?) {
        if let previous { roi.imageOrigin = fromMiddle(previous) }
        roi.pix = section
        roi.setOriginAndSpacing(Float(section!.pixelSpacingX), Float(section!.pixelSpacingY), fromMiddle(section), false, false)
        roi.imageOrigin = DCMPix.originCorrected(accordingToOrientation: section)
    }
CLIPBOARD
}

var wrong: [String] = []
func far(_ a: [NSPoint], _ b: [NSPoint]) -> Double { zip(a, b).map { hypot($0.x - $1.x, $0.y - $1.y) }.max()! }
let drawn = [NSPoint(x: 60, y: 40), NSPoint(x: 90, y: 40), NSPoint(x: 90, y: 75)]
// A ruler of 3 mm across the vessel, in the middle of the picture: the window made larger, and the Stenosis strip opened and closed.
for sizes in [[(800.0, 400.0), (1400.0, 850.0)], [(800, 600), (800, 394), (800, 600)]] {
    let pictures = sizes.map { DCMPix(view: $0.0, $0.1) }, middle = Double(pictures[0].pheight) / 2, half = 1.5 / pictures[0].pixelSpacingY
    let ruler = ROI([NSPoint(x: 300, y: middle - half), NSPoint(x: 300, y: middle + half)], on: pictures[0])
    for (former, next) in zip(pictures, pictures.dropFirst()) {
        ruler.followPath(from: former, to: next)
        let away = (ruler.points[0].y + ruler.points[1].y) / 2 - Double(next.pheight) / 2
        if abs(away) > 1 { wrong.append("a ruler across the vessel is \\(away * next.pixelSpacingY) mm from it once the view changes shape") }
        if abs((ruler.points[1].y - ruler.points[0].y) * ruler.pixelSpacingY - 3) > 1e-4 { wrong.append("a ruler changes its length with the shape of the view") }
        if ruler.imageOrigin != .zero || ruler.pix !== next { wrong.append("a ruler has not the origin of the picture it is on") }
    }
}
/// The section across a path that runs along `tangent`.
func axes(_ tangent: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
    let t = normalize(tangent), row = normalize(cross(t, SIMD3(0, 0.2, 1)))
    return (row, cross(t, row))
}
let sections = [("A", axes(SIMD3(1, 1, 0.5))), ("B", axes(SIMD3(1, 0.4, 0.8))), ("C", axes(SIMD3(0.3, -1, 1)))]
for (name, (row, column)) in sections {
    let view = CPRTransverseView(), first = DCMPix(width: 200, height: 140, spacing: 0.25, row, column)
    let roi = ROI(drawn, on: first)
    view.curDCM = first
    view.curRoiList = [roi]
    func paste(_ when: String) {
        view.drawFrame(.zero)
        view.copy(nil)
        let copy = view.pasted()[0]
        if far(copy.points, roi.points) > 1e-9 { wrong.append("section \\(name), \\(when): the copy is pasted \\(far(copy.points, roi.points)) pixels away") }
    }
    paste("as drawn")
    if roi.points != drawn { wrong.append("section \\(name): drawing moves the ROI") }
    // The section turns along the path, then gets more and smaller pixels, and back.
    let (row2, column2) = axes(SIMD3(-0.4, 1, 0.2))
    for (when, next) in [("turned", DCMPix(width: 200, height: 140, spacing: 0.25, row2, column2)),
                         ("of other pixels", DCMPix(width: 400, height: 300, spacing: 0.125, row, column)),
                         ("back", first)] {
        CPRTransverseView.move(roi, from: view.curDCM, to: next)
        view.curDCM = next
        paste(when)
    }
    // Copied here and pasted on each section: this one, the others, this one turned, one of other pixels.
    func fromMiddle(_ roi: ROI, on pix: DCMPix) -> [NSPoint] {
        roi.points.map { NSPoint(x: ($0.x - 0.5) * roi.pixelSpacingX + pix.originX, y: ($0.y - 0.5) * roi.pixelSpacingY + pix.originY) }
    }
    view.copy(nil)
    let there = fromMiddle(roi, on: first)
    for (when, target) in sections.map({ ("pasted on " + $0.0, DCMPix(width: 200, height: 140, spacing: 0.25, $0.1.0, $0.1.1)) })
        + [("pasted once turned", DCMPix(width: 200, height: 140, spacing: 0.25, row2, column2)),
           ("pasted on a section of other pixels", DCMPix(width: 402, height: 300, spacing: 0.125, row2, column2))] {
        let other = CPRTransverseView()
        other.curDCM = target
        let copy = other.pasted()[0], away = far(fromMiddle(copy, on: target), there)
        // By the origins projected on two directions, which is what the paste compares, it would miss.
        let byOrigin = roi.duplicate()
        byOrigin.setOriginAndSpacing(Float(target.pixelSpacingX), Float(target.pixelSpacingY), DCMPix.originCorrected(accordingToOrientation: target))
        if target.row != row && far(fromMiddle(byOrigin, on: target), there) < 1 { wrong.append("section \\(name), \\(when): the two sections tell nothing apart") }
        if away > 1e-6 { wrong.append("section \\(name), \\(when): the copy is \\(away) mm away from its place about the middle") }
        if copy.imageOrigin != DCMPix.originCorrected(accordingToOrientation: target) { wrong.append("section \\(name), \\(when): the copy has not the origin of its image") }
    }
    // Copied from an image of the same plane that is not a section, it is placed by its origin, as before.
    let image = DCMView(), wide = DCMPix(width: 240, height: 180, spacing: 0.25, row, column)
    (image.curDCM, image.curRoiList) = (wide, [ROI(drawn, on: wide)])
    image.copy(nil)
    let expected = image.curRoiList![0] as! ROI
    expected.setOriginAndSpacing(0.25, 0.25, DCMPix.originCorrected(accordingToOrientation: first))
    if far(view.pasted()[0].points, expected.points) > 1e-9 { wrong.append("section \\(name): a ROI copied from another image is not placed by its origin") }
    if far(roi.points, drawn) > 1e-6 || roi.pixelSpacingX != 0.25 { wrong.append("section \\(name): the ROI does not come back to its place") }
}
print(wrong.joined(separator: "\\n"))
'''.replace('DRAW', draw).replace('FOLLOW', follow).replace('CLIPBOARD', clipboard)
    with tempfile.TemporaryDirectory(prefix='horos-cpr-section-rois-') as tmp:
        tmp = Path(tmp)
        (tmp / 'main.swift').write_text(driver)
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', str(root / 'Modules/IsiXROI/Sources/ROIPlanarGeometry.swift'),
                                str(tmp / 'main.swift'), '-o', str(tmp / 'rois')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the ROIs of a section did not compile: ' + built.stderr[-2500:])
        else:
            result = subprocess.run([str(tmp / 'rois')], capture_output=True, text=True, check=True)
            failures += [line for line in result.stdout.split('\n') if line.strip()]

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: the CPR plane views ask for the assisted message, notify only a deletion, '
      'move the cross to nodes only, close the edit of a press whose node was deleted or let go, swap flipped arrows once and release their ROI objects; '
      'the stretched view pairs its edits, starts them with the left button only, places a dragged node from the picture shown at the mouse down and frees its export lines and the paths its lines are computed from; '
      'the transverse view copies its display info, compares sections, skips planes without data and pastes the ROIs copied from a section in their place, on another section too')
