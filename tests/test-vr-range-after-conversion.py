#!/usr/bin/env python3
"""A 3D window that was open reads SUV as it is after a conversion in the 2D viewer.

The view keeps the volume, and the pictures measured in full depth, in 16 bits:
(value + offset) x factor, a pair chosen for the range of the values. A
conversion to SUV or a normalization multiplies the voxels in place and tells
the window, which read them again on the pair it had opened with: with a series
of 55000 Bq/ml, an SUV of 2.4 was measured as 1.72 and one of 0.8 as 0. Back
from SUV to Bq/ml, every value was the largest one.

The planes of a curved MPR are read from the ray caster of a hidden view, told
once to write the 16 bits of each voxel and not its opacity. The view that
reads the volume again makes another ray caster, which wrote opacities, 32767
for the largest value and not 32000: an SUV of 2.4 was measured as 2.457.
On a CT, whose 16 bits are the values themselves less the smallest, every edit
or Revert Series in the 2D viewer turned the planes white: 226 HU read 30966.

The window's answer (VRController+Movie.swift), the range (VRController.swift),
the pair and the change of volume (VRView+Volume.swift) and the capture
(VRView+Capture.swift) are compiled as they are over stand-ins of the slices,
the window, the view and the ray caster, with the writer and the reader of the
full depth pictures. A CT of more than 8192 values is asked nothing and keeps
its voxels, which the opening of the window may clip.

    python3 tests/test-vr-range-after-conversion.py [<git revision>]

A revision reads the window's answer and the view from it: the negative control.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def method(text, name, required=True):
    """The method whose declaration holds `name`, through its closing brace, without what precedes `func`."""
    found = re.search(r'\n    [^\n]*?(func ' + re.escape(name) + r'.*?\n    \})\n', text, re.S)
    if not found and required:
        sys.exit(f'FAIL: no {name}; this test needs a new look')
    return found.group(1) + '\n\n' if found else ''


def source(name):
    if len(sys.argv) > 1:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{sys.argv[1]}:Horos/Sources/{name}'],
                              capture_output=True, check=True, text=True).stdout
    return (SOURCES / name).read_text(encoding='utf-8')


movie = source('VRController+Movie.swift')
window = method(movie, 'updateVolumeData(') + method(movie, 'volumeValuesChanged(', required=False)
window += method((SOURCES / 'VRController.swift').read_text(encoding='utf-8'), 'readRange()')
volume, capture = source('VRView+Volume.swift'), source('VRView+Capture.swift')
view = method(volume, 'computeValueFactor()') + method(volume, 'recomputeValueFactorAfterRangeChange()') + method(volume, 'changeSource(')
view += method(capture, 'prepareFullDepthCapture()') + method(capture, 'captureFullDepthInMappers()', required=False)
constant = re.search(r'private let maxDynamicValue = [0-9.]+\n', volume).group(0)
start = capture.index('enum VRFullDepthReadback {')
readback = capture[start:capture.index('\n}\n', start) + 3]

PROGRAM = r'''
import Accelerate
import Foundation

CONSTANT
READBACK

/// A slice of the series, whose range is that of its pixels until they change.
final class DCMPix: NSObject {
    let isRGB = false
    var suvConverted = false
    var maxValueOfSeries: Float = 0, minValueOfSeries: Float = 0
}
final class Curve { func setHUmin(_ minimum: Float, HUmax maximum: Float) {} }
struct Scale { func describesValues(of slice: DCMPix) -> Bool { true } }

struct IsiXVTKScalarRange { var start: Float, end: Float }

/// The volume and its ray caster, as IsiXVTKVolumePipeline.mm keeps them: the
/// curve is the volume's, the full depth the ray caster's own.
final class Pipeline {
    final class RayCaster { var fullDepth = false }
    private var rayCaster: RayCaster? = RayCaster(), curve = IsiXVTKScalarRange(start: 0, end: 1)
    var hasVolumeMapper: Bool { rayCaster != nil }
    func discardVolumeMapper() { rayCaster = nil }
    func allocateVolumeMapper() { if rayCaster == nil { rayCaster = RayCaster() } }
    func prepareFullDepth(with range: IsiXVTKScalarRange, blendingRange: IsiXVTKScalarRange, preparingVolume: Bool = true, volume: inout ObjCBool) {
        (curve, rayCaster!.fullDepth, volume) = (range, true, true)
    }
    func prepareFusedFullDepth(with range: IsiXVTKScalarRange, preparingVolume: Bool) {}
    /// The fourth word of a pixel where the volume's 16 bits are `voxel`.
    func word(_ voxel: UInt16) -> UInt16 {
        if rayCaster!.fullDepth { return voxel }
        return UInt16(min(1, max(0, (Float(voxel) - curve.start) / (curve.end - curve.start))) * 32767 + 0.5)
    }
    func attachVolumeMapper() {}
    func markImportModified() {}
    func setImportVoxels(_ voxels: UnsafeMutableRawPointer) {}
    func updateImport() throws {}
    // No series is fused.
    func setBlendingImportVoxels(_ voxels: UnsafeMutableRawPointer) {}
    func updateBlendingImport() {}
    func discardBlendingMapper() {}
}
struct Buffer { var data: UnsafeMutableRawPointer? }
final class Fused {
    func maxMovieIndex() -> Int16 { 1 }
    func volumePtr() -> UnsafeMutablePointer<Float>? { nil }
    func volumePtr(_ time: Int) -> UnsafeMutablePointer<Float>? { nil }
}
enum FourDSeriesGuard { static func fusionOverlayIndex(hostTime: Int, hostCount: Int, overlayCount: Int) -> Int { 0 } }
enum BrowserController {
    static func multiThreadedImageConvert(_ what: String, _ from: UnsafeMutablePointer<Buffer>, _ to: UnsafeMutablePointer<Buffer>, _ offset: Float, _ scale: Float) {}
}

final class View: NSObject {
    var horos_firstObject: DCMPix?, horos_controller: VRController?
    var horos_valueFactor: Float = 1, horos_OFFSET16: Float = 0
    var horos_isRGB = false, horos_data: UnsafeMutablePointer<Float>?, horos_wl: Float = 0, horos_ww: Float = 0
    var horos_data8: UnsafeMutablePointer<Int8>? = .allocate(capacity: 1), horos_data8IsCurrent = false
    let horos_vtk = Pipeline()
    let horos_srcf = UnsafeMutablePointer<Buffer>.allocate(capacity: 1), horos_blendingSrcf = UnsafeMutablePointer<Buffer>.allocate(capacity: 1)
    let horos_blendingDst8 = UnsafeMutablePointer<Buffer>.allocate(capacity: 1)
    var horos_blendingController: Fused?, horos_blendingData: UnsafeMutablePointer<Float>?, horos_blendingData8: UnsafeMutablePointer<Int8>?
    var horos_fusedFullDepth = false, horos_isBlendingRGB = false, horos_blendingOFFSET16: Float = 0, horos_blendingValueFactor: Float = 1
    var horosBlendingOffset: Float = 0, horosBlendingValueFactor: Float = 1
    func setBlendingEngine(_ engine: Int, showWait: Bool) {}
    // The engine of a hidden view: the ray caster on the CPU.
    var engine: Int32 = 0, horos_engine: Int32 = 0, horos_fullDepthEngineCopy: Int32 = 0, horos_fullDepthMode: Int32 = 0
    var horosFullDepthMode: Bool { horos_fullDepthMode != 0 }
    let horosIsHiddenRenderer = false
    func refreshBlendingScale() -> Bool { false }
    func buildBlendingFunctions() {}
    var horos_volumeAwaitsCast = false, horos_fusedAwaitsCast = false
    var lowResLODFactor: Float = 1
    func setLOD(_ detail: Float) {}
    func instantiateEngine(_ engine: Int32) { horos_vtk.allocateVolumeMapper() }
    var reads = 0
    func applyMovieRangeGuardTo16BitVolume() {}
    func setWLWW(_ level: Float, _ width: Float) {}
    func movieChangeSource(_ volume: UnsafeMutablePointer<Float>!, showWait: Bool = true) {
        changeSource(volume, previousLOD: 1, previousLowResLODFactor: 1)
        reads += 1
    }
VIEW
    /// What a plane of the curved MPR, a picture of the ray caster, reads of `values`.
    func measuredOnPlane(_ values: [Float]) -> [Float] {
        var image = values.flatMap { value -> [UInt16] in [0, 0, 0, horos_vtk.word(UInt16(((value + horos_OFFSET16) * horos_valueFactor).rounded()))] }
        let read = VRFullDepthReadback.projection(&image, memoryWidth: values.count, width: values.count, height: 1,
                                                  valueFactor: horos_valueFactor, offset: horos_OFFSET16)!!
        defer { free(read) }
        return Array(UnsafeBufferPointer(start: read, count: values.count))
    }
    /// What an oval reads of a projection of `values`, a row of them.
    func measured(_ values: [Float]) -> [Float] {
        var image = [UInt16](repeating: 0, count: values.count * 4)
        return image.withUnsafeMutableBufferPointer { words in
            RayCastPicture.writeFullDepthProjection(words.baseAddress!, stride: values.count * 4, width: values.count, height: 1,
                                                    values: values, offset: horos_OFFSET16, factor: horos_valueFactor)
            let read = VRFullDepthReadback.projection(words.baseAddress!, memoryWidth: values.count, width: values.count, height: 1,
                                                      valueFactor: horos_valueFactor, offset: horos_OFFSET16)!!
            defer { free(read) }
            return Array(UnsafeBufferPointer(start: read, count: values.count))
        }
    }
}

final class VRController {
    var pixLists: [NSMutableArray?], volumeData: [NSData?]
    var maxMovieIndex: Int16 = 1, curMovieIndexStorage: Int16 = 0
    let vrView: View? = View(), clutOpacityView: Curve? = Curve()
    static let horosReadFromFilesKey = "HorosVolumeReadFromFiles"
    func horosVolumeWasReadFromFiles(tiltGone: Bool) {}
    func horosVolumeMayHaveChangedElsewhere() {}
    func horosVolumeMetalVoxelsChanged(in images: AnyObject?) {}
    var maximumValueStorage: Float = 0, minimumValueStorage: Float = 0, deleteValue: Float = 0
    var volumeRangeAwaited = false, horos_windowWillClose = false, undoScale: Scale?
    func horosForgetUndo() {}
    func curMovieIndex() -> Int16 { curMovieIndexStorage }
    func movieFrames() -> Int { Int(maxMovieIndex) }
    func maximumValue() -> Float { maximumValueStorage }
    func minimumValue() -> Float { minimumValueStorage }
    func blendingMaximumValue() -> Float { 1 }
    func blendingMinimumValue() -> Float { 0 }
    let slice = DCMPix(), voxels: NSMutableData

    /// A window opened on `values`.
    init(_ values: [Float], suv: Bool = false) {
        voxels = NSMutableData(bytes: values, length: values.count * 4)
        (pixLists, volumeData) = ([NSMutableArray(object: slice)], [voxels])
        slice.suvConverted = suv
        rangeOfSlices()
        readRange()
        vrView!.horos_firstObject = slice
        vrView!.horos_controller = self
        vrView!.horos_data = floats
        vrView!.computeValueFactor()
    }
    var floats: UnsafeMutablePointer<Float> { voxels.mutableBytes.assumingMemoryBound(to: Float.self) }
    var values: [Float] { Array(UnsafeBufferPointer(start: floats, count: voxels.length / 4)) }
    func rangeOfSlices() { (slice.minValueOfSeries, slice.maxValueOfSeries) = (values.min()!, values.max()!) }
    /// What the 2D viewer does: the voxels multiplied in place, and the notification.
    func multiply(by factor: Float, suv: Bool) {
        for i in 0..<voxels.length / 4 { floats[i] *= factor }
        slice.suvConverted = suv
        tellOfTheEdit()
    }
    /// Set Pixel Values in the 2D viewer.
    func fill(_ voxel: Int, with value: Float) {
        floats[voxel] = value
        tellOfTheEdit()
    }
    private func tellOfTheEdit() {
        rangeOfSlices()
        updateVolumeData(Notification(name: Notification.Name("updateVolumeData"), object: pixLists[0]))
    }
RANGE
}

var failures = 0
func check(_ value: Bool, _ message: String) { if !value { failures += 1; print("FAIL: " + message) } }

let factor: Float = 2.5e-4, suv: [Float] = [0, 0.8, 1.5, 2.4, 3, 6.2]
do {
    let window = VRController([0, 55000])
    check(window.vrView!.measured([0, 9600]).last.map { abs($0 - 9600) < 2 } == true, "premise: Bq/ml are measured as they are")
    window.multiply(by: factor, suv: true)
    let read = window.vrView!.measured(suv)
    check(zip(read, suv).allSatisfy { abs($0 - $1) < 0.01 }, "converted to SUV, \(suv) are measured as \(read)")
    check(window.vrView!.reads == 1, "the volume is read \(window.vrView!.reads) times")
    // A normalization: a ratio, not SUV.
    window.multiply(by: 0.1, suv: false)
    check(abs(window.vrView!.measured([0.24])[0] - 0.24) < 0.01, "normalized, 0.24 is measured as \(window.vrView!.measured([0.24])[0])")
}
do {
    let window = VRController([0, 13.75], suv: true), activity: [Float] = [500, 5000, 30000]
    window.multiply(by: 1 / factor, suv: false)
    let read = window.vrView!.measured(activity), step = 1 / window.vrView!.horos_valueFactor
    check(zip(read, activity).allSatisfy { abs($0 - $1) <= step } && Set(read).count == 3, "back in Bq/ml, \(activity) are measured as \(read), by steps of \(step)")
}
// A CT: asked nothing (the stand-ins have no alert), and its voxels are what the 2D viewer wrote.
do {
    let window = VRController([-1024, 3000]), wide: [Float] = [-1024 * 4, 3000 * 4]
    window.multiply(by: 4, suv: false)
    check(window.values == wide, "the voxels became \(window.values)")
    let read = window.vrView!.measured(wide)
    check(zip(read, wide).allSatisfy { abs($0 - $1) <= 1 }, "\(wide) are measured as \(read)")
}
// The hidden view of a curved MPR, its capture on since the window opened.
do {
    let window = VRController([0, 55000]), view = window.vrView!
    view.prepareFullDepthCapture()
    check(abs(view.measuredOnPlane([9600])[0] - 9600) < 2, "premise: a plane measures Bq/ml as they are")
    window.multiply(by: factor, suv: true)
    var read = view.measuredOnPlane(suv)
    check(zip(read, suv).allSatisfy { abs($0 - $1) < 0.01 }, "converted to SUV, a plane measures \(suv) as \(read)")
    // The values change, not their range: a filter.
    window.multiply(by: 1, suv: true)
    read = view.measuredOnPlane(suv)
    check(zip(read, suv).allSatisfy { abs($0 - $1) < 0.01 }, "filtered, a plane measures \(suv) as \(read)")
}
// The same view over a CT: a Revert Series that changes nothing, then Set Pixel Values to 1000 in the 2D viewer.
do {
    let window = VRController([-1024, 226, 256.36]), view = window.vrView!, tissue: [Float] = [-1000, 40, 226]
    view.prepareFullDepthCapture()
    check(view.measuredOnPlane(tissue) == tissue, "premise: a plane measures the CT as it is")
    window.multiply(by: 1, suv: false)
    check(view.measuredOnPlane(tissue) == tissue, "reverted, a plane measures \(tissue) as \(view.measuredOnPlane(tissue))")
    window.fill(1, with: 1000)
    let edited = tissue + [1000]
    check(view.measuredOnPlane(edited) == edited, "after Set Pixel Values, a plane measures \(edited) as \(view.measuredOnPlane(edited))")
}
// A window whose capture is off keeps the opacity in its ray caster.
do {
    let window = VRController([0, 55000])
    window.multiply(by: factor, suv: true)
    check(window.vrView!.horos_fullDepthMode == 0 && window.vrView!.horos_vtk.word(32000) == 32767, "the capture went on by itself")
}
if failures == 0 { print("PASS: an open 3D window measures SUV, Bq/ml and ratios as the 2D viewer after each conversion") }
exit(failures == 0 ? 0 : 1)
'''

program = PROGRAM
for name, text in (('CONSTANT', constant), ('READBACK', readback), ('VIEW\n', view), ('RANGE\n', window)):
    program = program.replace(name, text, 1)
with tempfile.TemporaryDirectory(prefix='horos-vr-range-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(program)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            str(ROOT / 'Modules/IsiXVolumeRendering/Sources/RayCastPicture.swift'), '-o', str(folder / 'check')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the window and the view do not compile over the stand-ins:\n' + built.stderr[-4000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
