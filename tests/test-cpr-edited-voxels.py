#!/usr/bin/env python3
"""The whole curved MPR window shows the voxels as they are after an edit in the 2D viewer.

Set Pixel Values, a bone removal or a Revert Series write in the buffer the
curved MPR reads, and tell it by the list of images. The curved view was made
again; the three sections, whose request is of geometry alone and was the same
as before, went on showing the former voxels until they moved, the Stenosis
tool kept the measures of them, and the high resolution kept its copy.

Compiled as they stand over stand-ins of the window and of the generator: what
CPRController+VolumeChange.swift answers the notification with, the volume
CPRController.swift then gives its views, and the request of
CPRTransverseView.swift. The voxels are changed in place, and checked:

- the curved view, the three sections and the Stenosis tool read the new ones,
  once, with the sections where they were;
- the edit of another series asks for nothing, nor does that of another time of
  a 4D series, whose own volume is read when it is shown;
- with the high resolution on, the window goes back to the native volume, and a
  copy kept while it is off is not taken again.

The curved views themselves observe no change of volume: it is told of every
series, and each change made them again.

    python3 tests/test-cpr-edited-voxels.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(source, signature):
    if signature not in source:
        sys.exit(f'FAIL: {signature!r} is no longer in the source; this test needs a new look')
    start = source.rindex('\n', 0, source.index(signature)) + 1
    return source[start:source.index('\n    }\n', start) + 7]


controller, section = read('CPRController'), read('CPRTransverseView')
change = member(read('CPRController+VolumeChange'), 'func volumeValuesChanged(')
select = member(controller, 'private func selectReformationVolume(')
reform = member(controller, 'final func reformVolumeShown()') if 'func reformVolumeShown()' in controller else ''
volume = member(section, 'public dynamic var volumeData: CPRVolumeData! {')
send = section[section.index('private func _sendNewRequest()'):section.index('private func _relativeSegmentPosition()')]

PROGRAM = r'''
import Foundation
import IsiXImaging

typealias N3Vector = CGFloat
func N3VectorCrossProduct(_ a: CGFloat, _ b: CGFloat) -> CGFloat { 1 }
func N3VectorNormalize(_ value: CGFloat) -> CGFloat { value }
func N3VectorScalarMultiply(_ value: CGFloat, _ scale: CGFloat) -> CGFloat { value * scale }
let N3BezierDefaultSubdivideSegmentLength = 1, N3BezierDefaultFlatness = 1
struct N3MutableBezierPath {
    func elementCount() -> Int { 3 }
    func mutableCopy() -> Any { self }
    func subdivide(_ value: Int) {}
    func flatten(_ value: Int) {}
    func vector(atRelativePosition value: CGFloat) -> CGFloat { value }
    func tangent(atRelativePosition value: CGFloat) -> CGFloat { 1 }
    func normal(atRelativePosition value: CGFloat, initialNormal: CGFloat) -> CGFloat { 1 }
}
struct Path {
    let bezierPath: N3MutableBezierPath? = N3MutableBezierPath()
    let initialNormal: CGFloat = 1
}
struct CPRObliqueSliceGeneratorRequest: Equatable {
    let center: CGFloat, pixelsWide: UInt, pixelsHigh: UInt, xBasis: CGFloat, yBasis: CGFloat
    var interpolationMode = 0
    func isEqual(_ other: Self) -> Bool { self == other }
}
/// A volume over the buffer of the series, as the app's: it copies nothing.
final class CPRVolumeData: NSObject {
    let volume: NSData?
    init(withPixList list: NSMutableArray?, volume: NSData?) { self.volume = volume }
    var voxel: Float { volume?.bytes.load(as: Float.self) ?? .nan }
}
/// A picture holds the voxel its volume had when it was made.
struct Picture { let voxel: Float }
enum CPRGenerator {
    static func synchronousRequestVolume(_ request: CPRObliqueSliceGeneratorRequest, volumeData: CPRVolumeData?) -> CPRVolumeData? { volumeData }
}

@MainActor final class Section: NSObject {
    let _curvedPath: Path? = Path(), position: CGFloat
    var _volumeData: CPRVolumeData?
    var _needsNewRequest = true, _sectionWidth: CGFloat = 20, _renderingScale: CGFloat = 1
    var bounds = CGRect(x: 0, y: 0, width: 143, height: 143)
    var _lastRequest: CPRObliqueSliceGeneratorRequest?
    var lastRequest: CPRObliqueSliceGeneratorRequest? { get { _lastRequest } set { _lastRequest = newValue } }
    var picture: Picture?, made = 0
    init(at position: CGFloat) { self.position = position }
    var cprController: Section? { self }
    let selectedInterpolationMode = 2
    func convertToBacking(_ value: CGSize) -> CGSize { value }
    func _relativeSegmentPosition() -> CGFloat { position }
    func takeROIs(to section: Int?) -> [Int] { [] }
    func setPixels(_ image: Any?, files: Any?, rois: Any?, firstImage: Int, level: CChar, reset: Bool) { picture = nil }
    func generator(_ source: Any?, didGenerateVolume volume: CPRVolumeData?, request: CPRObliqueSliceGeneratorRequest) {
        made += 1
        picture = volume.map { Picture(voxel: $0.voxel) }
    }
    func _setNeedsNewRequest() { _needsNewRequest = true }
    func draw() { if _needsNewRequest { _sendNewRequest() } }
<VOLUME>
<SEND>
}
/// The curved view makes its picture again for another volume.
@MainActor final class Curved {
    var volumeData: CPRVolumeData! { didSet { if volumeData !== oldValue { picture = Picture(voxel: volumeData.voxel); made += 1 } } }
    var picture: Picture?, made = 0
}
@MainActor final class Tool {
    unowned let window: CPRController
    var measured: Float?, times = 0
    init(_ window: CPRController) { self.window = window }
    func volumeDidChange() { (measured, times) = (window.cprVolumeData?.voxel, times + 1) }
}
/// What a conversion to SUV leaves in the slices, and the planes take: tests/test-mpr-value-unit.py.
final class DCMPix: NSObject { var unit = "Bq"; func takeValueUnit(from other: DCMPix?) { unit = other?.unit ?? "" } }
struct Trace { func cancel() {} }
struct Hidden { func volumeValuesChanged(readsVolume: Bool) {} }
final class Camera { var forceUpdate = false }
final class Plane {
    var camera: Camera? = Camera(), pix: DCMPix? = DCMPix(), made = 0
    func restoreCamera() {}
    func updateViewMPR() { made += 1 }
}

@MainActor final class CPRController: NSObject {
    var pixListStorage: [(object: NSMutableArray?, Void)], volumeDataStorage: [(object: NSData?, Void)]
    var _curMovieIndex: Int32 = 0, maxMovieIndex: Int32
    var curMovieIndex: Int32 { _curMovieIndex }
    var planesAwaited = false, horos_windowWillClose = false
    var HR_PixList: NSMutableArray?, HR_FileList: NSMutableArray?, HR_Data: NSData?
    var _highResolutionMode = false
    /// What turning the high resolution off does: the volume of the series again.
    var highResolutionMode: Bool {
        get { _highResolutionMode }
        set {
            _highResolutionMode = newValue
            selectReformationVolume(CPRVolumeData(withPixList: pixListStorage[0].object, volume: newValue ? HR_Data : volumeDataStorage[0].object))
        }
    }
    let vesselTrace = Trace(), hiddenVRController: Hidden? = Hidden()
    let mprView1: Plane! = Plane(), mprView2: Plane! = Plane(), mprView3: Plane! = Plane()
    var cprVolumeData: CPRVolumeData?
    var cprView: Curved? = Curved(), stenosisTool: Tool?
    let topTransverseView: Section? = Section(at: 0.4), middleTransverseView: Section? = Section(at: 0.5), bottomTransverseView: Section? = Section(at: 0.6)
    init(times: Int) {
        pixListStorage = (0..<times).map { _ in (NSMutableArray(object: DCMPix()), ()) }
        volumeDataStorage = (0..<times).map { time in (NSMutableData(data: withUnsafeBytes(of: Float(100 + time)) { Data($0) }), ()) }
        maxMovieIndex = Int32(times - 1)
        super.init()
        stenosisTool = Tool(self)
        selectReformationVolume(CPRVolumeData(withPixList: pixListStorage[0].object, volume: volumeDataStorage[0].object))
        draw()
    }
    var sections: [Section] { [topTransverseView!, middleTransverseView!, bottomTransverseView!] }
    func draw() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        sections.forEach { $0.draw() }
    }
    /// What the window shows: the curved view, the sections and the measure.
    var shown: [Float?] { [cprView?.picture?.voxel] + sections.map { $0.picture?.voxel } + [stenosisTool?.measured] }
    var work: [Int] { [cprView!.made] + sections.map(\.made) + [stenosisTool!.times, mprView1.made] }
    /// An operation of the 2D viewer on a time of the series: the voxels written in place, and told.
    func edit(_ time: Int, to value: Float, unit: String = "Bq") {
        (pixListStorage[time].object?.firstObject as? DCMPix)?.unit = unit
        (volumeDataStorage[time].object as! NSMutableData).mutableBytes.storeBytes(of: value, as: Float.self)
        volumeValuesChanged(Notification(name: Notification.Name("updateVolumeData"), object: pixListStorage[time].object))
        draw()
    }
<SELECT>
<REFORM>
<CHANGE>
}

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }

@MainActor func run() {
    let window = CPRController(times: 1)
    check(window.shown == Array(repeating: 100, count: 5), "premise: the window does not show its series, but \(window.shown)")
    let positions = window.sections.map { $0.lastRequest?.center }
    var before = window.work
    window.edit(0, to: 250)
    check(window.shown == Array(repeating: 250, count: 5), "after an edit the curved view, the sections and the stenosis have \(window.shown)")
    check(zip(window.work, before).map { $0 - $1 } == Array(repeating: 1, count: 6), "an edit makes the window again \(window.work) from \(before)")
    check(window.sections.map { $0.lastRequest?.center } == positions, "an edit moves the sections")

    for unit in ["SUV", "Bq"] {
        window.edit(0, to: 250, unit: unit)
        check([window.mprView1!, window.mprView2!, window.mprView3!].allSatisfy { $0.pix!.unit == unit }, "the planes measure in another unit than the series, in \(unit) now")
    }

    before = window.work
    window.volumeValuesChanged(Notification(name: Notification.Name("updateVolumeData"), object: NSMutableArray()))
    window.volumeValuesChanged(Notification(name: Notification.Name("updateVolumeData"), object: nil))
    window.draw()
    check(window.work == before, "the edit of another series makes something again: \(window.work) from \(before)")

    // The high resolution reads a copy, made before the edit.
    func resampled() -> NSData { NSData(data: withUnsafeBytes(of: window.cprVolumeData!.voxel) { Data($0) }) }
    (window.HR_PixList, window.HR_FileList, window.HR_Data) = (NSMutableArray(), NSMutableArray(), resampled())
    window.highResolutionMode = true
    window.draw()
    window.edit(0, to: 300)
    check(window.shown == Array(repeating: 300, count: 5) && !window.highResolutionMode, "at high resolution the window has \(window.shown) after an edit")
    (window.HR_PixList, window.HR_FileList, window.HR_Data) = (NSMutableArray(), NSMutableArray(), resampled())
    window.edit(0, to: 350)
    check(window.HR_PixList == nil && window.HR_FileList == nil && window.HR_Data == nil, "the copy of the former voxels is kept for the next high resolution")

    let movie = CPRController(times: 3)
    before = movie.work
    movie.edit(1, to: 7)
    check(movie.work.dropLast() == before.dropLast(), "the edit of another time makes the volume shown again")
    // Every time, the one shown among them, wherever it comes.
    movie._curMovieIndex = 2
    for time in 0..<3 { movie.volumeValuesChanged(Notification(name: Notification.Name("updateVolumeData"), object: movie.pixListStorage[time].object)) }
    movie.draw()
    check(movie.shown == Array(repeating: 102, count: 5), "with every time changed, the last one shown, the window has \(movie.shown)")

    window.horos_windowWillClose = true
    before = window.work
    window.edit(0, to: 1)
    check(window.work == before, "a window that closes is made again")
}
MainActor.assumeIsolated { run() }
print(failures == 0 ? "PASS: after an edit of the series the curved view, the sections and the stenosis read the new voxels" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

for name in ('CPRStraightenedView', 'CPRStretchedView'):
    if 'OsirixUpdateVolumeData' in read(name) and not revision:
        sys.exit(f'FAIL: {name}.swift is made again when any series changes: the window tells it of its own')

for name, text in (('VOLUME', volume), ('SEND', send), ('SELECT', select), ('REFORM', reform), ('CHANGE', change)):
    PROGRAM = PROGRAM.replace(f'<{name}>', text)
with tempfile.TemporaryDirectory(prefix='cpr-edited-') as work:
    folder = Path(work)
    (folder / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    flags = isix_modules.module_flags('IsiXImaging', folder / 'modules')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *flags, str(folder / 'main.swift'),
                            str(ROOT / 'Horos/Sources/VolumeAllocation.swift'), '-o', str(folder / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the answer to an edit does not compile over the stand-ins:\n' + built.stderr[-5000:])
    sys.exit(subprocess.run([str(folder / 'test')], timeout=60).returncode)
