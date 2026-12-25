#!/usr/bin/env python3
"""Every measure of a ROI is on the scale of its label.

A file can map its pixels to physical values (Real World Value Mapping), as a
PET in Bq/ml to SUV. The label of a ROI, the value under the cursor and the CSV
showed those values; the ROI Enhancement curves, the histogram, the profile of
a line, the statistics of the ROI Volume window and volumeStatistics(of:) of
the plugin API read the pixels, thousands of times larger, and gave no unit or
that of the rescale.

The code of the five is compiled as it stands over doubles of the viewer, the
image and the ROI, with the ROI measures of DCMPix and the modules. Checked:

* on mapped images, the five give the mean of the label, its unit, and leave
  out the pixels the file gives no value;
* an ambiguous mapping, or other units on other phases or slices, is told, with
  no curve and no statistics; the volume in cm3, which is of the contours, stays;
* without a mapping, the five read exactly what -getROIValue::: and
  -getLineROIValue:: give, whose answers a mapping does not change;
* pixels of small values, as those of a PET turned into SUV and those of an ADC
  in mm2/s, have the whole range in the histogram, spread over its bars, and
  the least, the greatest, their difference and the value under the mouse of
  the profile with their decimals; those of HU have none.
"""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import private_tmpdir  # noqa: F401,E402
import isix_modules  # noqa: E402

