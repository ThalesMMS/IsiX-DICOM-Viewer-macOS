#!/usr/bin/env python3
"""An image keeps what its pixels measure when they are moved to another address.

The value of a Real World Value Mapping, its unit and the samples of a floating
point frame that are missing are read from the file with the image, and dropped
when the image is given other pixels. The viewer moves the pixels of a stack
itself: it reverses one that runs against its normal and sorts one out of
order (test-dicom-tag-sorting.py does the same with Sort By and with an end
slice left out). The image then points at its own pixels elsewhere, and must go
on measuring what it did. So must the slices of Duplicate Series. Its DICOM overlays, a layer over the pixels, go with them the
same way. A copy of the volume alone does not: a plugin or the region
growing writes its own values in it, and those are what it measures.

A series may hold images of several matrices, a localizer beside the slices: in
its copy each image has its own pixels, inside the volume of the copy, the
larger ones first, last and with one smaller than its place in the volume.

Compiled as they stand over doubles of the image and the viewer: the pixels of
DCMPix.swift and its relocation, -reverseSeries: and -flipData::::
(ViewerController+SliceInterval.swift), the sorting along the normal
(ViewerStackArrangement.swift), the copy of a volume
(ViewerController+VolumeData.swift) and what Duplicate Series gives it back
(ViewerSeriesDuplicate.swift), with IsiXImaging. Each slice has a mapping
of its own, but one, a floating point frame with a missing sample. No file,
window or build of the app is needed.

    python3 tests/test-quantitative-frame-follows-its-pixels.py [<git revision>]

A revision reads the application's files from it instead of the tree: the
negative control.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the compiler
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SKIPPED = 2
revision = sys.argv[1] if len(sys.argv) > 1 else None
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if revision:
        return subprocess.run(['git', '-C', str(ROOT), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(name, signature):
    """The declaration of `signature` in a source of the app, from its line through its closing brace."""
    source = read(name)
    if signature not in source:
        if revision:
            return ''
        sys.exit(f'FAIL: {name}.swift no longer has {signature!r}; this test needs a new look')
    code = indicator.swift_code(source)
    at = source.rindex('\n', 0, source.index(signature)) + 1
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index].replace('    private func ', '    func ', 1) + '\n'


SOURCES = {
    'PIXELS': member('DCMPix', 'var fImage: UnsafeMutablePointer<Float>! {') + member('DCMPix', 'final func relocatePixels(to')
    + member('DCMPix', 'final var quantitativePlane: QuantitativeFrame? {'),
    'REVERSAL': member('ViewerController+SliceInterval', 'func reverseSeries(sliceInterval')
    + member('ViewerController+SliceInterval', 'func flipData(_ ptr:'),
    'SORTING': ''.join(member('ViewerStackArrangement', signature) for signature in (
        'func order(of slices: [DCMPix])', 'func sortAlongNormal()', 'func slicesMoved(frame', 'func moveAliases(frame', 'static func moveAliases(in', 'static func origin(_ pix', 'static func orientation(_ pix')),
    'COPY': member('ViewerController+VolumeData', 'static func copy(movieIndex'),
    'DUPLICATE': member('ViewerSeriesDuplicate', 'static func keepMeasurements(of'),
}

PROGRAM = r'''
import Foundation
import IsiXDICOMFile
import IsiXImaging

final class Dataset: NSObject, DICOMAttributeSource {
    var values: [String: Any], sequences: [String: [Dataset]]
    init(_ values: [String: Any] = [:], _ sequences: [String: [Dataset]] = [:]) { self.values = values; self.sequences = sequences }
    func attributeValue(withName name: String) -> Any? { values[name] ?? sequences[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } ?? sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key] }
    func attributeArray(forKey key: String) -> [Any]? { values[key].map { [$0] } }
    func sequenceItems(withName name: String) -> Any? { sequences[name].map { $0 as NSArray } }
}

@objcMembers final class DCMPix: NSObject {
    var horos_checking: NSRecursiveLock? = NSRecursiveLock()
    var horos_fImage: UnsafeMutablePointer<Float>?, horos_fExternalOwnedImage: UnsafeMutablePointer<Float>?, horos_fVolImage: UnsafeMutablePointer<Float>?
    var overlayLayer: OverlayLayer?
    var quantitativeFrame: QuantitativeFrame?, imageType: String? = "ORIGINAL\\PRIMARY"
    let horos_isRGB = false, horos_stack = 0, stackMode = 0
    var horos_generated = false
    var pwidth = 2, pheight = 2, sliceInterval = 0.0, id = 0
    var originX = 0.0, originY = 0.0, originZ = 0.0
    func thickSlabVRActivated() -> Bool { false }
    func checkLoad() {}
    func releasePixels() { horos_fImage = nil }
    func kill8bitsImage() {}
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for (i, x) in [1.0, 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { v[i] = x } }
    override func copy() -> Any {
        let c = DCMPix()
        (c.horos_fImage, c.horos_fExternalOwnedImage, c.quantitativeFrame) = (horos_fImage, horos_fExternalOwnedImage, quantitativeFrame)
        c.overlayLayer = overlayLayer
        (c.originX, c.originY, c.originZ, c.id, c.imageType) = (originX, originY, originZ, id, imageType)
        (c.pwidth, c.pheight) = (pwidth, pheight)
        return c
    }
PIXELS
}

func viewerSetArrayPix(_ pix: DCMPix, _ array: NSArray, _ i: Int) {}
final class ROI: NSObject { var isAliased = false, originalIndexForAlias: Int32 = 0 }
@MainActor final class ImageView {
    var curImage: Int16 = 0
    func setIndex(_ i: Int) { curImage = Int16(i) }
    func sendSyncMessage(_ i: Int) {}
}
@MainActor final class ViewerController: NSObject {
    var lists: [NSMutableArray], volumes: [UnsafeMutablePointer<Float>]
    var horos_curMovieIndex: Int16 = 0, horos_subCtrlMaskID = -2, horos_postprocessed = false
    let horos_imageView: ImageView? = ImageView()
    init(_ series: [(volume: UnsafeMutablePointer<Float>, slices: [DCMPix])]) {
        (lists, volumes) = (series.map { NSMutableArray(array: $0.slices) }, series.map(\.volume))
    }
    var horos_movieCount: Int { lists.count }
    func horos_pixList(at x: Int) -> NSMutableArray? { lists[x] }
    func horos_pixArray(_ x: Int) -> [DCMPix] { lists[x] as! [DCMPix] }
    func pixList(_ x: Int) -> NSMutableArray! { lists[x] }
    func volumePtr(_ x: Int) -> UnsafeMutablePointer<Float>? { volumes[x] }
    func horos_fileList(at x: Int) -> NSMutableArray? { nil }
    func horos_roiList(at x: Int) -> NSMutableArray? { nil }
    func horos_copyRoiList(at x: Int) -> NSMutableArray? { nil }
    func adjustSlider() {}
    func computeInterval() {}
    func setWindowTitle(_ sender: Any?) {}
REVERSAL
}
/// The states to undo, which test-roi-undo-follows-slice-order.py moves with the slices.
@MainActor enum ViewerUndoQueue {
    static func keepingRedo(in viewer: ViewerController, while move: () -> Void) { move() }
    static func slicesMoved(in viewer: ViewerController, movie: Int, to places: [Int], follow: ([[ROI]]) -> Void) {}
}
@MainActor struct ViewerStackArrangement {
    let viewer: ViewerController
SORTING
}
@MainActor enum ViewerVolumeData {
COPY
}
@MainActor enum ViewerSeriesDuplicate {
DUPLICATE
}

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }

/// What an image measures: the value under the cursor of each pixel, and a ROI over all of it.
struct Measure: Equatable {
    var values: [String] = [], unit = "", count = 0, requested = 0, mean = 0.0, minimum = 0.0, pixels: [Float] = [], overlay: String?
    init(_ pix: DCMPix) {
        overlay = pix.overlayLayer?.key
        pixels = Array(UnsafeBufferPointer(start: pix.fImage, count: 4))
        guard let plane = pix.quantitativePlane else { return }
        values = (0..<4).map { plane.valueText(x: $0 % 2, y: $0 / 2, missing: "missing", ambiguous: "ambiguous") }
        let all = plane.statistics(count: 4) { ($0 % 2, $0 / 2) }
        (unit, count, requested, mean, minimum) = (all.unit, all.count, all.requested, all.mean, all.minimum)
    }
}

/// Two phases of slices at `places` along their normal, each with a mapping of its own slope; the third is a
/// floating point frame of which one sample is missing.
@MainActor func viewer(_ places: [Double]) -> ViewerController {
    ViewerController((0..<2).map { phase in
        let volume = UnsafeMutablePointer<Float>.allocate(capacity: 4 * places.count)
        let slices = places.enumerated().map { i, z -> DCMPix in
            let pix = DCMPix(), base = 100 * phase + 10 * i
            pix.originZ = z
            pix.horos_fExternalOwnedImage = volume
            pix.horos_fImage = volume + 4 * i
            pix.overlayLayer = [UInt8(1)].withUnsafeBufferPointer {
                OverlayLayer([OverlayBitmap(pixels: $0.baseAddress!, rows: 1, columns: 1, originX: 0, originY: 0)], width: 2, height: 2)
            }
            if i == 2 {
                let samples = [Float(base), .nan, Float(base + 2), Float(base + 3)]
                let data = Dataset(["7FE0,0008": samples.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) },
                                    "SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"])
                pix.quantitativeFrame = QuantitativeFrame.floating(data, frame: 0, width: 2, height: 2, bits: 32)
                precondition(pix.quantitativeFrame?.display(into: pix.horos_fImage!) == true)
            } else {
                let samples = (0..<4).map { UInt16(base + $0) }
                let unit = Dataset(["CodingSchemeDesignator": "UCUM", "CodeValue": "mm2/s", "CodeMeaning": "mm2/s"])
                let mapping = Dataset(["RealWorldValueFirstValueMapped": 0, "RealWorldValueLastValueMapped": 4095,
                                       "RealWorldValueSlope": 0.5 * Double(i + 1), "RealWorldValueIntercept": Double(phase)],
                                      ["MeasurementUnitsCodeSequence": [unit]])
                let data = Dataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"], ["RealWorldValueMappingSequence": [mapping]])
                pix.quantitativeFrame = QuantitativeFrame.integer(samples.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) },
                    layout: FrameLayout(width: 2, height: 2, bitsAllocated: 16, bitsStored: 12, isSigned: false, slope: 1, offset: 0),
                    dataset: data, frame: 0)
                for k in 0..<4 { pix.horos_fImage![k] = Float(samples[k]) }
            }
            return pix
        }
        return (volume, slices)
    })
}

@MainActor func run() {
    func measures(_ v: ViewerController) -> [[Measure]] { (0..<2).map { v.horos_pixArray($0).map(Measure.init) } }

    let descending = viewer([40, 30, 20, 10, 0])
    let read = measures(descending)
    check(read[1][0].values == ["51.0 mm2/s", "51.5 mm2/s", "52.0 mm2/s", "52.5 mm2/s"], "the slices are not read as mapped: \(read[1][0].values)")
    check(read[0][2].values[1] == "missing" && read[0][2].count == 3 && read[0][2].requested == 4 && read[0][2].mean == (20 + 22 + 23) / 3.0,
          "the floating point frame is not read with its missing sample: \(read[0][2])")
    descending.reverseSeries(sliceInterval: 10)
    check(descending.horos_pixArray(0).map(\.originZ) == [0, 10, 20, 30, 40], "the stack was not reversed")
    check(measures(descending) == read.map { $0.reversed() }, "a slice of a reversed stack does not measure what it did: \(measures(descending)[0][0].values)")

    let unordered = viewer([0, 20, 10, 40, 30]), sorting = [0, 2, 1, 4, 3]
    let mixed = measures(unordered)
    ViewerStackArrangement(viewer: unordered).sortAlongNormal()
    check(unordered.horos_pixArray(1).map(\.originZ) == [0, 10, 20, 30, 40], "the stack was not sorted")
    check(measures(unordered) == mixed.map { phase in sorting.map { phase[$0] } }, "a slice of a sorted stack does not measure what it did")

    let whole = viewer([0, 10, 20, 30, 40])
    if let copied = ViewerVolumeData.copy(movieIndex: 1, of: whole) {
        let slices = copied.pixels as! [DCMPix]
        check(slices.allSatisfy { $0.imageType == nil }, "the copy of a volume has the image type of the file's values")
        check(slices.allSatisfy { $0.quantitativePlane == nil }, "the copy of a volume answers the file's values for what is written in it")
        ViewerSeriesDuplicate.keepMeasurements(of: whole.horos_pixArray(1), in: slices)
        check(slices.map(Measure.init) == measures(whole)[1] && slices[0].fImage != whole.horos_pixArray(1)[0].fImage,
              "the duplicate of a series does not measure what the series does")
        check(slices.allSatisfy { $0.imageType == "ORIGINAL\\PRIMARY" }, "the duplicate of a series has no image type")
    } else { check(false, "the volume was not copied") }

    // Images of several matrices, each of one value; the third takes less than the place the loader kept for it.
    for sizes in [[(5, 4), (2, 3), (2, 3), (2, 3)], [(2, 3), (2, 3), (2, 3), (5, 4), (5, 4)]] {
        let volume = UnsafeMutablePointer<Float>.allocate(capacity: 200)
        volume.update(repeating: -1, count: 200)
        var place = volume
        let images = sizes.enumerated().map { i, size -> DCMPix in
            let pix = DCMPix()
            (pix.pwidth, pix.pheight, pix.horos_fImage) = (size.0, size.1, place)
            place.update(repeating: Float(i + 1), count: size.0 * size.1)
            place += size.0 * size.1 + (i == 2 ? 7 : 0)
            return pix
        }
        guard let copied = ViewerVolumeData.copy(movieIndex: 0, of: ViewerController([(volume, images)])) else { check(false, "a mixed series was not copied"); continue }
        let start = copied.volume.bytes.assumingMemoryBound(to: Float.self), count = copied.volume.length / 4
        var end = 0
        for (i, (copy, size)) in zip(copied.pixels as! [DCMPix], sizes).enumerated() {
            let offset = UnsafePointer(copy.fImage!) - start
            check((copy.pwidth, copy.pheight) == size, "image \(i) of a mixed series changed its matrix in the copy")
            check(offset == end && offset + size.0 * size.1 <= count, "image \(i) of the copy is at \(offset), after \(end), of \(count) pixels")
            guard offset >= 0, offset + size.0 * size.1 <= count else { continue }
            check((0..<size.0 * size.1).allSatisfy { start[offset + $0] == Float(i + 1) }, "image \(i) of the copy has the pixels of another")
            end = offset + size.0 * size.1
        }
        check(end == count, "the copy has \(count) pixels for \(end)")
    }

    // Other pixels, or a new place given as other pixels are, measure nothing the file says.
    let pix = descending.horos_pixArray(0)[0]
    pix.fImage = UnsafeMutablePointer<Float>.allocate(capacity: 4)
    check(pix.quantitativePlane == nil, "an image given other pixels goes on measuring its former ones")
    check(pix.overlayLayer == nil, "an image given other pixels has the overlays of its former ones")
}
MainActor.assumeIsolated { run() }
print(failures == 0 ? "PASS: a slice reversed, sorted or duplicated with its stack measures what it did, and not with other pixels" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)

program = PROGRAM
for name, text in SOURCES.items():
    program = program.replace(name + '\n', text, 1)
with tempfile.TemporaryDirectory(prefix='horos-quantitative-frame-') as tmp:
    folder = Path(tmp)
    target, flags = ['-target', 'arm64-apple-macos15.0'], []
    for module in ('IsiXDICOMFile', 'IsiXImaging'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    (folder / 'main.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *target, str(folder / 'main.swift'), *flags,
                            '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the moves of the pixels do not compile over the doubles:\n' + built.stderr[-6000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
