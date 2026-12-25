#!/usr/bin/env python3
"""The Curved MPR's Path Assistant, path simplification and 4D times.

CurvedMPRPathAssistant is compiled with CurvedMPRPath.swift and run:
- a segment the assistant could not trace gives the user's node, and a
  failed last segment the user's last node, where the path took the last
  point of an old or empty centerline (the volume's origin);
- the cheapest node to remove is none when every cost is NaN or MAXFLOAT,
  where the first node went;
- the simplification target is counted signed, so a path of fewer than
  3 nodes does not wrap; at 100 % it is the whole path, the nodes there and
  those removed, where it was the centerline of the assistant's last
  segment; and the simplification stops when a step changes nothing, where
  it looped forever.
CPRController.installTracedPath is run over stand-ins of the path and of the
undo queue: the traced path is one undo away from every node the user marked,
with the sections where they were, and a trace that found nothing leaves no
entry. Nothing before the delivery of a trace puts one.
CPRController is read for the rest:
- -addMoviePixList:: stores a time after the last one, within MAX4D, where it
  wrote over the first;
- the former assistant, which traces an air-filled lumen for the Path
  Assistant (IsiXVolumeRendering's VesselPathAssistant), keeps a segment found
  after the distance transform finished, not the centerline of the unfinished
  one;
- removeNode and onSliderMove use the helpers above;
- turning high resolution on or off, which a change of time point does too,
  gives the four views a volume and leaves the angle, the path and the undo
  queue alone;
- the image exports all take the view the user selected, as JPEG did;
- CPR.xib no longer connects shadingsPresetsController, which the controller
  does not have.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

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


DRIVER = r'''
import Foundation

var wrong: [String] = []
func expect(_ ok: Bool, _ message: String) {
    if !ok { wrong.append(message) }
}

// Nodes and centerline points as numbers: the user's nodes are 0, 100, 200;
// the assistant's points between them are 0...4 and 100...104.
let user = [0, 100, 200]
let traced = [0, 1, 2, 3, 4]
let traced2 = [100, 101, 102, 103, 104]

var path = CurvedMPRPathAssistant.assembledPath(segments: [traced, traced2], userNodes: user)
expect(path == [0, 1, 2, 3, 100, 101, 102, 103, 104], "two traced segments give \(path)")

path = CurvedMPRPathAssistant.assembledPath(segments: [traced, nil], userNodes: user)
expect(path == [0, 1, 2, 3, 100, 200], "a failed last segment keeps the user's nodes, got \(path)")

path = CurvedMPRPathAssistant.assembledPath(segments: [nil, traced2], userNodes: user)
expect(path == [0, 100, 101, 102, 103, 104], "a failed first segment keeps the user's first node, got \(path)")

path = CurvedMPRPathAssistant.assembledPath(segments: [[], []], userNodes: user)
expect(path == [0, 100, 200], "empty centerlines keep the user's nodes, got \(path)")

path = CurvedMPRPathAssistant.assembledPath(segments: [[7]], userNodes: [0, 100])
expect(path == [7], "a one-point centerline gives its point once, got \(path)")

let maxFloat = Float.greatestFiniteMagnitude
expect(CurvedMPRPathAssistant.cheapestRemovableNode(costs: [maxFloat, 4, 2, 2, maxFloat]) == 2,
       "the first cheapest interior node is removed")
expect(CurvedMPRPathAssistant.cheapestRemovableNode(costs: [maxFloat, .nan, .nan, maxFloat]) == nil,
       "NaN costs remove no node, not the first")
expect(CurvedMPRPathAssistant.cheapestRemovableNode(costs: []) == nil, "no cost, no node")

expect(CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 23, removedNodeCount: 0, sliderPercent: 100) == 23, "100 % keeps every node")
expect(CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 23, removedNodeCount: 0, sliderPercent: 0) == 3, "0 % keeps 3 nodes")
expect(CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 23, removedNodeCount: 0, sliderPercent: 50) == 13, "50 % keeps half")
let short = CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 1, removedNodeCount: 0, sliderPercent: 100)
expect(short == 1, "a one-node path asks for 1 node, not a wrapped count: \(short)")
// A path of 41 nodes the slider took down to 10: 100 % asks for the 41, not
// for the 21 points of the centerline of the assistant's last segment.
let whole = CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 10, removedNodeCount: 31, sliderPercent: 100)
expect(whole == 41, "100 % after 31 removals asks for \(whole) nodes, not the 41 of the whole path")
let half = CurvedMPRPathAssistant.simplificationTarget(pathNodeCount: 10, removedNodeCount: 31, sliderPercent: 50)
expect(half == 22, "50 % of a path of 41 nodes asks for \(half) nodes, not 22")

// A path of 6 nodes, of which 2 can go, with 1 removal to undo.
var nodes = 6, removable = 2, undoable = 1, steps = 0
func remove() { steps += 1; if removable > 0 { removable -= 1; undoable += 1; nodes -= 1 } }
func restore() { steps += 1; if undoable > 0 { undoable -= 1; removable += 1; nodes += 1 } }
CurvedMPRPathAssistant.simplify(toward: 5, nodeCount: { nodes }, removeNode: remove, restoreNode: restore)
expect(nodes == 5, "the path is simplified to the target, \(nodes) nodes")
steps = 0
CurvedMPRPathAssistant.simplify(toward: 3, nodeCount: { nodes }, removeNode: remove, restoreNode: restore)
expect(nodes == 4 && steps == 2, "no removable node stops the removal: \(nodes) nodes after \(steps) steps")
steps = 0
CurvedMPRPathAssistant.simplify(toward: Int(Int32.max), nodeCount: { nodes }, removeNode: remove, restoreNode: restore)
expect(nodes == 7 && steps == 4, "no removal left to undo stops the restoring: \(nodes) nodes after \(steps) steps")

print(wrong.joined(separator: "\n"))
'''

helpers = read('Horos/Sources/CurvedMPRPath.swift')
if 'enum CurvedMPRPathAssistant' not in helpers:
    failures.append('CurvedMPRPath.swift has no CurvedMPRPathAssistant')
elif shutil.which('xcrun') is None:
    print('skipped the helper run: needs xcrun (swiftc)', file=sys.stderr)
else:
    with tempfile.TemporaryDirectory(prefix='horos-cpr-assistant-') as tmp:
        tmp = Path(tmp)
        (tmp / 'CurvedMPRPath.swift').write_text(helpers)
        (tmp / 'main.swift').write_text(DRIVER)
        built = subprocess.run(['xcrun', 'swiftc', str(tmp / 'CurvedMPRPath.swift'), str(tmp / 'main.swift'),
                                '-o', str(tmp / 'assistant')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the helpers did not compile: ' + built.stderr[-1500:])
        else:
            result = subprocess.run([str(tmp / 'assistant')], capture_output=True, text=True, timeout=60)
            if result.returncode != 0:
                failures.append('the helper run failed: ' + (result.stderr or result.stdout)[-800:])
            for line in result.stdout.split('\n'):
                if line.strip():
                    failures.append(line)

controller = code(read('Horos/Sources/CPRController.swift'))
check(bool(controller), 'no CPRController.swift')

movie = block(controller, 'func addMoviePixList(')
store = movie.find('pixListStorage[Int(_maxMovieIndex)].object = pix')
increment = movie.find('self.maxMovieIndex += 1')
check(0 <= increment < store, '-addMoviePixList:: stores the time before counting it, over the first one')
guard = movie.find('FourDSeriesGuard.canStoreTime(at: next, capacity: Int(MAX4D))')
check(0 <= guard < increment and 'return' in movie[guard:increment],
      '-addMoviePixList:: stores a time past MAX4D')

INSTALL = r'''
import Foundation

struct N3Vector: Equatable { var x = 0.0 }
final class CPRCurvedPath {
    var nodes: [N3Vector] = [], transverseSectionPosition: CGFloat = 0.5, transverseSectionSpacing: CGFloat = 2
    func addPatientNodes(_ added: [N3Vector]) { nodes += added }
}
final class CPRController {
    var _curvedPath: CPRCurvedPath?, undone: [[N3Vector]?] = []
    var curvedPath: CPRCurvedPath? { get { _curvedPath } set { _curvedPath = newValue } }
    static func sameNodes(_ nodes: [N3Vector]?, _ otherNodes: [N3Vector]?) -> Bool { nodes == otherNodes }
    func add(toUndoQueue string: String) { precondition(string == "curvedPath"); undone.append(_curvedPath?.nodes) }
    func run(_ nodes: [N3Vector]) { installTracedPath(nodes) }
    private func installTracedPath(_ nodes: [N3Vector]) BODY
}
let marked = (0..<5).map { N3Vector(x: Double($0) * 10) }, traced = (0..<41).map { N3Vector(x: Double($0)) }
let window = CPRController(), path = CPRCurvedPath()
(path.nodes, path.transverseSectionPosition, path.transverseSectionSpacing) = (marked, 0.3, 7)
window._curvedPath = path
window.run(marked)
precondition(window.undone.isEmpty && window._curvedPath?.nodes == marked, "a trace that found nothing leaves an entry to undo")
window.run(traced)
precondition(window.undone == [marked], "undoing the traced path brings back \(window.undone)")
precondition(window._curvedPath?.nodes == traced, "the traced path is not shown")
precondition(window._curvedPath?.transverseSectionPosition == 0.3 && window._curvedPath?.transverseSectionSpacing == 7, "the sections moved")
'''
assisted = block(controller, 'func assistedCurvedPath(')
install = block(controller, 'func installTracedPath(')
completion = assisted[assisted.find('{ [weak self] outcome in'):]
check(install and 'self.installTracedPath(CurvedMPRPathAssistant.assembledPath(' in completion and 'self.curvedPath = ' not in assisted
      and 'UndoQueue' not in assisted, 'the path traced replaces the nodes marked with nothing to undo, or a trace not delivered leaves an entry')
if install and shutil.which('xcrun'):
    with tempfile.TemporaryDirectory(prefix='horos-cpr-traced-path-') as tmp:
        (Path(tmp) / 'main.swift').write_text(INSTALL.replace('BODY', install))
        ran = subprocess.run(['xcrun', 'swiftc', str(Path(tmp) / 'main.swift'), '-o', str(Path(tmp) / 'install')], capture_output=True, text=True)
        if ran.returncode == 0:
            ran = subprocess.run([str(Path(tmp) / 'install')], capture_output=True, text=True, timeout=60)
        check(ran.returncode == 0, 'installing the traced path: ' + ran.stderr[-1200:])

phase = block(controller, 'func setCurMovieIndexValue(')
swap = block(controller, 'func selectReformationVolume(')
shown = block(controller, 'func reformVolumeShown(')
check(0 <= phase.find('_curMovieIndex = m') < phase.find('reformVolumeShown()')
      and 'pixListStorage[Int(_curMovieIndex)].object' in shown and 'volumeDataStorage[Int(_curMovieIndex)].object' in shown
      and 'selectReformationVolume(CPRVolumeData(' in shown
      and '(HR_PixList, HR_FileList, HR_Data) = (nil, nil, nil)' in shown and 'highResolutionMode = false' in shown,
      'switching time points keeps the initial or upsampled phase')
check(all(name + '?.volumeData = volume' in swap for name in
          ('cprView', 'topTransverseView', 'middleTransverseView', 'bottomTransverseView'))
      and 'stenosisTool?.volumeDidChange()' in swap and 'vesselTrace.cancel()' in swap,
      'a new source volume must replace the one used for the curve, sections, trace and measurement')
for view in ('CPRStraightenedView', 'CPRStretchedView', 'CPRTransverseView'):
    setter = block(code(read('Horos/Sources/' + view + '.swift')), 'var volumeData: CPRVolumeData!')
    check('lastRequest = nil' in setter, view + ' reuses a plane of the previous phase')

# Each switch between native and high resolution hands the four views a volume, which is all their new images need: 0.1° added
# to the angle to force them turned the curve at every click, left an entry to undo and emptied the redo queue.
resolution = block(controller, 'func setHighResolutionModeValue(')
check(resolution.count('selectReformationVolume(CPRVolumeData(') == 2, 'high resolution turned on or off does not give the views its volume')
check(re.search(r'straightenedCPRAngle|curvedPath\b|UndoQueue', resolution + swap + shown) is None,
      'turning high resolution on or off changes the angle of the curve, its path or the undo queue')

check('volumeDataStorage[Int(_curMovieIndex)].object' in assisted, 'the assistant traces a different time point')
former = block(code(read('Modules/IsiXVolumeRendering/Sources/VesselPathAssistant.swift')), 'static func formerSegment(')
retries = block(former, 'while code == FlyPathAssistant.distanceTransformNotFinished')
kept = former.find('.formerAssistant(nodes:')
check(assisted != '' and 'centerline(from: a, to: b)' in retries and '.formerAssistant(' not in retries
      and kept > former.find(retries),
      'the assistant adds the centerline of an unfinished distance transform')
check('CurvedMPRPathAssistant.assembledPath(' in assisted,
      'the assistant appends the last point of an old or empty centerline')
check('centerline?.lastObject' not in assisted, 'the assistant still reads the last centerline point blindly')

# -removeNode's steps, without the views, are removeCheapestNode().
remove = block(controller, 'func removeCheapestNode()') or block(controller, 'func removeNode()')
check('CurvedMPRPathAssistant.cheapestRemovableNode(' in remove and 'guard let' in remove,
      'removeNode removes the first node when no cost is below MAXFLOAT')
slider = block(controller, 'func onSliderMove(')
check('CurvedMPRPathAssistant.simplificationTarget(' in slider and 'CurvedMPRPathAssistant.simplify(' in slider
      and '&- 3' not in slider and 'while' not in slider,
      'onSliderMove wraps the target or loops without end')

for name, signature in [('e-mail', 'func sendMail('), ('JPEG', 'func exportJPEG('),
                        ('Photos', 'func export2iPhoto('), ('TIFF', 'func exportTIFF(')]:
    body = block(controller, signature)
    check('selectedViewOnlyMPRView(false)' in body and 'selectedView()' not in body,
          'the %s export does not take the view the user selected' % name)

for xib in ['Horos/Resources/en.lproj/CPR.xib']:
    text = read(xib)
    check(bool(text) and 'shadingsPresetsController' not in text,
          '%s connects shadingsPresetsController, which CPRController does not have' % xib)
check(re.search(r'\bvar\s+shadingsPresetsController\b', controller) is None,
      'CPRController has a shadingsPresetsController; the xib connection may stay')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: the Path Assistant keeps the user\'s nodes for failed segments, simplification stops, '
      '4D times are stored after the first, and the exports take the selected view')
