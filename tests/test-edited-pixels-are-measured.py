#!/usr/bin/env python3
"""A ROI measures the pixels the user edited, not the ones the file gave.

An image with a Real World Value Mapping, or with floating point pixels, keeps
the samples of its file to measure them. The operations of the viewer that
write in the image's own buffer - the arithmetic of two series, Set Pixel
Values on the image and on a cut across the stack, the convolution of the
pixels, the change to colour and back, the gantry tilt correction - left those
samples in place: the screen showed the difference of two images and the ROI
went on answering the mean of the first.

The operations and -computeROI: are compiled as they stand over doubles of the
image and the ROI, with IsiXImaging and IsiXROI. After each operation, the
statistics must be those of fImage and the image must offer the value under the
cursor no other plane, and say that it was written, which keeps a series still
arriving from being read again over it; the slices a cut did not reach go on measuring what the
file says. An image made colour holds the shades the screen showed, those of a
MONOCHROME1 image inverted once, and keeps them made grey again.

The arithmetic took the four bytes of a colour for a number: a subtraction,
multiplication or division with a colour image on either side must leave the
image, its unit and its measures as they were. No file, window or build of the app is needed.

    python3 tests/test-edited-pixels-are-measured.py [--without-the-call]

The option takes the call out of the operations: the negative control.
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
CALL = 'pixelsWereEdited()'
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    return (ROOT / f'Horos/Sources/{name}.swift').read_text(encoding='utf-8')


def member(name, start, signature=''):
    """The declaration whose line holds `start` and, further on, `signature`, through its closing brace."""
    source = read(name)
    wanted = source.find(signature, source.find(start)) if signature else source.find(start)
    if wanted < 0:
        sys.exit(f'FAIL: {name}.swift no longer has {signature or start!r}; this test needs a new look')
    at = source.rindex('\n', 0, source.rindex(start, 0, wanted + len(start))) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


OPERATIONS = (
    ''.join(member('DCMPix+Subtraction', f'final func {name}(') for name in ('multiply', 'subtract', 'divide', 'product', 'difference'))
    + member('DCMPix+DisplaySource', 'func applyConvolution(onImage') + member('DCMPix+DisplaySource', 'func applyConvolutionOnSourceImage(')
    + member('DCMPix+Display', 'func convert(toBW') + member('DCMPix+Display', 'func convert(toRGB')
    + member('DCMPix+Display', 'func convertToRGB(mode') + member('DCMPix+Display', 'func makeColour(')
    + member('DCMPix+Display', 'var displayInverted: Bool {')
    + member('DCMPix+ROIFill', 'public dynamic func fillROI(', 'spline: Bool, clipMin: NSPoint, clipMax: NSPoint) {')
    + member('DCMPix+ROIFill', 'private func slicesWereEdited(') + member('DCMPix+ROIFill', 'private func fillBrush('))
GANTRY = member('ViewerController+GantryTilt', '@MainActor struct GantryTiltSlices {')
if '--without-the-call' in sys.argv:
    OPERATIONS = OPERATIONS.replace('slice.' + CALL, '_ = slice').replace(CALL, '')
    GANTRY = GANTRY.replace('p.' + CALL, '')
SOURCES = {
    'EDITED': member('DCMPix', 'final func pixelsWereEdited(') + member('DCMPix', 'final var quantitativePlane: QuantitativeFrame? {'),
    'MEASURE': member('DCMPix+ROIMeasure', 'final func quantitativeStatistics(for')
    + member('DCMPix+ROIMeasure', 'public dynamic func computeROI(', '_ skewness: UnsafeMutablePointer<Float>?'),
    'OPERATIONS': OPERATIONS,
    'GANTRY': GANTRY,
}

# The other writers of a viewer's own pixels say so too: the flips and turns of
# the data set, what follows the arithmetic, the inversion and the
# normalization of a series, the bone removal and its undo, the fill outside
# several ROIs at once, the end slice the volume check blanks, and the region a
# region growing sets in a series.
for name, part in (('ViewerController+SeriesTransforms', 'func apply() -> Bool {'), ('ViewerChangedPixels', 'static func show('),
                   ('ViewerBoneRemoval', 'func apply(in viewer: ViewerController, undo: Bool)'),
                   ('ViewerController+ROI+Editing', 'struct ViewerROIPixelFill'), ('ViewerController+VolumeCheck', 'func blank('),
                   ('ITKSegmentation3D+Results', 'func fillSeries(')):
    if CALL not in member(name, part):
        sys.exit(f'FAIL: {name}.swift: {part!r} writes in the pixels of an image and leaves it the measures of its file')

PROGRAM = r'''
import Foundation
import IsiXDICOMFile
import IsiXImaging
import IsiXROI

final class Dataset: NSObject, DICOMAttributeSource {
    var values: [String: Any], sequences: [String: [Dataset]]
    init(_ values: [String: Any] = [:], _ sequences: [String: [Dataset]] = [:]) { self.values = values; self.sequences = sequences }
    func attributeValue(withName name: String) -> Any? { values[name] ?? sequences[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } ?? sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key] }
    func attributeArray(forKey key: String) -> [Any]? { values[key].map { [$0] } }
    func sequenceItems(withName name: String) -> Any? { sequences[name].map { $0 as NSArray } }
}

enum Tool { case tPlain, tCPolygon }
final class Point { let point: NSPoint; init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) } }
/// A closed polygon, or a brush that paints all of a rectangle.
final class ROI {
    var type = Tool.tCPolygon, isSpline = false, median = 0.0, quantitativeResult: QuantitativeStatistics?
    var points: NSMutableArray? = NSMutableArray()
    func splinePoints() -> NSMutableArray? { points }
    var brush = ROITexture(bytes: nil, width: 0, height: 0, originX: 0, originY: 0)
    init(_ corners: [(Double, Double)]) { corners.forEach { points?.add(Point($0.0, $0.1)) } }
}
typealias DCMPixROIMessages = ROI
func roiMessages(_ roi: ROI?) -> ROI? { roi }
func pointMessages(_ object: Any) -> Point { object as! Point }
func N2LogStackTraceMessage(_ message: String) {}
enum ViewerPreferences { case roiComputesSkewnessAndKurtosis }
struct PreferencesSource {
    struct Preferences { subscript(_ key: ViewerPreferences) -> Bool { false } }
    static let process = PreferencesSource()
    let preferences = Preferences()
}

final class DCMPix {
    let horos_width = 4, horos_height = 4
    var pwidth: Int { horos_width }
    var pheight: Int { horos_height }
    var horos_checking: NSRecursiveLock? = NSRecursiveLock()
    var horos_fImage: UnsafeMutablePointer<Float>?
    var fImage: UnsafeMutablePointer<Float>! { horos_fImage }
    var quantitativeFrame: QuantitativeFrame?, overlayLayer: OverlayLayer?, hasEditedPixels = false, gantryTiltShift = CGVector.zero
    let pixelSpacingX = 1.0, pixelSpacingY = 1.0
    /// The unit an operation gives the image.
    var calculatedUnit: String?, valuesWereReplaced = false
    var horos_isRGB = false, horos_stack = 0, stackMode = 0
    var isRGB: Bool { get { horos_isRGB } set { horos_isRGB = newValue } }
    var horos_pixArray: NSArray?, horos_subPixOffset = NSPoint.zero
    var horos_wl: Float = 40, horos_ww: Float = 80
    var baseAddr: UnsafeMutablePointer<CChar>?
    var horos_inverseVal = false, needToCompute8bitRepresentation = false, horos_updateToBeApplied = false
    var horos_kernelsize: Int16 = 3, horos_normalization: Float = 9
    let horos_kernel = UnsafeMutablePointer<Float>.allocate(capacity: 25)
    var originX = 0.0, originY = 0.0, originZ = 0.0, sliceInterval = 0.0
    func checkLoad() {}
    func thickSlabVRActivated() -> Bool { false }
    func changeWLWW(_ level: Float, _ width: Float) {}
    func orientationDouble(_ v: UnsafeMutablePointer<Double>) { for (i, x) in [1.0, 0, 0, 0, 1, 0, 0, 0, 1].enumerated() { v[i] = x } }
    func setOriginDouble(_ o: UnsafeMutablePointer<Double>) { (originX, originY, originZ) = (o[0], o[1], o[2]) }
    func multiplyImages(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>) -> UnsafeMutablePointer<Float>? { product(of: a, and: b) }
    func arithmeticSubtractImages(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>, absolute: Bool) -> UnsafeMutablePointer<Float>? {
        difference(of: a, and: b, absolute: absolute)
    }
    static func restoreImage(_ slice: Int) -> UnsafeMutablePointer<Float>? { nil }
    static func logEdgeOutOfRange(_ a: Int, _ b: Int) {}
    static func texture(_ roi: ROI) -> ROITexture { roi.brush }
    /// Every pixel is in the ROI measured.
    func getROIValue(_ count: UnsafeMutablePointer<Int>?, _ roi: ROI?, _ locations: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?) -> UnsafeMutablePointer<Float>! {
        let values = malloc(16 * 4)!.assumingMemoryBound(to: Float.self)
        values.update(from: horos_fImage!, count: 16)
        count?.pointee = 16
        if let locations {
            let places = malloc(32 * 4)!.assumingMemoryBound(to: Float.self)
            for i in 0..<16 { (places[2 * i], places[2 * i + 1]) = (Float(i % 4), Float(i / 4)) }
            locations.pointee = places
        }
        return values
    }
EDITED
MEASURE
OPERATIONS
}

enum HorosAlertPanel { static func runInformational(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) {} }
enum ITKTransform {
    static func reorient2Dimage(_ parameters: UnsafeMutablePointer<Double>, firstObject: DCMPix, firstObjectOriginal: DCMPix,
                                length: UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<Float>? {
        let turned = malloc(64)!.assumingMemoryBound(to: Float.self)
        for i in 0..<16 { turned[i] = firstObjectOriginal.fImage[15 - i] - 3 }
        length.pointee = 64
        return turned
    }
}
GANTRY

/// Three slices of one volume, whose mapping doubles the stored values.
func stack() -> [DCMPix] {
    let volume = UnsafeMutablePointer<Float>.allocate(capacity: 48)
    let slices = (0..<3).map { z -> DCMPix in
        let pix = DCMPix(), samples = (0..<16).map { UInt16(10 + 20 * z + $0) }
        pix.horos_fImage = volume + 16 * z
        for i in 0..<16 { pix.fImage[i] = Float(samples[i]) }
        for i in 0..<25 { pix.horos_kernel[i] = 1 }
        pix.originZ = Double(z)
        let mapping = Dataset(["RealWorldValueFirstValueMapped": 0, "RealWorldValueLastValueMapped": 4095,
                               "RealWorldValueSlope": 2.0, "RealWorldValueIntercept": 1.0],
                              ["MeasurementUnitsCodeSequence": [Dataset(["CodingSchemeDesignator": "UCUM", "CodeValue": "mm2/s", "CodeMeaning": "mm2/s"])]])
        let data = Dataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"], ["RealWorldValueMappingSequence": [mapping]])
        pix.quantitativeFrame = QuantitativeFrame.integer(samples.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) },
            layout: FrameLayout(width: 4, height: 4, bitsAllocated: 16, bitsStored: 12, isSigned: false, slope: 1, offset: 0), dataset: data, frame: 0)
        return pix
    }
    slices.forEach { $0.horos_pixArray = slices as NSArray }
    return slices
}

var failures = 0
func check(_ ok: Bool, _ message: String) { if !ok { failures += 1; print("FAIL: " + message) } }
func measured(_ pix: DCMPix) -> [Float] {
    var mean: Float = 0, total: Float = 0, dev: Float = 0, low: Float = 0, high: Float = 0
    pix.computeROI(ROI([]), &mean, &total, &dev, &low, &high, nil, nil)
    return [mean, total, low, high]
}
func shown(_ pix: DCMPix) -> [Float] {
    let values = (0..<16).map { pix.fImage[$0] }, total = values.reduce(0, +)
    return [total / 16, total, values.min()!, values.max()!]
}
/// Whether the image measures what its file says of the pixels it gave.
func mapped(_ pix: DCMPix) -> Bool { pix.quantitativePlane != nil && measured(pix) != shown(pix) }

@MainActor func run() {
    func edit(_ name: String, slices edited: Set<Int> = [1], _ operation: ([DCMPix]) -> Void) {
        let slices = stack()
        check(slices.allSatisfy(mapped), "\(name): premise: the images do not measure what their file says")
        let before = slices.map(shown)
        operation(slices)
        for (z, pix) in slices.enumerated() {
            check(pix.hasEditedPixels == edited.contains(z),
                  "\(name): slice \(z) \(pix.hasEditedPixels ? "says it was written, and was not" : "does not say it was written: images of the series that arrive would undo it")")
            if edited.contains(z) {
                check(shown(pix) != before[z], "\(name): premise: slice \(z) was not changed")
                check(pix.quantitativePlane == nil, "\(name): the value under the cursor of slice \(z) is still the file's")
                let close = zip(measured(pix), shown(pix)).allSatisfy { abs($0 - $1) <= 0.001 * max(1, abs($1)) }
                check(close, "\(name): the ROI of slice \(z) answers \(measured(pix)), the image is \(shown(pix))")
            } else {
                check(shown(pix) == before[z] && mapped(pix), "\(name): slice \(z), which was not reached, lost its measures")
            }
        }
    }
    let other = stack()[0]
    edit("Subtraction") { $0[1].subtract(other, absolute: false) }
    edit("Multiplication") { $0[1].multiply(by: other) }
    edit("Division") { $0[1].divide(by: other) }
    // The pixels of a colour are four bytes and no value: with either image in colour, nothing is combined.
    for (own, dropped) in [(true, false), (false, true), (true, true)] {
        let operations: [(String, (DCMPix, DCMPix) -> Void)] = [("Subtraction", { $0.subtract($1, absolute: false) }), ("Absolute difference", { $0.subtract($1, absolute: true) }),
                                                                ("Multiplication", { $0.multiply(by: $1) }), ("Division", { $0.divide(by: $1) })]
        for (name, operation) in operations {
            let image = stack()[1], operand = stack()[0]
            (image.isRGB, operand.isRGB, image.calculatedUnit) = (own, dropped, "HU")
            let before = (0..<16).map { image.fImage[$0].bitPattern }
            operation(image, operand)
            check((0..<16).map { image.fImage[$0].bitPattern } == before && !image.hasEditedPixels && image.calculatedUnit == "HU",
                  "\(name) of a \(own ? "colour" : "grey") image and a \(dropped ? "colour" : "grey") one changed it")
        }
    }
    edit("Convolution") { $0[1].applyConvolutionOnSourceImage() }
    edit("RGB and back to BW") {
        $0[1].convert(toRGB: 3, 40, 50)
        check($0[1].quantitativePlane == nil, "a colour image measures what the file says")
        check($0[1].valuesWereReplaced && !$0[0].valuesWereReplaced, "a colour image does not say that its values are not the file's")
        $0[1].convert(toBW: 3)
    }
    for monochrome1 in [false, true] {
        for fraction in [false, true] {
            let pix = stack()[1], name = "MONOCHROME\(monochrome1 ? 1 : 2)\(fraction ? ", window with a fraction" : "")"
            pix.displayInverted = monochrome1
            // What the screen shows of the grey image.
            var screen = [UInt8](repeating: 0, count: 16)
            screen.withUnsafeMutableBufferPointer { WindowRendering.linear(pix.fImage, into: $0.baseAddress!, width: 4, height: 4, level: 40, window: 50) }
            if pix.displayInverted { screen = screen.map { 255 - $0 } }
            if fraction { pix.convertToRGB(mode: 3, level: 40, window: 50) } else { pix.convert(toRGB: 3, 40, 50) }
            let bytes = UnsafeMutableRawPointer(pix.fImage!).assumingMemoryBound(to: UInt8.self)
            for channel in 1...3 {
                check((0..<16).map { bytes[$0 * 4 + channel] } == screen, "\(name): channel \(channel) of the colour image is not what the screen showed")
            }
            pix.convert(toBW: 3)
            check((0..<16).map { UInt8(pix.fImage[$0]) } == screen && !pix.displayInverted, "\(name): made grey again, the image changes polarity")
        }
    }
    let square = ROI([(1, 1), (3, 1), (3, 3), (1, 3)])
    func fill(_ pix: DCMPix, _ roi: ROI, orientation: Int, stack: Int, outside: Bool = false) {
        pix.fillROI(roi, newVal: 900, minValue: -Float.greatestFiniteMagnitude, maxValue: .greatestFiniteMagnitude, outside: outside,
                    orientationStack: orientation, stackNo: stack, restore: false, addition: false, spline: false, clipMin: .zero, clipMax: .zero)
    }
    edit("Set Pixel Values") { fill($0[1], square, orientation: 2, stack: 1) }
    edit("Set Pixel Values outside") { fill($0[1], square, orientation: 2, stack: 1, outside: true) }
    var painted = [UInt8](repeating: 0xFF, count: 4)
    painted.withUnsafeMutableBufferPointer { bytes in
        let brush = ROI([])
        brush.type = .tPlain
        brush.brush = ROITexture(bytes: UnsafePointer(bytes.baseAddress!), width: 2, height: 2, originX: 1, originY: 1)
        edit("Set Pixel Values of a brush") { fill($0[1], brush, orientation: 2, stack: 1) }
    }
    // A cut across the stack: the rows of the plane are the slices.
    let last = ROI([(0, 1), (3, 1), (3, 2), (0, 2)])
    edit("a cut along the columns", slices: [1, 2]) { fill($0[0], last, orientation: 0, stack: 2) }
    edit("a cut along the rows", slices: [1, 2]) { fill($0[0], last, orientation: 1, stack: 2) }
    edit("a cut that leaves the ROI", slices: [0, 1, 2]) { fill($0[0], ROI([(1, 1), (2, 1), (2, 1), (1, 1)]), orientation: 1, stack: 2, outside: true) }
    edit("Gantry tilt", slices: [0, 2]) { slices in
        // The third slice lies one pixel across and two down from the second:
        // its content moves by that on the plane, and its overlay with it.
        (slices[2].originX, slices[2].originY) = (1, 2)
        let mark: [UInt8] = [1]
        slices[2].overlayLayer = mark.withUnsafeBufferPointer {
            OverlayLayer([OverlayBitmap(pixels: $0.baseAddress!, rows: 1, columns: 1, originX: 1, originY: 0)], width: 4, height: 4)
        }
        check(GantryTiltSlices(slices: slices).correct(progress: {}), "the tilt was not corrected")
        check(slices[2].overlayLayer?.labels.firstIndex(of: 1) == 2 * 4 + 2, "the overlay did not move with the slice")
        check(slices[2].gantryTiltShift == CGVector(dx: 1, dy: 2), "the slice does not say how far its content moved")
    }
}
MainActor.assumeIsolated { run() }
print(failures == 0 ? "PASS: after each operation in place, a ROI and the cursor read the pixels shown" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

program = PROGRAM
for name, text in SOURCES.items():
    program = program.replace(name + '\n', text, 1)
with tempfile.TemporaryDirectory(prefix='horos-edited-pixels-') as tmp:
    folder = Path(tmp)
    target, flags = ['-target', 'arm64-apple-macos15.0'], []
    for module in ('IsiXDICOMFile', 'IsiXImaging', 'IsiXROI'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    (folder / 'main.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *target, str(folder / 'main.swift'),
                            str(ROOT / 'Horos/Sources/VRScissorBounds.swift'), *flags, '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the operations do not compile over the doubles:\n' + built.stderr[-6000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
