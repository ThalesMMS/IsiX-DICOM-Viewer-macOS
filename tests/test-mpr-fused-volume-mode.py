#!/usr/bin/env python3
"""In an MPR, a fused series lies over the image, in volume mode and in the projections, and each of its times has its own values.

The ray caster gives each pixel of the fused series its colour and its opacity.
The picture handed to the plane's view had every pixel opaque, black where the
rays met nothing of the fused series: the view drew it over the image, which was
in memory and did not show.

The fused series is kept in 16 bits on a scale made for the range of its first
time: the larger values of a later one did not fit.

The view's own reading of the picture is compiled over a ray caster's image and
its bytes go through the tables and the blend of a 2D view (IsiXImaging); the
window's range, the view's fusion and its change of time are compiled over
stand-ins of the viewers and of the pipeline:
- the image shows through where the fused series has no opacity, and in
  proportion where it has some; the fusion's slider acts on it as in a projection;
- the fused series keeps the colours the ray caster gave it from its colour table,
  which the 2D view does not apply again; a series in colour, and a grey one, go
  through the view's table as they did;
- the picture of the image itself, and the colour picture of a projection, are
  opaque as they were;
- each time of the fused series holds its values, whether they rise, fall or go
  below the first's, in Bq/ml, in SUV and beyond 32000, and those of a time loaded
  after the window opened; the colours and opacities follow the scale;
- a first time of small values, as an early frame in kBq/ml, is not rounded to
  whole numbers by a later one of larger values;
- a series whose times share the first's range is not converted on another one.

In the projections (MIP, minimum, mean) over an image in colour, the picture of the
fused series held the colours of the ray caster. The plane shows it at the window
of its values, thousands for a PET, where a byte of colour or opacity is nothing:
- over an image in colour and over a grey one, the fused series is the same plane of
  values, and shows the same, at each time and wherever the slider is;
- the image in colour keeps its picture;
- a fused series in colour has its own colours over either image, and covers it only
  where it is;
- the volume mode, after a projection, has its colours and opacities.

What the ray caster does with a time of larger values in the same buffer is in
test-vtk-volume-view-adapter.py.

    python3 tests/test-mpr-fused-volume-mode.py [<git revision>]

A revision reads the view and the window from it: the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]


def source(name):
    path = 'Horos/Sources/' + name
    if len(sys.argv) > 1:
        return subprocess.run(['git', '-C', str(ROOT), 'show', sys.argv[1] + ':' + path], capture_output=True, check=True, text=True).stdout
    return (ROOT / path).read_text(encoding='utf-8')


def method(text, declaration, required=True):
    """A method, from its keyword to its closing brace, without attributes."""
    at = text.find(declaration)
    if at < 0:
        if required:
            sys.exit('FAIL: no %s; this test needs a new look' % declaration)
        return ''
    return '    ' + text[at:text.index('\n    }\n', at)] + '\n    }\n'


volume, capture, transfer, window = (source(name) for name in (
    'VRView+Volume.swift', 'VRView+Capture.swift', 'VRView+Transfer.swift', 'VRController.swift'))
constant = volume[volume.index('private let maxDynamicValue'):].split('\n', 1)[0]
members = ''.join([
    method(volume, 'func refreshBlendingScale()', required=False), method(volume, 'func setBlendingPixSource('), method(volume, 'func changeSource('),
    method(transfer, 'var blendingWindowBounds:'), method(transfer, 'func setBlendingWLWW('), method(transfer, 'func buildBlendingFunctions()', required=False),
    method(capture, 'func fullDepthImage('), method(capture, 'func prepareFullDepthCapture()'),
    method(capture, 'func captureFullDepthInMappers()'), method(capture, 'func restoreFullDepthCapture()')])
ranges = method(window, 'func computeMinMax()') + method(window, 'func readFusedRange()', required=False)
start = capture.index('enum VRFullDepthReadback {')
readback = capture[start:capture.index('\n}\n', start) + 3]

# The table the 2D view gives a fused colour picture, as its snapshot chooses it.
snapshot = source('DCMView+PlanarSnapshot.swift')
start = snapshot.index('Data(', snapshot.index('snapshot["colourTable"] = ')) + len('Data(')
depth, end = 1, start
while depth:
    depth += {'(': 1, ')': -1}.get(snapshot[end], 0)
    end += 1
choice = snapshot[start:end - 1]

PROGRAM = r'''
import Accelerate
import Foundation
import IsiXImaging

CONSTANT
READBACK

struct IsiXVTKScalarRange { var start: Float, end: Float }
struct ImageInfo {
    var sampleDistance = 1.0, inUseSize: (Int32, Int32) = (0, 1), memorySize: (Int32, Int32) = (0, 1)
    var hasReadablePlane: Bool { true }
}
final class DCMPix: NSObject {
    var hasItsColours = false, isRGB = false, suvConverted = false, seriesValuesAreWhole = true
    var minValueOfSeries: Float = 0, maxValueOfSeries: Float = 0
    let sliceInterval = 1.0, sliceThickness = 1.0, pixelSpacingX = 1.0, pixelSpacingY = 1.0, originX = 0.0, originY = 0.0, originZ = 0.0
    let pwidth = 2, pheight = 1, wl: Float = 50, ww: Float = 100
    func orientation(_ cosines: UnsafeMutablePointer<Float>) {}
}
/// A series: at each time, its smallest and its largest value.
final class ViewerController {
    var lists: [NSMutableArray] = [], volumes: [UnsafeMutablePointer<Float>] = []
    init(_ times: [(Float, Float)], suv: Bool = false) { for time in times { add(time, suv: suv) } }
    func add(_ time: (Float, Float), suv: Bool) {
        let pix = DCMPix(), voxels = UnsafeMutablePointer<Float>.allocate(capacity: 2)
        (pix.minValueOfSeries, pix.maxValueOfSeries, pix.suvConverted) = (time.0, time.1, suv)
        (voxels[0], voxels[1]) = time
        lists.append(NSMutableArray(object: pix)); volumes.append(voxels)
    }
    func maxMovieIndex() -> Int16 { Int16(lists.count) }
    func pixList() -> NSMutableArray! { lists[0] }
    func pixList(_ time: Int) -> NSMutableArray! { lists[time % lists.count] }
    func volumePtr() -> UnsafeMutablePointer<Float>! { volumes[0] }
    func volumePtr(_ time: Int) -> UnsafeMutablePointer<Float>! { volumes[time % volumes.count] }
    func modality() -> String { "PT" }
    func recomputePixMinMax() {}
}
enum FourDSeriesGuard { static func fusionOverlayIndex(hostTime: Int, hostCount: Int, overlayCount: Int) -> Int { hostTime % overlayCount } }
enum MPROpenGeometry { static func shouldPresentHighDynamicPrompt(duringHiddenInit: Bool) -> Bool { false } }
enum HighDynamicRangePolicy { static func shouldClip() -> Bool { false } }
enum BrowserController {
    nonisolated(unsafe) static var conversions = 0
    /// (value - offset) / scale, saturated, as vImage converts to 16 bits.
    static func multiThreadedImageConvert(_ what: String, _ from: UnsafeMutablePointer<vImage_Buffer>, _ to: UnsafeMutablePointer<vImage_Buffer>, _ offset: Float, _ scale: Float) {
        conversions += 1
        vImageConvert_FTo16U(from, to, offset, scale, 0)
    }
}
final class Pipeline {
    /// What each ray caster has: in a full-depth capture, the value in the fourth word.
    var captured: [UInt16] = [], volumeCaptures = false, fusedCaptures = false
    var words: [UInt16] = [], width = 0, opacity = (0.0, 0.0), colour = (0.0, 0.0)
    let hasVolumeMapper = true, hasBlendingMapper = true, hasBlendingVolume = false
    func rayCastImageInfoFused(_ fused: Bool) -> ImageInfo { ImageInfo(inUseSize: (Int32(width), 1), memorySize: (Int32(width), 1)) }
    func rayCastImageFused(_ fused: Bool) -> UnsafeMutablePointer<UInt16>? {
        let words = (fused ? fusedCaptures : volumeCaptures) && !captured.isEmpty ? captured : words
        let image = UnsafeMutablePointer<UInt16>.allocate(capacity: words.count)
        image.initialize(from: words, count: words.count)
        return image
    }
    func setImportVoxels(_ voxels: UnsafeMutableRawPointer) {}
    func updateImport() throws {}
    func discardVolumeMapper() {}
    func attachVolumeMapper() {}
    func setBlendingImportVoxels(_ voxels: UnsafeMutableRawPointer) {}
    func updateBlendingImport() {}
    func discardBlendingMapper() { fusedCaptures = false }
    func prepareFullDepth(with range: IsiXVTKScalarRange, blendingRange: IsiXVTKScalarRange, preparingVolume: Bool, volume: inout ObjCBool) {
        (volumeCaptures, fusedCaptures, volume) = (true, true, true)
    }
    func prepareFusedFullDepth(with range: IsiXVTKScalarRange, preparingVolume: Bool) { fusedCaptures = true }
    func restoreFullDepth(preparingVolume: Bool, volume: inout ObjCBool) { (volumeCaptures, fusedCaptures, volume) = (false, false, true) }
    func buildBlendingOpacity(fromTable: UnsafePointer<Double>, start: Double, end: Double) { opacity = (start, end) }
    func buildBlendingColour(fromTable: UnsafePointer<Double>, start: Double, end: Double) { colour = (start, end) }
    func fuseVoxels(_ voxels: UnsafeMutableRawPointer, rgb: Bool, width: Int, height: Int, depth: Int, spacingX: Double, y: Double, z: Double) throws {}
    func makeBlendingPropertyRGB(_ rgb: Bool) {}
    func makeBlendingVolume() {}
    func finishFusion(withCosines: UnsafeMutablePointer<Float>, factor: Float, originX: Double, y: Double, z: Double) throws {}
    func releaseFusion() {}
}
struct Projected { let values: Data, width: Int, height: Int }
final class VRView {
    unowned let window: VRController
    var horos_controller: VRController? { window }
    let horos_vtk = Pipeline(), horos_isRGB = false, horosIsHiddenRenderer = true, horos_factor: Float = 1
    var renderingMode = 0, horos_firstObject: DCMPix? = DCMPix(), horosProjectedValues: Projected?
    var horos_data: UnsafeMutablePointer<Float>?, horos_data8: UnsafeMutablePointer<CChar>? = .allocate(capacity: 4), horos_data8IsCurrent = false
    let horos_srcf = UnsafeMutablePointer<vImage_Buffer>.allocate(capacity: 1)
    let horos_blendingSrcf = UnsafeMutablePointer<vImage_Buffer>.allocate(capacity: 1), horos_blendingDst8 = UnsafeMutablePointer<vImage_Buffer>.allocate(capacity: 1)
    let horos_blendingcosines = UnsafeMutablePointer<Float>.allocate(capacity: 9)
    let horos_alpha = UnsafeMutablePointer<Double>.allocate(capacity: 256), horos_blendingtable = UnsafeMutablePointer<Double>.allocate(capacity: 768)
    var horos_blendingController: ViewerController?, horos_blendingPixList: NSMutableArray?, horos_blendingFirstObject: DCMPix?
    var horos_blendingData: UnsafeMutablePointer<Float>?, horos_blendingData8: UnsafeMutablePointer<CChar>?
    var horos_isBlendingRGB = false, horos_blendingNeedToFlip = false, horos_blendingWl: Float = 0, horos_blendingWw: Float = 0
    let horos_valueFactor: Float = 1, horos_OFFSET16: Float = 0
    var horos_blendingValueFactor: Float = 1, horos_blendingOFFSET16: Float = 0, horos_blendingFactor: Float = 128
    var horosBlendingValueFactor: Float { horos_blendingValueFactor }
    var horosBlendingOffset: Float { horos_blendingOFFSET16 }
    var engine: Int32 = 0, horos_engine: Int32 = 0, lowResLODFactor: Float = 1, horos_fullDepthMode: Int32 = 0, needsDisplay = false
    var horos_volumeAwaitsCast = false, horos_fusedAwaitsCast = false, horos_fusedFullDepth = false, horos_fullDepthEngineCopy: Int32 = 0, minimumStep: Float = 0
    var horosFullDepthMode: Bool { horos_fullDepthMode != 0 }
    init(_ window: VRController) { self.window = window }
    func setLOD(_ value: Float) {}
    func instantiateEngine(_ engine: Int32) {}
    func setBlendingEngine(_ engine: Int) {}
    func setBlendingEngine(_ engine: Int, showWait: Bool) {}
    func setBlendingFactor(_ factor: Float) {}
    func setBlendingCLUT(_ r: UnsafeMutablePointer<UInt8>?, _ g: UnsafeMutablePointer<UInt8>?, _ b: UnsafeMutablePointer<UInt8>?) {}
    func render() {}
    func renderBlendedVolume() {}
    func horosWriteDirectPictureIntoImage() {}
MEMBERS
    func show(_ time: Int) {
        window.time = time
        changeSource(horos_data, previousLOD: 1, previousLowResLODFactor: 1)
        horos_fusedAwaitsCast = false; horos_volumeAwaitsCast = false
    }
    /// The values the 16 bits of the fused series stand for.
    var fusedValues: [Float] {
        UnsafeMutableRawPointer(horos_blendingData8!).withMemoryRebound(to: UInt16.self, capacity: 2) { words in
            (0..<2).map { Float(words[$0]) / horos_blendingValueFactor - horos_blendingOFFSET16 }
        }
    }
    func value(ofWord word: Double) -> Double { word / Double(horos_blendingValueFactor) - Double(horos_blendingOFFSET16) }
    func bytes(_ words: [UInt16], fused: Bool) -> [UInt8] {
        (horos_vtk.words, horos_vtk.width) = (words, words.count / 4)
        var w = 0, h = 0, colour: ObjCBool = false
        let picture = fullDepthImage(&w, &h, &colour, blendingView: fused)!
        precondition(colour.boolValue && w == words.count / 4)
        return Array(UnsafeRawBufferPointer(start: picture, count: words.count))
    }
}
final class VRController {
    static var computeMinMaxDepth = 0
    var time = 0, vrView: VRView!, blendingPixList: NSMutableArray?, blendingControllerStorage: ViewerController?, viewer2DStorage: ViewerController?
    let maxMovieIndex = 1, pixLists: [NSMutableArray?] = [nil], volumeData: [NSData?] = [nil], styleName: String? = "noNib"
    var minimumValueStorage: Float = 0, maximumValueStorage: Float = 100
    var blendingMinimumValueStorage: Float = 0, blendingMaximumValueStorage: Float = 0
    func readRange() -> Bool { true }
    func minimumValue() -> Float { minimumValueStorage }
    func maximumValue() -> Float { maximumValueStorage }
    func curMovieIndex() -> Int16 { Int16(time) }
    func movieFrames() -> Int { 4 }
    func blendingMinimumValue() -> Float { blendingMinimumValueStorage }
    func blendingMaximumValue() -> Float { blendingMaximumValueStorage }
RANGES
    init(_ fused: ViewerController) {
        (blendingControllerStorage, blendingPixList) = (fused, fused.pixList())
        computeMinMax()
        vrView = VRView(self)
        vrView.horos_data = .allocate(capacity: 2)
        vrView.setBlendingPixSource(fused)
        vrView.show(0)
    }
}

var failures = 0
func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL: " + message) } }

/// The table of a 2D view for a fused colour picture, over the fused series' colour table.
func tableOfView(_ pix: DCMPix, fused: Bool, _ colours: [[UInt8]], _ alpha: [UInt8]) -> [UInt8] {
    let redFactor: Float = 1, greenFactor: Float = 1, blueFactor: Float = 1
    return colours[0].withUnsafeBufferPointer { red in colours[1].withUnsafeBufferPointer { green in
        colours[2].withUnsafeBufferPointer { blue in alpha.withUnsafeBufferPointer { opacity in
            let r = red.baseAddress!, g = green.baseAddress!, b = blue.baseAddress!, alpha = opacity.baseAddress
            return CHOICE
        } } } }
}

// What a 2D view draws of an image pixel under ARGB bytes of a fused one, with the fusion's slider at `factor`.
func drawn(_ argb: [UInt8], over image: [Double], factor: Float) -> [[Double]] {
    var shown = [UInt8](repeating: 0, count: argb.count)
    argb.withUnsafeBytes { from in shown.withUnsafeMutableBytes { to in
        WindowRendering.colour(from.baseAddress!, into: to.baseAddress!, width: argb.count / 4, height: 1, table: WindowRendering.colourTable(level: 128, window: 256, table: nil))
    } }
    let same = (0..<256).map { UInt8($0) }, alpha = FusionBlend(mode: 0).alphaTable(alpha: factor)
    let table = PlanarPresentation.colourTable(red: same, green: same, blue: same, alpha: alpha, redFactor: 1, greenFactor: 1, blueFactor: 1)
    return stride(from: 0, to: shown.count, by: 4).map { i in
        let a = Double(table[Int(shown[i])]) / 255
        return (1...3).map { Double(shown[i + $0]) * a + image[$0 - 1] * (1 - a) }
    }
}
func close(_ a: [Double], _ b: [Double], _ within: Double = 3) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= within } }

let window = VRController(ViewerController([(0, 1000)]))
let view = window.vrView!, ct = [90.0, 90.0, 90.0]
// Rays that met nothing of the PET, a quarter, a half and a whole of it, red; the colours are times the opacity.
let opacities = [0.0, 0.25, 0.5, 1.0]
let rays = opacities.flatMap { [UInt16($0 * 32767), UInt16($0 * 32767 / 2), 0, UInt16($0 * 32767)] }
let shown = drawn(view.bytes(rays, fused: true), over: ct, factor: 0)
for (i, opacity) in opacities.enumerated() {
    let expected = [255 * opacity + 90 * (1 - opacity), 127.5 * opacity + 90 * (1 - opacity), 90 * (1 - opacity)]
    check(close(shown[i], expected), "with the PET \(opacity) opaque over the CT the plane shows \(shown[i].map { Int($0) }), not \(expected.map { Int($0) })")
}
let more = drawn(view.bytes(rays, fused: true), over: ct, factor: 128), less = drawn(view.bytes(rays, fused: true), over: ct, factor: -128)
check(close(more[0], ct) && close(less[0], ct), "the slider covers the CT where there is no PET")
check(more[1][0] > shown[1][0] + 10 && less[1][0] < shown[1][0] - 10, "the slider does not change how much of the PET shows")
// A PET table of black, red, orange, yellow and white: the orange of its middle stays orange.
do {
    var pet = [[UInt8]](repeating: [], count: 3)
    for i in 0..<256 {
        pet[0].append(UInt8(min(255, 2 * i)))
        pet[1].append(UInt8(max(0, min(255, 2 * i - 156))))
        pet[2].append(UInt8(max(0, 2 * i - 255)))
    }
    let orange: [UInt16] = [255 * 128 + 64, 98 * 128 + 64, 64, 32767], alpha = FusionBlend(mode: 0).alphaTable(alpha: 0)
    let picture = view.bytes(orange, fused: true)
    func colour(_ pix: DCMPix) -> [Int] {
        let table = tableOfView(pix, fused: true, pet, alpha)
        check(Array(table[0..<256]) == alpha, "the slider's opacities are not in the table")
        var shown: [Int] = []
        for channel in 1...3 { shown.append(Int(table[256 * channel + Int(picture[channel])])) }
        return shown
    }
    let ofGrey = DCMPix(), ofColour = DCMPix()
    (ofGrey.isRGB, ofGrey.hasItsColours, ofColour.isRGB) = (true, true, true)
    let kept = colour(ofGrey), tabled = colour(ofColour)
    check(abs(kept[0] - 255) <= 1 && abs(kept[1] - 98) <= 1 && kept[2] <= 1, "the ray caster's orange (255, 98, 0) shows as \(kept)")
    for i in 0..<3 { check(tabled[i] == Int(pet[i][Int(picture[i + 1])]), "a series in colour no longer goes through the view's table") }
}
var argb: [UInt8] = []
for i in 0..<opacities.count { argb += [255, UInt8(rays[4 * i] >> 7), UInt8(rays[4 * i + 1] >> 7), UInt8(rays[4 * i + 2] >> 7)] }
check(view.bytes(rays, fused: false) == argb, "the picture of the image itself changed")
view.renderingMode = 1
view.horos_firstObject!.isRGB = true
check(view.bytes(rays, fused: false) == argb, "the colour picture of a projection changed")

// The projections, over a grey image and over one in colour.
do {
    let times: [(Float, Float)] = [(0, 1000), (0, 3000)], base = [40.0, 60.0, 200.0]
    // The PET at its own window, 2500 / 5000, through a table of red to yellow and the slider's opacities.
    let red = [UInt8](repeating: 255, count: 256), green = (0..<256).map { UInt8($0) }, blue = [UInt8](repeating: 0, count: 256)
    func shown(_ picture: UnsafeMutablePointer<Float>, _ colour: Bool, _ factor: Float) -> [[Double]] {
        let alpha = FusionBlend(mode: 0).alphaTable(alpha: factor)
        var pixels: [[Double]] = []
        if colour {
            var bytes = [UInt8](repeating: 0, count: 8)
            WindowRendering.colour(picture, into: &bytes, width: 2, height: 1, table: WindowRendering.colourTable(level: 2500, window: 5000, table: nil))
            for i in 0..<2 {
                let a = Double(alpha[Int(bytes[4 * i])]) / 255
                pixels.append((0..<3).map { c in Double(bytes[4 * i + 1 + c]) * a + base[c] * (1 - a) })
            }
        } else {
            for i in 0..<2 {
                let index = Int(max(0, min(255, picture[i] * 255 / 5000))), a = Double(alpha[index]) / 255
                let own = [Double(red[index]), Double(green[index]), Double(blue[index])]
                pixels.append((0..<3).map { c in own[c] * a + base[c] * (1 - a) })
            }
        }
        return pixels
    }
    for mode in 1...3 {
        var overGrey: [[[Double]]] = []
        for inColour in [false, true] {
            let name = "mode \(mode) over an image " + (inColour ? "in colour" : "of values")
            let window = VRController(ViewerController(times)), view = window.vrView!
            view.horos_firstObject!.isRGB = inColour
            view.renderingMode = mode
            view.prepareFullDepthCapture()
            var all: [[[Double]]] = []
            // The capture is asked for once: a change of time makes the ray caster anew.
            for time in [0, 1, 0] {
                view.show(time)
                let value = UInt16((times[time].1 + view.horos_blendingOFFSET16) * view.horos_blendingValueFactor)
                (view.horos_vtk.words, view.horos_vtk.captured, view.horos_vtk.width) = ([0, 0, 0, 0, 20000, 8000, 0, 20000], [0, 0, 0, 0, 1, 1, 0, value], 2)
                var w = 0, h = 0, colour: ObjCBool = false
                let picture = view.fullDepthImage(&w, &h, &colour, blendingView: true)!
                check(!colour.boolValue, "\(name): the fused series is a picture of colours, not of values")
                if !colour.boolValue { check(picture[0] == 0 && abs(picture[1] - times[time].1) < 1, "\(name): time \(time) holds \(picture[1]), not \(times[time].1)") }
                for factor: Float in [-128, 0, 128] { all.append(shown(picture, colour.boolValue, factor)) }
                if inColour {
                    let own = view.fullDepthImage(&w, &h, &colour, blendingView: false)!
                    let bytes = UnsafeRawBufferPointer(start: own, count: 8).map { Int($0) }
                    check(colour.boolValue && bytes == [255, 0, 0, 0, 255, 156, 62, 0], "\(name): the image itself became \(bytes)")
                }
            }
            check(all[4][1] != base && all[4][0] == base, "\(name): the fused series at its middle shows \(all[4][1].map { Int($0) }), the image being \(base.map { Int($0) })")
            if inColour { check(all == overGrey, "\(name): the fused series does not show as over an image of values") } else { overGrey = all }
            // Back to the volume mode.
            view.renderingMode = 0
            view.restoreFullDepthCapture()
            var w = 0, h = 0, colour: ObjCBool = false
            _ = view.fullDepthImage(&w, &h, &colour, blendingView: true)
            check(colour.boolValue && !view.horos_vtk.fusedCaptures, "\(name): the volume mode after it has no colours")
        }
    }
    // A fused series in colour: the same picture of its colours over either image.
    for mode in 1...3 {
        for inColour in [false, true] {
            let name = "mode \(mode) over an image " + (inColour ? "in colour" : "of values")
            let window = VRController(ViewerController(times)), view = window.vrView!
            (view.horos_firstObject!.isRGB, view.horos_isBlendingRGB, view.renderingMode) = (inColour, true, mode)
            view.prepareFullDepthCapture()
            // A ray that missed it, and one that met (200, 90, 0).
            (view.horos_vtk.words, view.horos_vtk.width) = ([0, 0, 0, 0, 25700, 11565, 0, 32767], 2)
            var w = 0, h = 0, colour: ObjCBool = false
            let picture = view.fullDepthImage(&w, &h, &colour, blendingView: true)!
            let bytes = UnsafeRawBufferPointer(start: picture, count: 8).map { Int($0) }
            check(colour.boolValue && bytes == [0, 0, 0, 0, 96, 200, 90, 0], "\(name): a fused series in colour is \(colour.boolValue ? "colours" : "values"), \(bytes)")
            check(view.horos_vtk.fusedCaptures, "\(name): the ray caster of a fused series in colour is not in the capture")
        }
    }
}

// The values of each time.
let series: [(String, [(Float, Float)], Bool)] = [
    ("Bq/ml that rise", [(0, 1000), (0, 2000), (0, 3000), (0, 4000)], false), ("Bq/ml that fall", [(0, 4000), (0, 3000), (0, 2000), (0, 1000)], false),
    ("large Bq/ml that rise", [(0, 40000), (0, 80000), (0, 160000), (0, 320000)], false), ("SUV that rise", [(0, 2), (0, 5), (0, 9), (0, 21)], true),
    ("ratios that rise", [(0, 1), (0, 4), (0, 9), (0, 16)], false), ("values that go below the first", [(-10, 500), (-300, 500), (-800, 400), (-1000, 900)], false)]
for (name, times, suv) in series {
    let fused = ViewerController(times, suv: suv), window = VRController(fused), view = window.vrView!
    func verify(_ time: Int, _ expected: (Float, Float), _ what: String) {
        view.show(time)
        let read = view.fusedValues, step = 1.01 / view.horos_blendingValueFactor
        check(abs(read[0] - expected.0) <= step && abs(read[1] - expected.1) <= step, "\(name): \(what) holds \(read), not \([expected.0, expected.1])")
    }
    for time in [1, 2, 3, 0, 2] { verify(time, times[time], "time \(time)") }
    // A time loaded after the window opened, shown at once.
    let late = (times[0].0 * 2, times.map { $0.1 }.max()! * 5)
    view.setBlendingWLWW(times[3].1 / 2, times[3].1)
    fused.add(late, suv: suv)
    verify(4, late, "a time loaded later")
    for bounds in [view.horos_vtk.opacity, view.horos_vtk.colour] {
        check(abs(view.value(ofWord: bounds.0)) < 0.01 * Double(times[3].1) && abs(view.value(ofWord: bounds.1) / Double(times[3].1) - 1) < 0.01,
              "\(name): after a time loaded later the colours go from \(view.value(ofWord: bounds.0)) to \(view.value(ofWord: bounds.1)), not from 0 to \(times[3].1)")
    }
    verify(1, times[1], "time 1, after a time loaded later,")
}
// A first time of fractions, and later ones past 50: every time keeps the steps of a scale made for the range.
do {
    let fused = ViewerController([(0, 0.4), (0, 40), (0, 61.3)]), window = VRController(fused), view = window.vrView!
    for (time, largest) in [(0, Float(0.4)), (1, 40), (2, 61.3), (0, 0.4)] {
        view.show(time)
        check(abs(view.fusedValues[1] - largest) < 0.01, "kBq/ml that rise: \(largest), at time \(time), is \(view.fusedValues[1]) in the 16 bits")
    }
}
// Times within the first's range: on the first's scale, converted once a time, as before.
do {
    let window = VRController(ViewerController([(0, 1000), (0, 900), (0, 1000), (0, 800)])), view = window.vrView!
    let scale = (view.horos_blendingValueFactor, view.horos_blendingOFFSET16)
    BrowserController.conversions = 0
    for time in [1, 2, 3, 0] { view.show(time) }
    check(scale == (1, 0) && scale == (view.horos_blendingValueFactor, view.horos_blendingOFFSET16) && BrowserController.conversions == 4,
          "a series within the first time's range is on the scale \(scale), converted \(BrowserController.conversions) times in 4")
}
if failures == 0 { print("PASS: over an image in colour the projections show the fused series as over any other; in volume mode the fused series lies over the image with its own opacity and colours, and each of its times has its own values") }
exit(failures == 0 ? 0 : 1)
'''

program = PROGRAM
for name, text in (('CONSTANT', constant), ('READBACK', readback), ('MEMBERS\n', members), ('RANGES\n', ranges), ('CHOICE', choice)):
    program = program.replace(name, text, 1)
with tempfile.TemporaryDirectory(prefix='horos-mpr-fused-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(program)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *isix_modules.module_flags('IsiXImaging', folder / 'modules'),
                            str(folder / 'main.swift'), '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the view does not compile over the stand-ins:\n' + built.stderr[-5000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