spec = importlib.util.spec_from_file_location('swift_idiom_indicator', ROOT / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def read(name):
    return (ROOT / f'Horos/Sources/{name}.swift').read_text(encoding='utf-8')


def member(name, start):
    """The declaration that holds `start`, through its closing brace."""
    source = read(name)
    found = source.find(start)
    if found < 0:
        sys.exit(f'FAIL: {name}.swift no longer has {start!r}; this test needs a new look')
    at, code = source.rindex('\n', 0, found) + 1, indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


DOUBLES = r'''
import AppKit
import IsiXImaging
import IsiXROI

let HISTOSIZE: Int32 = 512
extension NSNotification.Name {
    static let OsirixRemoveROI = NSNotification.Name("removeROI")
    static let OsirixROIChange = NSNotification.Name("roiChange")
    static let OsirixChangeWLWW = NSNotification.Name("changeWLWW")
    static let OsirixRecomputeROI = NSNotification.Name("recomputeROI")
}
@objc enum ToolMode: Int16 { case tCPolygon, tPlain, tMesure, tROI }
enum ViewerPreferences { case roiComputesSkewnessAndKurtosis }
protocol PreferenceStore { subscript(_ key: ViewerPreferences) -> Bool { get } }
struct PreferencesSource {
    struct Off: PreferenceStore { subscript(_ key: ViewerPreferences) -> Bool { false } }
    static var process: PreferencesSource { PreferencesSource() }
    let preferences: any PreferenceStore = Off()
}
func N2LogStackTraceMessage(_ message: String) {}
enum HorosObjCException {
    @discardableResult static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool { body(); return false }
}

public final class MyPoint: NSObject {
    @objc let point: NSPoint
    @objc var x: Float { Float(point.x) }
    @objc var y: Float { Float(point.y) }
    init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) }
}
public final class ROI: NSObject {
    var _type = ToolMode.tCPolygon
    @objc var type: ToolMode { _type }
    @objc var points: NSMutableArray?
    @objc func splinePoints() -> NSMutableArray? { points }
    @objc let isSpline = false, textureBuffer: UnsafeMutablePointer<UInt8>? = nil
    @objc let textureWidth: Int32 = 0, textureHeight: Int32 = 0, textureUpLeftCornerX: Int32 = 0, textureUpLeftCornerY: Int32 = 0
    @objc var median = 0.0
    var quantitativeResult: QuantitativeStatistics?
    var name: String? = "Oval 1", nsColor: NSColor? = .red, pix: DCMPix?, mousePosMeasure: Float = 0, curView: NSView?
    func roiArea() -> Float { 1 }
    init(_ type: ToolMode, _ corners: [(Double, Double)]) {
        _type = type
        points = NSMutableArray(array: corners.map { MyPoint($0.0, $0.1) })
    }
@@ROI@@
}

final class Dataset: NSObject, DICOMAttributeSource {
    let values: [String: Any], sequences: [String: [Dataset]]
    init(_ values: [String: Any] = [:], _ sequences: [String: [Dataset]] = [:]) { self.values = values; self.sequences = sequences }
    func attributeValue(withName name: String) -> Any? { values[name] ?? sequences[name]?.first }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } ?? sequences[name] }
    func attributeValue(forKey key: String) -> Any? { values[key] }
    func attributeArray(forKey key: String) -> [Any]? { values[key].map { [$0] } }
    func sequenceItems(withName name: String) -> Any? { sequences[name].map { $0 as NSArray } }
}
struct Mapping {
    var slope = 0.0002, unit = "g/ml", first = 0, last = 60000
    var item: Dataset {
        Dataset(["RealWorldValueFirstValueMapped": first, "RealWorldValueLastValueMapped": last, "RealWorldValueSlope": slope,
                 "RealWorldValueIntercept": 0.0, "LUTLabel": "SUVbw"],
                ["MeasurementUnitsCodeSequence": [Dataset(["CodingSchemeDesignator": "UCUM", "CodeValue": unit])]])
    }
}

/// 8 x 8 pixels in Bq/ml: about 16 000, but one that no mapping covers.
public final class DCMPix: NSObject {
    let horos_width = 8, horos_height = 8, stored: [UInt16]
    var pwidth: Int { 8 }
    var pheight: Int { 8 }
    let horos_isRGB = false, isRGB = false, baseAddr: UnsafeMutablePointer<CChar>? = nil
    let stackMode: Int16 = 0, horos_stack: Int16 = 0
    let pixelSpacingX = 2.0, pixelSpacingY = 3.0
    var fullwl: Float = 32000, fullww: Float = 64000, wl: Float = 32000, ww: Float = 64000
    let rescaleType: String? = "BQML", suvConverted = false, calculatedUnit: String? = nil
    var horos_fImage: UnsafeMutablePointer<Float>?
    var fImage: UnsafeMutablePointer<Float>! { horos_fImage }
    var quantitativeFrame: QuantitativeFrame?
    private let mappings: [Mapping]
    init(_ level: Int, _ mappings: [Mapping]) {
        stored = (0..<64).map { $0 == 27 ? 65000 : UInt16(level + 40 * $0) }
        self.mappings = mappings
    }
    /// As the image's: the pixels and what they measure are read when they are first asked for.
    func checkLoad() {
        guard horos_fImage == nil else { return }
        horos_fImage = .allocate(capacity: 64)
        for i in 0..<64 { horos_fImage![i] = Float(stored[i]) }
        let data = Dataset(["SamplesPerPixel": 1, "PhotometricInterpretation": "MONOCHROME2"],
                           mappings.isEmpty ? [:] : ["RealWorldValueMappingSequence": mappings.map(\.item)])
        quantitativeFrame = QuantitativeFrame.integer(stored.withUnsafeBytes { NSData(bytes: $0.baseAddress!, length: $0.count) },
            layout: FrameLayout(width: 8, height: 8, bitsAllocated: 16, bitsStored: 16, isSigned: false, slope: 1, offset: 0), dataset: data, frame: 0)
    }
    func computefImageForMeasurement() -> UnsafeMutablePointer<Float>! { checkLoad(); return horos_fImage }
    func slabSamples() -> ThickSlabReduction.Samples? { .init(first: UnsafePointer(horos_fImage!), rest: [], mode: 0) }
@@PLANE@@
}

/// Keeps no frame in the preferences of this Mac.
final class ProbeWindow: NSWindow {
    override func setFrameAutosaveName(_ name: NSWindow.FrameAutosaveName) -> Bool { true }
}
extension NSWindowController {
    /// The nib: the window with its view and fields.
    func loadWindowReadingCatalog() -> Bool {
        let made = ProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        made.isReleasedWhenClosed = false
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        if let histogram = self as? HistoWindow {
            (histogram.histo, histogram.binText, histogram.binSlider) = (HistoView(frame: frame), NSTextField(), NSSlider())
            histogram.binSlider.maxValue = 50
            histogram.binSlider.intValue = 3
        } else if let profile = self as? PlotWindow {
            (profile.plot, profile.minY, profile.maxY, profile.sizeT) = (PlotView(frame: frame), NSTextField(), NSTextField(), NSTextField())
        }
        window = made
        return true
    }
}

final class ImageView: NSObject { let curImage = 0 }
/// The images of each phase, one ROI on each of the first.
@MainActor public final class ViewerController: NSObject {
    let phases: [[DCMPix]], roi: ROI, horos_curMovieIndex: Int16 = 0
    init(_ phases: [[DCMPix]], _ roi: ROI) { self.phases = phases; self.roi = roi }
    func maxMovieIndex() -> Int16 { Int16(phases.count) }
    func imageView() -> ImageView! { ImageView() }
    func pixList(_ phase: Int) -> NSMutableArray! { NSMutableArray(array: phases[phase]) }
    func pixList() -> NSMutableArray! { pixList(0) }
}
@MainActor struct ViewerROISlices {
    let count: Int, roi: ROI
    init?(_ viewer: ViewerController, movie: Int) { count = viewer.phases[movie].count; roi = viewer.roi }
    func rois(at index: Int) -> [ROI] { [roi] }
}
@MainActor enum DCEContext {
    static func clock(in viewer: ViewerController) -> DCETimeline { DCETimeline.resolve(acquisition: [], filed: []) }
}

// The plugin adapter, reduced to what volumeStatistics(of:) sends.
enum IsiXPluginError: Error { case hostFailure(String), invalidROI(String), unsupportedROIKind(IsiXROIKind) }
enum IsiXROIKind { case rectangle, oval, polygon, brush }
struct IsiXROIID: Hashable { var slice: Int }
struct IsiXImageGeometry {}
struct IsiXTaskProgress: Sendable {}
struct IsiXVolume { static func sliceSpacing(of geometries: [IsiXImageGeometry]) -> Double { 5 } }
struct IsiXVolumeStatistics { let voxelCount: Int, mean, standardDeviation, minimum, maximum, sum, volume: Double }
struct MaskJobProgress { init(_ progress: IsiXTaskProgress?) {}; func isCancelled() -> Bool { false }; func report(_ fraction: Double) {} }
@MainActor final class Adapter {
    struct Located { let pix: DCMPix, slice: Int, phase: Int }
    let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    func openViewer() throws -> ViewerController { viewer }
    func requirePixels(of images: [DCMPix], at slices: [Int], in viewer: ViewerController) throws {}
    static func geometry(of pix: DCMPix) -> IsiXImageGeometry { IsiXImageGeometry() }
    static func kind(of type: ToolMode) -> IsiXROIKind { .polygon }
    func locate(slice: Int, phase: Int) throws -> Located { Located(pix: viewer.phases[phase][slice], slice: slice, phase: phase) }
    func find(_ id: IsiXROIID) throws -> (ROI, Int, Located) { (viewer.roi, 0, try locate(slice: id.slice, phase: 0)) }
@@ADAPTER@@
}
@MainActor enum ViewerROIVolume {
@@VOLUME@@
}
@@TEXT@@
'''

MAIN = r'''
import AppKit
import IsiXImaging
import IsiXROI

_ = NSApplication.shared
var failures = 0
@MainActor func check(_ ok: Bool, _ message: @autoclosure () -> String) { if !ok { failures += 1; print("FAIL: " + message()) } }
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-6 * max(abs(a), abs(b)) }

func polygon(_ pix: DCMPix? = nil) -> ROI {
    let roi = ROI(.tCPolygon, [(1, 1), (6, 1), (6, 6), (1, 6)])
    roi.pix = pix
    return roi
}
/// The pixels -getROIValue::: gives, and those -getLineROIValue:: does.
func pixels(_ roi: ROI, _ pix: DCMPix, line: Bool = false) -> [Float] {
    var count = 0
    let values = line ? pix.getLineROIValue(&count, roi) : pix.getROIValue(&count, roi, nil)
    defer { free(values) }
    return Array(UnsafeBufferPointer(start: values, count: count))
}
func mean(_ values: [Float]) -> Double { values.reduce(0) { $0 + Double($1) } / Double(values.count) }
/// The mean the label shows, and its unit.
func label(_ pix: DCMPix) -> (mean: Double, unit: String) {
    let roi = polygon()
    var mean: Float = 0
    pix.computeROI(roi, &mean, nil, nil, nil, nil)
    return (roi.quantitativeResult?.mean ?? Double(mean), roi.quantitativeResult?.unit ?? "BQML")
}
func stored(_ object: Any, _ name: String) -> Any { Mirror(reflecting: object).children.first { $0.label == name }!.value }
@MainActor func histogram(_ roi: ROI) -> (window: HistoWindow, values: [Float]) {
    let window = HistoWindow(roi: roi)
    return (window, stored(window, "data") as! [Float])
}
@MainActor func profile(_ roi: ROI) -> (window: PlotWindow, values: [Float]) {
    let window = PlotWindow(roi: roi)
    let count = stored(window, "dataSize") as! Int
    return (window, Array(UnsafeBufferPointer(start: stored(window, "data") as! UnsafeMutablePointer<Float>?, count: count)))
}
@MainActor func drawn(_ view: NSView) -> Bool {
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return true
}
@MainActor func volume(_ images: [DCMPix]) -> [String: Any] {
    ViewerROIVolume.statistics(of: images.map { (roi: polygon(), pix: $0) }, volume: 1.5, preferences: PreferencesSource.process.preferences)
}
@MainActor func plugin(_ images: [DCMPix]) async -> Result<IsiXVolumeStatistics, IsiXPluginError> {
    do { return .success(try await Adapter(ViewerController([images], polygon())).volumeStatistics(of: images.indices.map { IsiXROIID(slice: $0) }, progress: nil)) }
    catch { return .failure(error as! IsiXPluginError) }
}

@MainActor func run() async {
    let ambiguous = QuantitativeAgreement.Problem.ambiguous.message, different = QuantitativeAgreement.Problem.differentScales.message

    // Each phase, and each slice, with the factor of its own that a PET has.
    func images(_ mapped: Bool) -> [DCMPix] {
        [DCMPix(16000, mapped ? [Mapping()] : []), DCMPix(18000, mapped ? [Mapping(slope: 0.0003)] : []), DCMPix(15000, mapped ? [Mapping(slope: 0.0001)] : [])]
    }
    let labels = images(true).map(label), unit = "g/ml"
    check(labels.allSatisfy { $0.unit == unit && $0.mean < 10 }, "premise: the labels are \(labels)")
    let raw = images(true).map { mean(pixels(polygon(), $0)) }
    check(zip(raw, images(false).map { mean(pixels(polygon(), $0)) }).allSatisfy(==) && raw.allSatisfy { $0 > 10000 },
          "premise: getROIValue gives \(raw)")
    let line = ROI(.tMesure, [(0, 3), (7, 3)])
    check(pixels(line, images(true)[0], line: true) == pixels(line, images(false)[0], line: true), "getLineROIValue answers other values on a mapped image")

    // The curves, from images no one read before.
    let curve = ViewerROIEnhancement.measurement(of: ViewerController(images(true).map { [$0] }, polygon()))
    check(curve.code == .success && curve.unit == unit, "the curve is of \(curve.unit): \(curve.reason)")
    check(curve.curves.first?.samples.count == 3 && zip(curve.curves.first?.samples ?? [], labels).allSatisfy { near($0.mean, $1.mean) },
          "the curve \(curve.curves.first?.samples.map(\.mean) ?? []) is not that of the labels \(labels)")
    // The histogram.
    let image = images(true)[0], shades = histogram(polygon(image))
    check(near(mean(shades.values), labels[0].mean) && shades.values.count == pixels(polygon(), image).count - 1,
          "the histogram has the mean \(mean(shades.values)) of \(shades.values.count) pixels, the label \(labels[0].mean)")
    check(shades.window.window?.title == "Histogram of 'Oval 1' ROI (SUVbw g/ml)", "the histogram is titled \(shades.window.window?.title ?? "")")
    check(shades.window.histo.exact?.upper == shades.values.max() && shades.window.binText.stringValue.hasPrefix("0.0"),
          "the bins span \(String(describing: shades.window.histo.exact)), each \(shades.window.binText.stringValue)")
    // The profile, over the pixel the mapping leaves out: the fourth of eight.
    line.pix = image
    let plot = profile(line), expected = (24..<32).map { $0 == 27 ? Double.nan : Double(image.stored[$0]) * 0.0002 }
    check(plot.values.count == 8 && zip(plot.values, expected).allSatisfy { $1.isNaN ? $0.isNaN : near(Double($0), $1) }, "the profile is \(plot.values)")
    check(plot.window.window?.title == "Plot of 'Oval 1' line (SUVbw g/ml)" && plot.window.plot.valueText?(3.25) == "3.25 g/ml",
          "the profile is titled \(plot.window.window?.title ?? "")")
    check(plot.window.minY.stringValue == "3.392" && plot.window.maxY.stringValue == "3.448", "the axis is \(plot.window.minY.stringValue)-\(plot.window.maxY.stringValue)")
    check(drawn(shades.window.histo) && drawn(plot.window.plot), "the charts are not drawn")
    // The volume and the plugin API: the values of the slices, together.
    let together = labels.map(\.mean).reduce(0, +) / 3, slices = volume(images(true))
    check(near((slices["mean"] as? NSNumber)?.doubleValue ?? 0, together) && slices["unit"] as? String == unit, "the volume measures \(slices)")
    let text = ROIVolumeText(name: nil, data: slices) { $0 }.all
    check(text.contains(" g/ml\r") && text.hasSuffix(" SUVbw g/ml"), "the volume window says \(text)")
    switch await plugin(images(true)) {
    case .success(let s):
        check(near(s.mean, together) && s.voxelCount == 3 * shades.values.count, "a plugin gets \(s)")
        check(near(s.volume, Double(3 * (shades.values.count + 1)) * 2 * 3 * 5), "the pixels without a value left the volume: \(s.volume)")
    case .failure(let error): check(false, "a plugin gets \(error)")
    }

    // What cannot be put together is told, and nothing is drawn or added up.
    let other = Mapping(unit: "Bq/ml"), twice = [Mapping(last: 60000), Mapping(first: 16000, last: 60000)]
    for (name, set, reason) in [("another unit", [DCMPix(16000, [Mapping()]), DCMPix(16000, [other])], different),
                                ("no mapping on one", [DCMPix(16000, [Mapping()]), DCMPix(16000, [])], different),
                                ("an ambiguous one", [DCMPix(16000, [Mapping()]), DCMPix(16000, twice)], ambiguous)] {
        let refused = ViewerROIEnhancement.measurement(of: ViewerController(set.map { [$0] }, polygon()))
        check(refused.curves.isEmpty && refused.code != .success && refused.reason == reason, "\(name): the curve is \(refused)")
        let data = volume(set)
        check(data["mean"] == nil && data["valuesProblem"] as? String == reason && (data["volume"] as? NSNumber)?.doubleValue == 1.5, "\(name): the volume is \(data)")
        check(ROIVolumeText(name: nil, data: data) { $0 }.all == "Volume : 1.5000 cm\u{00B3}\r" + reason, "\(name): the window says \(ROIVolumeText(name: nil, data: data) { $0 }.all)")
        if case .failure(.hostFailure(let said)) = await plugin(set) { check(said == reason, "\(name): a plugin is told \(said)") } else { check(false, "\(name): a plugin gets statistics") }
    }
    let unclear = DCMPix(16000, twice)
    let empty = histogram(polygon(unclear))
    line.pix = unclear
    let flat = profile(line)
    check(empty.values.isEmpty && empty.window.histo.notice == ambiguous && drawn(empty.window.histo), "the histogram of an ambiguous image: \(empty.values)")
    check(flat.values.isEmpty && flat.window.plot.notice == ambiguous && drawn(flat.window.plot), "the profile of an ambiguous image: \(flat.values)")
    line.mousePosMeasure = -1
    flat.window.plot.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    check(line.mousePosMeasure == -1, "a click in a profile without a line puts the ROI's cursor at \(line.mousePosMeasure)")

    // Without a mapping, what the pixels give, bit by bit.
    let plain = images(false), first = pixels(polygon(), plain[0])
    let same = ViewerROIEnhancement.measurement(of: ViewerController(plain.map { [$0] }, polygon()))
    let samples = same.curves.first?.samples ?? []
    check(same.unit == "BQML" && samples.map(\.count) == Array(repeating: first.count, count: 3) && zip(samples, plain).allSatisfy {
        let values = pixels(polygon(), $1)
        return $0.min == Double(values.min()!) && $0.max == Double(values.max()!) && $0.mean == Double(Float(mean(values)))
    }, "without a mapping the curve is \(samples)")
    let bars = histogram(polygon(plain[0]))
    check(bars.values == first && bars.window.histo.exact == nil && bars.window.histo.notice == nil && bars.window.window?.title == "Histogram of 'Oval 1' ROI"
          && bars.window.binText.stringValue == "375", "without a mapping the histogram is \(bars.values), \(bars.window.binText.stringValue)")
    line.pix = plain[0]
    let trace = profile(line)
    check(trace.values == pixels(line, plain[0], line: true) && trace.window.plot.valueText?(trace.values[0]) == "\(Int(trace.values[0]))" && !trace.window.plot.hasGaps
          && trace.window.minY.floatValue == trace.values.min(), "without a mapping the profile is \(trace.values)")
    // The pixels of a PET turned into SUV, of an ADC in mm2/s, and of a CT.
    for (scale, least, greatest, span) in [(Float(0.1), "2.4", "3.1", "0.7"), (0.0001, "0.0024", "0.0031", "0.0007"), (100, "2400", "3100", "700")] {
        let small = DCMPix(0, [])
        small.checkLoad()
        for i in 0..<64 { small.horos_fImage![i] = Float(i) * scale }
        (small.fullwl, small.fullww) = (31.5 * scale, 63 * scale)
        let bars = histogram(polygon(small)).window, view = bars.histo!
        let counts = Array(UnsafeBufferPointer(start: stored(view, "dataArray") as! UnsafeMutablePointer<Float>?, count: 512))
        check(counts.max() == 1 && counts.reduce(0, +) == Float(pixels(polygon(), small).count), "\(greatest): the bars of the histogram are \(counts.filter { $0 != 0 })")
        check(scale == 100 ? view.exact == nil : view.exact.map { $0.lower == 0 && abs($0.upper - 63 * scale) < 1e-6 && $0.scale.isEmpty } == true,
              "\(greatest): the histogram spans \(String(describing: view.exact))")
        view.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        check(drawn(view), "\(greatest): the histogram is not drawn")
        line.pix = small
        let shown = profile(line).window
        check([shown.minY, shown.maxY, shown.sizeT].map { $0!.stringValue } == [least, greatest, span] && shown.plot.valueText?(24 * scale) == least,
              "\(greatest): the profile shows \([shown.minY, shown.maxY, shown.sizeT].map { $0!.stringValue }), \(shown.plot.valueText?(24 * scale) ?? "")")
    }

    let whole = volume(plain), all = plain.flatMap { pixels(polygon(), $0) }
    let expectedVolume = ROIVolumeJob.statistics(of: all)
    check((whole["mean"] as? NSNumber) == NSNumber(value: expectedVolume.mean) && (whole["total"] as? NSNumber) == NSNumber(value: expectedVolume.total)
          && whole["unit"] == nil && !ROIVolumeText(name: nil, data: whole) { $0 }.all.contains("ml"), "without a mapping the volume is \(whole)")
    if case .success(let s) = await plugin(plain) {
        check(near(s.mean, mean(all)) && s.voxelCount == all.count && near(s.volume, Double(all.count) * 30), "without a mapping a plugin gets \(s)")
    } else { check(false, "without a mapping a plugin is refused") }
}
await run()
print(failures == 0 ? "PASS: the curves, the histogram, the profile, the volume and volumeStatistics measure what the label shows" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

doubles = DOUBLES
for key, text in {
    'ROI': member('ROI+Geometry', 'final func measuredValues() -> '),
    'PLANE': member('DCMPix', 'final var quantitativePlane: QuantitativeFrame? {').replace('@nonobjc ', ''),
    'ADAPTER': member('IsiXViewerAdapter', 'func volumeStatistics(of ids: ')
    + member('IsiXViewerAdapter', 'private static func pluginStatistics('),
    'VOLUME': member('ViewerROIVolume', 'static func statistics(of measured: '),
    'TEXT': member('ROIVolumeController', 'struct ROIVolumeText {'),
}.items():
    doubles = doubles.replace(f'@@{key}@@\n', text)

with tempfile.TemporaryDirectory(prefix='horos-mapped-measures-') as tmp:
    folder = Path(tmp)
    target, flags = ['-target', 'arm64-apple-macos15.0'], []
    for module in ('IsiXImaging', 'IsiXROI'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    (folder / 'Doubles.swift').write_text(doubles, encoding='utf-8')
    (folder / 'main.swift').write_text(MAIN, encoding='utf-8')
    files = [folder / 'Doubles.swift', folder / 'main.swift']
    for name in ('DCMPix+ROIMeasure', 'HistogramWindow', 'HistoView', 'PlotWindow', 'PlotView', 'ROIEnhancement', 'ViewerController+ROIEnhancement'):
        # The preference the measures read is a double's.
        (folder / f'{name}.swift').write_text(read(name).replace('import IsiXPreferences\n', ''), encoding='utf-8')
        files.append(folder / f'{name}.swift')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', '-suppress-warnings', *target, *map(str, files),
                            *flags, '-o', str(folder / 'check')], capture_output=True, text=True, timeout=900)
    if built.returncode:
        sys.exit('FAIL: the measures do not compile over the doubles:\n' + built.stderr[-8000:])
    sys.exit(subprocess.run([str(folder / 'check'), '-AppleLocale', 'en_US'], timeout=120).returncode)
