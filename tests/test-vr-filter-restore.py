#!/usr/bin/env python3
"""A convolution filter applied in the 3D window does not stay in the 2D series.

The 3D window renders the float buffer of its 2D viewer, and a filter is
written into that buffer. VRFilterRestore.swift is compiled as it is and
driven as VRController drives it:
- copy: two volumes (two movie frames of a 4D series) are copied, overwritten
  as a filter would, and written back byte for byte; a volume whose size
  changed since, or one past those copied, is left alone.
- close: no copy or a closing 2D viewer does nothing; only filters restore;
  a cut after the first filter asks; a cut before it (no copy yet) is not
  recorded.
- wiring: VRController keeps the copy before the 2D buffer is filtered (menu
  and presets), records cuts only from callers other than a filter, settles
  the filters when its window closes, never when the 2D viewer closes, and
  a post-processed series reverts from the copy.
- edits made elsewhere: the methods of VRController that tell of its volume
  and hear of it, compiled as they are, with stand-ins of the 2D viewer and of
  the alert. An edit in the 2D viewer after the filter makes the close ask,
  and Keep leaves it; what the window does itself (the filter the 2D viewer
  applies for it, an undo) does not. The undo copy, of the volume before that
  edit, goes with it, and stays after what the window does itself. Slices converted to SUV after the filter
  come back in SUV, each by its own factor, without a question.

VRController is Swift, one file per responsibility (VRController+*.swift).
`<git revision>` as an optional argument reads its files from that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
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

if revision:
    names = subprocess.check_output(['git', '-C', str(root), 'ls-tree', '--name-only', revision, 'Horos/Sources/']).decode().split()
    controller = ''.join(subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{name}']).decode('utf-8')
                         for name in sorted(names) if re.fullmatch(r'Horos/Sources/VRController(\+\w+)?\.swift', name))
else:
    controller = ''.join(path.read_text() for path in sorted((root / 'Horos/Sources').glob('VRController*.swift')))


def method(signature):
    match = re.search(re.escape(signature) + r'.*?\n    }\n', controller, re.S)
    return match.group(0) if match else ''


def compiled(signature):
    body = method(signature)
    if not body:
        failures.append(f'VRController has no {signature.strip()}')
    return re.sub(r'^    @objc\([^)]*\)\n', '', body)


failures = []
# The menu and the presets filter through -horosApplyFilter(named:), which
# goes to the 2D viewer's "apply on source" (the volume, while it shows it),
# or, when the filter is older, through the 2D viewer directly.
filter_call = 'horosApplyFilter(named:' if 'func horosApplyFilter(named name: String)' in controller else 'applyConvolutionOnSource'
apply = method('    public final func applyConvolution(_ sender: Any!) {')
if not apply or apply.find('horosKeepVolumeBeforeFilter()') < 0 or apply.find('horosKeepVolumeBeforeFilter()') > apply.find(filter_call):
    failures.append('applyConvolution: must keep the copy before it filters the 2D buffer')
if 'sender' in apply[apply.find(filter_call):]:
    failures.append('applyConvolution: must read the title before filtering rebuilds the menu that holds its item')
if 'horosApplyingFilter = true' not in apply:
    failures.append('applyConvolution: must not count its own -prepareUndo as a cut')
preset = re.search(r'let filters = preset\.object\(forKey: "convolutionFilters"\) as\? NSArray.*?' + re.escape(filter_call), controller, re.S)
if not preset or 'horosKeepVolumeBeforeFilter()' not in preset.group(0):
    failures.append('a preset with filters must keep the copy before it filters the 2D buffer')
undo = method('    public final func prepareUndo() {')
if 'noteCut()' not in undo or 'if !horosApplyingFilter' not in undo:
    failures.append('-prepareUndo must record a cut, except for a filter')
# A preset's filters take the undo copy as a filter of the menu does, and not as a cut: a Cmd-Z after the
# preset put back an older copy.
if not preset or not re.search(r'horosApplyingFilter = true\s*prepareUndo\(\)\s*horosApplyingFilter = false\s*for case let filter as String in filters',
                               preset.group(0)):
    failures.append('a preset with filters must take the undo copy before it filters, without counting it as a cut')
# -undo: puts the note of a cut after the first filter back as it was when the copy was taken: the cut it
# took back is not one the window asks about when it closes.
taken = undo.find('horosCutAfterFilterBeforeUndoCopy = horosFilterRestore?.cutAfterFilter ?? false')
if taken < 0 or taken > undo.find('noteCut()'):
    failures.append('-prepareUndo must keep the note of a cut after the filter as it is before the cut it copies for')
undone = method('    public override final func undo(_ sender: Any!) {')
if 'horosFilterRestore?.restoreCutNote(horosCutAfterFilterBeforeUndoCopy)' not in undone:
    failures.append('-undo: must put the note of a cut after the filter back with the volume')
close = method('    public override func windowWillClose(_ notification: Notification) {')
if 'horosSettleFiltersOnClose()' not in close:
    failures.append('-windowWillClose: must settle the filters')
viewer = method('    public final func closeViewerNotification(_ note: Notification!) {')
if viewer.find('horosViewerClosing = true') < 0 or viewer.find('horosViewerClosing = true') > viewer.find('window?.close()'):
    failures.append('the 2D viewer closing must be known before the 3D window closes')
revert = method('    public final func revertSeries(_ sender: Any!) {')
if 'postprocessed' not in revert or 'horosRestoreVolumeBeforeFilter' not in revert:
    failures.append('Revert Series must restore the copy of a post-processed series')
window = ''.join(compiled(signature) for signature in (
    '    public final func updateVolumeData(_ note: Notification!) {',
    '    final func horosAnnounceVolumes(', '    private func horosAnnounceVolume(', '    final func horosChangingOwnVolume(',
    '    final func horosVolumeMayHaveChangedElsewhere() {', '    private func horosVolumeUnits() ',
    '    final func horosApplyFilter(named name: String) {', '    final func horosFilterVolumes() ',
    '    final func horosKeepVolumeBeforeFilter() ', '    final func horosRestoreVolumeBeforeFilter() {',
    '    final func horosSettleFiltersOnClose() {'))
if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)

DRIVER = r'''
import Foundation

func volume(_ values: [Float]) -> NSMutableData {
    let data = NSMutableData(length: values.count * MemoryLayout<Float>.size)!
    values.withUnsafeBytes { data.replaceBytes(in: NSRange(location: 0, length: data.length), withBytes: $0.baseAddress!) }
    return data
}
func floats(_ data: NSData) -> [Float] {
    Array(UnsafeBufferPointer(start: data.bytes.assumingMemoryBound(to: Float.self), count: data.length / 4))
}
func filter(_ data: NSData) {
    let p = UnsafeMutableRawPointer(mutating: data.bytes).assumingMemoryBound(to: Float.self)
    for i in 0..<(data.length / 4) { p[i] = p[i] * 0.5 + 1 }
}

// copy and restore, two movie frames, exact down to a subnormal
let first: [Float] = [-1024, 0, 3071.5, .leastNonzeroMagnitude, 42, 7]
let second: [Float] = [1, 2, 3, 4, 5, 6]
let a = volume(first), b = volume(second)
let restore = VRFilterRestore(volumes: [a, b])!
precondition(restore.volumeCount == 2 && !restore.cutAfterFilter)
filter(a); filter(b)
precondition(floats(a) != first, "the filter must change the volume")
precondition(restore.restore(into: [a, b]) == 2)
precondition(floats(a).map(\.bitPattern) == first.map(\.bitPattern), "frame 1 not restored: \(floats(a))")
precondition(floats(b) == second, "frame 2 not restored")

// a volume whose size changed, and one past those copied, are left alone
let resized = volume([9, 9]), extra = volume([8, 8, 8])
precondition(restore.restore(into: [resized, a, extra]) == 1)
precondition(floats(resized) == [9, 9] && floats(extra) == [8, 8, 8])

restore.noteCut()
precondition(restore.cutAfterFilter)
restore.restoreCutNote(false)
precondition(!restore.cutAfterFilter)
restore.noteCut()
restore.restoreCutNote(true)
precondition(restore.cutAfterFilter)

// close decisions
typealias R = VRFilterRestore
precondition(R.closeAction(hasCopy: false, cutAfterFilter: false, viewerClosing: false) == .none)
precondition(R.closeAction(hasCopy: false, cutAfterFilter: true, viewerClosing: false) == .none)
precondition(R.closeAction(hasCopy: true, cutAfterFilter: false, viewerClosing: false) == .restore)
precondition(R.closeAction(hasCopy: true, cutAfterFilter: true, viewerClosing: false) == .ask)
precondition(R.closeAction(hasCopy: true, cutAfterFilter: false, viewerClosing: true) == .none)
precondition(R.closeAction(hasCopy: true, cutAfterFilter: true, viewerClosing: true) == .none)

// an empty list (no volume yet) keeps nothing and restores nothing
let empty = VRFilterRestore(volumes: [])!
precondition(empty.volumeCount == 0 && empty.restore(into: [a]) == 0)
// The window, its 2D viewer and the alert.
extension Notification.Name { static let OsirixUpdateVolumeData = Notification.Name("updateVolumeData") }
enum HorosAlertPanel {
    static let defaultResponse = 1
    static var answer = 1, asked = 0
    @discardableResult
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        asked += 1
        return answer
    }
}
final class DCMPix: NSObject {
    let pwidth = 2, pheight = 1, fImage: UnsafeMutablePointer<Float>
    var suvConverted = false, factorPET2SUV: Float = 0
    init(_ pixels: UnsafeMutablePointer<Float>) { fImage = pixels }
}
final class View: NSObject {}
final class ViewerController {
    var times: [(list: NSMutableArray, volume: NSData)] = []
    func tell(_ time: Int = 0) { NotificationCenter.default.post(name: .OsirixUpdateVolumeData, object: times[time].list) }
    func applyConvString(_ name: String) {}
    func applyConvolutionOnSource(_ sender: Any?) { times.forEach { filter($0.volume) }; tell() }
    func erase(_ value: Int, time: Int) { (times[time].list[0] as! DCMPix).fImage[value] = -1000; tell(time) }
    func convertToSUV(_ factors: [Float]) {
        for time in times {
            for (slice, factor) in zip(time.list as! [DCMPix], factors) {
                for i in 0..<2 { slice.fImage[i] *= factor }
                slice.suvConverted = true
                slice.factorPET2SUV = factor
            }
        }
        tell()
    }
}
final class VRController: NSObject {
    static let horosReadFromFilesKey = "read"
    var pixLists: [NSMutableArray?] = [], volumeData: [NSData?] = []
    var maxMovieIndex: Int16 { Int16(pixLists.count) }
    var curMovieIndexStorage: Int16 = 0
    var viewer2DStorage: ViewerController?, vrView: View? = View()
    var horosFilterRestore: VRFilterRestore?, appliedConvolutionFilters: NSMutableArray? = NSMutableArray()
    var horosChangesVolume = false, horosViewerClosing = false
    var horosChangedWithoutFilterCopy = false, volumeRangeAwaited = false, horos_windowWillClose = false
    var heard = 0, undoForgotten = 0
    func horosForgetUndo() { undoForgotten += 1 }
    func horosViewerShowsSeries() -> Bool { true }
    func horosFilterVolume(named: String) -> Bool { false }
    func horosVolumeWasReadFromFiles(tiltGone: Bool) {}
    func horosVolumeMetalVoxelsChanged(in images: AnyObject?) {}
    func volumeValuesChanged(readsVolume: Bool) { heard += 1 }
    init(_ viewer: ViewerController) {
        viewer2DStorage = viewer
        for time in viewer.times { pixLists.append(time.list); volumeData.append(time.volume) }
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(hear(_:)), name: .OsirixUpdateVolumeData, object: nil)
    }
    @objc func hear(_ note: Notification) { updateVolumeData(note) }
    func filterIt() {
        precondition(horosKeepVolumeBeforeFilter())
        horosApplyFilter(named: "Smooth")
    }
    /// Closes the window: whether it asked, and the values of the time `time` then.
    func close(_ answer: Int = 1, time: Int = 0) -> (asked: Bool, values: [Float]) {
        (HorosAlertPanel.answer, HorosAlertPanel.asked) = (answer, 0)
        horosSettleFiltersOnClose()
        return (HorosAlertPanel.asked == 1, floats(volumeData[time]!))
    }
WINDOW
}
/// A window on two times of two slices, filtered, and its 2D viewer.
let values: [Float] = [100, 200, 300, 400], filtered = values.map { $0 * 0.5 + 1 }
func filteredWindow() -> (VRController, ViewerController) {
    let viewer = ViewerController()
    for _ in 0..<2 {
        let volume = volume(values), pixels = volume.mutableBytes.assumingMemoryBound(to: Float.self)
        viewer.times.append((NSMutableArray(array: [DCMPix(pixels), DCMPix(pixels + 2)]), volume))
    }
    let window = VRController(viewer)
    window.filterIt()
    precondition(window.heard == 1 && floats(viewer.times[1].volume) == filtered)
    return (window, viewer)
}
// Filters, and what the window tells of itself, ask nothing.
do {
    let (window, _) = filteredWindow()
    window.filterIt()
    window.horosAnnounceVolumes()
    NotificationCenter.default.post(name: .OsirixUpdateVolumeData, object: window.pixLists[0], userInfo: ["sender": window.vrView!])
    NotificationCenter.default.post(name: .OsirixUpdateVolumeData, object: NSMutableArray())
    precondition(window.undoForgotten == 0, "the window's own changes leave it nothing to undo")
    let closed = window.close()
    precondition(!closed.asked && closed.values == values, "filters alone: asked \(closed.asked), \(closed.values)")
}
// An edit in the 2D viewer, of the time shown or of another: kept, or dropped with the filter, as the user says.
for time in 0..<2 {
    for keep in [true, false] {
        let (window, viewer) = filteredWindow()
        viewer.erase(1, time: time)
        precondition(window.undoForgotten == 1, "an undo would take the edit made in the 2D viewer away")
        let closed = window.close(keep ? 0 : 1, time: time)
        precondition(closed.asked, "an edit made in the 2D viewer after the filter goes without a question")
        precondition(closed.values == (keep ? [filtered[0], -1000, filtered[2], filtered[3]] : values), "\(closed.values)")
    }
}
// Another window's change of the volume is one made elsewhere.
do {
    let (window, viewer) = filteredWindow()
    let other = VRController(viewer)
    other.horosAnnounceVolumes()
    precondition(window.horosFilterRestore!.cutAfterFilter && window.undoForgotten > 0 && other.undoForgotten == 0)
}
// Slices converted to SUV after the filter come back in SUV, whatever the answer when an edit followed.
do {
    let (window, viewer) = filteredWindow()
    viewer.convertToSUV([0.5, 0.25])
    window.horosAnnounceVolumes()
    let closed = window.close(time: 1)
    precondition(!closed.asked && closed.values == [50, 100, 75, 100], "SUV: asked \(closed.asked), \(closed.values)")
    for keep in [true, false] {
        let (window, viewer) = filteredWindow()
        viewer.convertToSUV([0.5, 0.25])
        viewer.erase(0, time: 0)
        let closed = window.close(keep ? 0 : 1)
        precondition(closed.asked && closed.values == (keep ? [-1000, filtered[1] / 2, filtered[2] / 4, filtered[3] / 4] : [50, 100, 75, 100]),
                     "SUV and an edit: \(closed.values)")
    }
}
print("PASS: edits made elsewhere ask and can be kept, the window's own changes do not, SUV comes back as SUV; the copy restores both frames exactly, leaves resized or extra volumes alone; close restores, asks after a cut, and does nothing without a copy or when the 2D viewer closes")
'''

with tempfile.TemporaryDirectory(prefix='horos-vr-filter-') as directory:
    p = Path(directory)
    (p / 'main.swift').write_text(DRIVER.replace('WINDOW\n', window))
    subprocess.run(['xcrun', 'swiftc', '-O',
                    str(root / 'Horos/Sources/VRFilterRestore.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
