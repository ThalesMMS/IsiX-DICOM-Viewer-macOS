#!/usr/bin/env python3
"""The 3D MPR and the curved MPR open on the time the 2D viewer shows, not on the first.

They hold every time of a 4D series and opened on the first one, whatever the
2D viewer showed, with nothing in the window to tell. The launcher now gives
them the time once they have all of them, before the window is shown, so that
the opening draws the planes of that time.

The setter of the time of each controller is compiled with xcrun swiftc on
stand-ins of the views, of the hidden 3D view and of the 2D viewers: before the
window is shown it takes the control, the hidden view, the cameras, the fused
viewer and, in the curved MPR, the volume of the curve and the default window
of the planes to the time, and neither
draws nor moves the 2D viewer; an open window goes on doing both. The rest is
read from the sources: what the launcher gives, and the control of the time on
the bar of the 3D MPR and in the palette of the curved one.

    python3 tests/test-four-d-mpr-cpr-time.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the compiler
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], text=True)
    return (ROOT / path).read_text(encoding='utf-8')


def body(text, signature):
    """The braces, and what is between them, after `signature`."""
    at = text.find(signature)
    if at < 0:
        failures.append(f'{signature} is not in the sources')
        return '{}'
    depth = 0
    for index in range(text.index('{', at + len(signature)), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[text.index('{', at + len(signature)):index + 1]
    raise ValueError(signature)


PROBE = r'''
import AppKit

final class DCMPix { var annotationsDBFields: NSDictionary?, windowOf: DCMPix?, unitOf: DCMPix?; func takeAnnotations(from other: DCMPix?, placed: Bool) {}; func takeValueUnit(from other: DCMPix?) { unitOf = other } }
/// The default window of a plane's picture, whose values tests/test-mpr-window-level-cameras.py checks: here, the image it is of.
enum ReconstructionWindowLevel { static func giveDefaultWindow(of first: DCMPix?, to picture: DCMPix?) { picture?.windowOf = first } }
final class ROI: NSObject { func recompute() {} }
enum FourDSeriesGuard { static func wrappedIndex(_ index: Int, count: Int) -> Int { ((index % count) + count) % count } }
enum ROITemporalStatistics { static func cachedValuesRemainValid(previousTimeIndex: Int, currentTimeIndex: Int, geometryUnchanged: Bool) -> Bool { false } }
final class Camera { var movieIndexIn4D = 0 }
final class HiddenView { func prepareFullDepthCapture() {}; func restoreFullDepthCapture() {} }
final class Hidden { var time = 0; func setMovieFrame(_ l: Int) { time = l } }
final class Viewer { var told: [Int16] = []; func setMovieIndex(_ i: Int16) { told.append(i) } }
final class Plane { let pix: DCMPix? = DCMPix(), camera: Camera? = Camera(), vrView: HiddenView? = HiddenView(), curRoiList: NSMutableArray? = []; var moved = 0
    func mouseMoved(with event: NSEvent?) { moved += 1 } }
struct Slot { var object: NSArray? }

class Base {
    let mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    typealias MPRDCMView = Plane
    var _curMovieIndex: Int32 = 0, _maxMovieIndex: Int32, _clippingRangeMode = 1, isInitializing = true
    let pixListStorage: [Slot], volumeDataStorage: [Slot]
    let hiddenVRController: Hidden? = Hidden(), viewer2D: Viewer? = Viewer(), fusedViewer2D: Viewer? = Viewer(), toolsMatrix: Any? = nil
    var drawn = 0, reformed: [Int32] = []
    init(_ count: Int) {
        _maxMovieIndex = Int32(count - 1)
        pixListStorage = (0..<count).map { _ in Slot(object: [DCMPix()]) }
        volumeDataStorage = pixListStorage
    }
    func updateViewsAccordingToFrame(_ sender: Any?) { drawn += 1 }
    func setTool(_ sender: Any?) {}
    func reformVolumeShown() { reformed.append(_curMovieIndex) }
    func give(_ m: Int32) {}
}
final class MPR: Base { override func give(_ m: Int32) { set(m) }
    func set(_ m: Int32) @@MPR@@ }
final class CPR: Base { override func give(_ m: Int32) { set(m) }
    func set(_ m: Int32) @@CPR@@ }

func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL:", message) } }
for (name, make) in [("3D MPR", { MPR($0) }), ("curved MPR", { CPR($0) })] as [(String, (Int) -> Base)] {
    for count in [2, 5] {
        for time in 1..<count {
            let window = make(count), which = "\(name), time \(time) of \(count)"
            window.give(Int32(time))
            let planes = [window.mprView1!, window.mprView2!, window.mprView3!]
            check(window._curMovieIndex == Int32(time), "\(which): the control says \(window._curMovieIndex)")
            check(window.hiddenVRController!.time == time, "\(which): the planes would be cut from time \(window.hiddenVRController!.time)")
            check(planes.allSatisfy { $0.camera!.movieIndexIn4D == time }, "\(which): a camera would take the view to another time")
            check(window.fusedViewer2D!.told == [Int16(time)], "\(which): the fused series is told \(window.fusedViewer2D!.told)")
            check(name == "3D MPR" || window.reformed == [Int32(time)], "\(which): the curve samples another volume")
            check(name == "3D MPR" || planes.allSatisfy { $0.pix!.windowOf === window.pixListStorage[time].object!.firstObject as? DCMPix },
                  "\(which): the hot key of the default window would give that of another time")
            check(name != "3D MPR" || planes.allSatisfy { $0.pix!.unitOf === window.pixListStorage[time].object!.firstObject as? DCMPix },
                  "\(which): the measurements would be in the unit of another time")
            check(window.drawn == 0 && planes.allSatisfy { $0.moved == 0 }, "\(which): planes are drawn before the opening made them")
            check(window.viewer2D!.told.isEmpty, "\(which): the 2D viewer is told \(window.viewer2D!.told)")
            window.isInitializing = false
            window.give(0)
            check(window._curMovieIndex == 0 && window.hiddenVRController!.time == 0 && window.drawn == 1 && window.viewer2D!.told == [0],
                  "\(which): the open window no longer changes its time")
        }
    }
}
print("done")
'''

mpr, cpr, launcher = read('MPRController'), read('CPRController'), read('ThreeDViewerLauncher')
setter = 'private func setCurMovieIndexValue(_ m: Int32)'
with tempfile.TemporaryDirectory(prefix='four-d-mpr-cpr-') as folder:
    source, binary = Path(folder) / 'main.swift', Path(folder) / 'probe'
    source.write_text(PROBE.replace('@@MPR@@', body(mpr, setter)).replace('@@CPR@@', body(cpr, setter)), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source), '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        failures.append('the probe does not compile:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
        failures += [line[6:] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
        check(ran.stdout.endswith('done\n'), f'the probe ended with {ran.returncode}: {ran.stderr[-1000:]}')

for name, signature in (('3D MPR', 'func obliqueMPRWindow() -> MPRController?'), ('curved MPR', 'func curvedMPRWindow() -> CPRController?')):
    opening = body(launcher, signature)
    given = opening.find('if time > 0 { made?.curMovieIndex = Int32(time) }')
    check('FourDSeriesGuard.alignedTimeIndex(requested: Int(viewer.horos_curMovieIndex), count: movies)' in opening
          and 0 <= opening.find('made?.addMoviePixList(') < given < opening.rfind('return made'),
          f'{name}: the launcher does not give the time shown once every time is added')
    for text in (mpr, cpr):
        check(text.count('self.isInitializing = true') == 1, f'{name}: the opening is told by isInitializing')

bar = body(mpr, 'public dynamic func toolbarDefaultItemIdentifiers(')
check('NSToolbarItem.Identifier("tbMovie")' in bar, 'the 4D Player is not on the default bar of the 3D MPR')
setup = body(mpr, 'public dynamic func setupToolbar()')
check('ViewAngleControl.reveal(item: "tbMovie", in: toolbar' in setup and 'ReconstructionPreferences.mprToolbarMovieInserted' in setup,
      'a bar saved before does not get the 4D Player')
check('item?.isHidden = !getMovieDataAvailable()' in body(mpr, 'private func showPlayerItem(')
      and 'if willBeInserted { showPlayerItem(toolbarItem) }' in mpr and 'showPlayerItem(' in body(mpr, 'public dynamic func addMoviePixList('),
      'the 4D Player is not shown for a series of several times only')
check('"tbMovie"' in body(cpr, 'public dynamic func toolbarAllowedItemIdentifiers(') and 'case "tbMovie":\n            viewItem("4D Player", tbMovie)' in cpr,
      'the palette of the curved MPR has no 4D Player')

if failures:
    print('\n'.join('FAIL: ' + failure for failure in failures))
    sys.exit(1)
print('PASS: the 3D MPR and the curved MPR open on the time the 2D viewer shows')
