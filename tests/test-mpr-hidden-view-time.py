#!/usr/bin/env python3
"""A change of time prepares nothing in the hidden 3D view of an MPR, and what reads that view gets the time shown.

The 3D MPR and the curved MPR keep a VRView in a window that is never shown.
At each time of a 4D series it prepared its whole volume twice on the main
thread, the first time from the 16 bits of the former time, and cast it for a
frame nobody saw: the player showed about one image a second.

The view's own methods are compiled as the sources have them, over a pipeline
that notes each preparation of the volume and the time it reads:
- a change of time followed by the display pass of the window converts and
  prepares nothing, with the full-depth capture on or off, alone or fused;
- each reader (a cast of the volume or of the fused series, the picture in full
  depth, the raw pixels in 16 and in 8 bits, the best rendering of an export,
  and the handles a plugin takes) then gets the time shown, prepared once;
- voxels written over in place are read again;
- a view that outlives its controller reads no more of the volume, which went
  with it, whatever time was left to convert;
- the view of a volume rendering window is drawn at each time, as before.

    python3 tests/test-mpr-hidden-view-time.py [<git revision>]

A revision reads the view from it: the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def source(name):
    path = 'Horos/Sources/' + name
    if len(sys.argv) > 1:
        return subprocess.run(['git', '-C', str(ROOT), 'show', sys.argv[1] + ':' + path], capture_output=True, check=True, text=True).stdout
    return (ROOT / path).read_text(encoding='utf-8')


def method(text, declaration, required=True):
    """A member of the class or of an extension, from its keyword to its closing brace, without attributes."""
    at = text.find(declaration)
    if at < 0:
        if required:
            sys.exit('FAIL: no %s; this test needs a new look' % declaration)
        return ''
    line = text[at:text.index('\n', at)]
    if line.endswith('}'):
        return '    ' + line + '\n'
    return '    ' + text[at:text.index('\n    }\n', at)] + '\n    }\n'


volume, render, capture, engine, view = (source(name) for name in (
    'VRView+Volume.swift', 'VRView+Render.swift', 'VRView+Capture.swift', 'VRView+Engine.swift', 'VRView.swift'))
members = ''.join([
    method(volume, 'func showMovieFrame('), method(volume, 'func movieChangeSource(_ volumeData: UnsafeMutablePointer<Float>!, showWait: Bool)'),
    method(volume, 'func changeSource('), method(volume, 'func horosEnsureData8()'),
    method(volume, 'func prepareHiddenVolumeForHandle()', required=False),
    method(render, 'var horosIsHiddenRenderer: Bool', required=False), method(render, 'func drawHiddenFrame()', required=False),
    method(render, 'func render()'), method(render, 'func renderBlendedVolume()'), method(render, 'func updateLayer()'),
    method(render, 'func renderer()'), method(render, 'func renderWindow()'),
    method(capture, 'func prepareFullDepthCapture()'), method(capture, 'func captureFullDepthInMappers()'),
    method(capture, 'func restoreFullDepthCapture()'), method(capture, 'func hasFullDepthPicture()'),
    method(capture, 'func fullDepthImage('), method(capture, 'func capturePixels('),
    method(capture, 'func getRawPixels(_ width: UnsafeMutablePointer<Int>!, _ height: UnsafeMutablePointer<Int>!, _ spp: UnsafeMutablePointer<Int>!,\n                              _ bpp'),
    method(engine, 'func renderImage(withBestQuality best: Bool, waitDialog wait: Bool, display: Bool)'),
    method(view, 'func mapper()'), method(view, 'func volume()'), method(view, 'func data8()'),
])
start = capture.index('enum VRFullDepthReadback {')
readback = capture[start:capture.index('\n}\n', start) + 3]

PROGRAM = r'''
import Accelerate
import AppKit

READBACK

struct IsiXVTKScalarRange { var start: Float, end: Float }
struct Buffer { var data: UnsafeMutableRawPointer? }
struct ImageInfo {
    var sampleDistance = 1.0, inUseSize = (Int32(1), Int32(1)), memorySize = (Int32(1), Int32(1)), hasReadablePlane = false
}

/// A volume's importer and ray caster, as VTK keeps them: a cast prepares the
/// volume it was given when it changed since the last preparation, and a new
/// ray caster has prepared, and drawn, nothing.
final class Caster {
    var voxels: UnsafeMutableRawPointer?, colour = false, changed = true, prepared: Float?, picture: Float?
    var reads: [Float] = []
    /// The first voxel VTK reaches: of the 16-bit copy, or of an RGB volume.
    var shown: Float { colour ? voxels!.load(as: Float.self) : Float(voxels!.load(as: UInt16.self)) }
    func prepare() { if changed || prepared == nil { prepared = shown; reads.append(shown); changed = false } }
    func replace() { (prepared, picture) = (nil, nil) }
}
final class IsiXVTKVolumeView {
    nonisolated(unsafe) static var volumeRenderingSuppressed = false
    let main = Caster(), fused = Caster()
    var hasFusion = false, draws = true, frames = 0, frame: Float?
    var hook: (Bool) -> Void = { _ in }
    var hasVolumeMapper: Bool { true }
    var hasBlendingMapper: Bool { hasFusion }
    private func cast(_ caster: Caster, _ isFused: Bool) { hook(isFused); caster.prepare(); caster.picture = caster.prepared }
    func castVolumeImageFused(_ isFused: Bool) { draws = false; if !isFused || hasFusion { cast(isFused ? fused : main, isFused) } }
    func renderWindow() { frames += 1; if draws { cast(main, false); if hasFusion { cast(fused, true) }; frame = main.picture } }
    func setRendererDraws(_ on: Bool) { draws = on }
    func setImportVoxels(_ voxels: UnsafeMutableRawPointer) { main.voxels = voxels; main.changed = true }
    func updateImport() throws {}
    func markImportModified() { main.changed = true }
    func discardVolumeMapper() { main.replace() }
    func attachVolumeMapper() {}
    func setBlendingImportVoxels(_ voxels: UnsafeMutableRawPointer) { fused.voxels = voxels; fused.changed = true }
    func updateBlendingImport() {}
    func discardBlendingMapper() { fused.replace() }
    func prepareFullDepth(with range: IsiXVTKScalarRange, blendingRange: IsiXVTKScalarRange, preparingVolume: Bool = true, volume: inout ObjCBool) {
        if preparingVolume { main.changed = true; main.prepare(); if hasFusion { fused.changed = true; fused.prepare() } }
        volume = true
    }
    func prepareFusedFullDepth(with range: IsiXVTKScalarRange, preparingVolume: Bool) {
        if preparingVolume { fused.changed = true; fused.prepare() }
    }
    func restoreFullDepth(preparingVolume: Bool = true, volume: inout ObjCBool) {
        if preparingVolume { main.changed = true; main.prepare(); if hasFusion { fused.changed = true; fused.prepare() } }
        volume = true
    }
    func restoreFullDepth(_ volume: inout ObjCBool) { restoreFullDepth(volume: &volume) }
    func rayCastImageInfoFused(_ isFused: Bool) -> ImageInfo { ImageInfo(hasReadablePlane: (isFused ? fused : main).picture != nil) }
    /// One pixel, its value in the fourth word.
    func rayCastImageFused(_ isFused: Bool) -> UnsafeMutablePointer<UInt16>? {
        guard let value = (isFused ? fused : main).picture else { return nil }
        let words = UnsafeMutablePointer<UInt16>.allocate(capacity: 4)
        words.initialize(repeating: UInt16(value), count: 4)
        return words
    }
    var mapperHandle: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: 8) }
    var volumeHandle: UnsafeMutableRawPointer? { mapperHandle }
    var rendererHandle: UnsafeMutableRawPointer? { mapperHandle }
    var renderWindowHandle: UnsafeMutableRawPointer? { mapperHandle }
    func mapperHandleCreatingIfNeeded() -> UnsafeMutableRawPointer? { mapperHandle }
    func hideCropBox() {}
    func removeOutline() {}
    func showCornerText(_ on: Bool) {}
    func setVolumeMinimumImageSampleDistance(_ v: Float) {}
    func setVolumeSampleDistance(_ v: Float) {}
    func setBlendingMinimumImageSampleDistance(_ v: Float) {}
    func setBlendingSampleDistance(_ v: Float) {}
}

/// A series whose first voxel at a time is ten times the time, plus `base`.
final class ViewerController {
    let times: [UnsafeMutablePointer<Float>]
    init(base: Float) {
        times = (0..<4).map { let voxel = UnsafeMutablePointer<Float>.allocate(capacity: 1); voxel.pointee = Float($0 * 10) + base; return voxel }
    }
    func maxMovieIndex() -> Int16 { 4 }
    func volumePtr(_ time: Int) -> UnsafeMutablePointer<Float>? { times[time] }
}
enum FourDSeriesGuard { static func fusionOverlayIndex(hostTime: Int, hostCount: Int, overlayCount: Int) -> Int { hostTime } }
enum BrowserController {
    nonisolated(unsafe) static var conversions = 0
    static func multiThreadedImageConvert(_ what: String, _ from: UnsafeMutablePointer<Buffer>, _ to: UnsafeMutablePointer<Buffer>, _ offset: Float, _ scale: Float) {
        conversions += 1
        to.pointee.data!.storeBytes(of: UInt16(from.pointee.data!.load(as: Float.self)), as: UInt16.self)
    }
}
final class WaitRendering {
    init?(_ text: String) {}
    func start() {}
    func end() {}
    func close() {}
    func setCancel(_ on: Bool) {}
}
struct Slice { let isRGB: Bool, seriesValuesAreWhole = true }
final class VRController {
    let kind: String
    var time = 0
    init(_ kind: String) { self.kind = kind }
    func style() -> String! { kind }
    func curMovieIndex() -> Int16 { Int16(time) }
    func movieFrames() -> Int { 4 }
    func minimumValue() -> Float { 0 }
    func maximumValue() -> Float { 100 }
    func blendingMinimumValue() -> Float { 0 }
    func blendingMaximumValue() -> Float { 100 }
    func horosVolumeMetalRelease() {}
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ name: String) {}
final class Cinematic { var capturing = false; func invalidate() {} }
struct Shadows { func prepareCapture(in view: VRView) -> Bool { true } }
struct Projected { let values: Data, width: Int, height: Int }
struct Key { static let bestRendering = 0 }
typealias VolumeRenderingPreferences = Key
struct Graph { let preferences: [Float] = [1] }
func buffer(_ data: UnsafeMutableRawPointer? = nil) -> UnsafeMutablePointer<Buffer> {
    let made = UnsafeMutablePointer<Buffer>.allocate(capacity: 1)
    made.initialize(to: Buffer(data: data))
    return made
}

class HostView {
    func updateLayer() {}
    func renderer() -> UnsafeMutableRawPointer? { nil }
    func renderWindow() -> UnsafeMutableRawPointer? { nil }
}
final class VRView {
    nonisolated(unsafe) static var horos_drawLock: NSRecursiveLock?
    let horos_controller: VRController?, series: ViewerController, horos_vtk = IsiXVTKVolumeView()
    let horos_isRGB: Bool, horos_isBlendingRGB = false, horosCanDrawFrame = true, processGraph = Graph(), bounds = NSRect.zero
    let horos_firstObject: Slice?, renderingMode = 1, cinematic: Cinematic? = nil, volumeShadows = Shadows()
    var horos_data: UnsafeMutablePointer<Float>?, horos_data8: UnsafeMutablePointer<CChar>? = .allocate(capacity: 2), horos_data8IsCurrent = false
    let horos_srcf = buffer(), horos_dst8: UnsafeMutablePointer<Buffer>, horos_blendingSrcf = buffer(), horos_blendingDst8: UnsafeMutablePointer<Buffer>
    var horos_blendingController: ViewerController?, horos_blendingData: UnsafeMutablePointer<Float>?
    var horos_blendingData8: UnsafeMutablePointer<CChar>? = .allocate(capacity: 2)
    let horos_valueFactor: Float = 1, horos_OFFSET16: Float = 0, horos_blendingValueFactor: Float = 1, horos_blendingOFFSET16: Float = 0
    let horosBlendingValueFactor: Float = 1, horosBlendingOffset: Float = 0
    var engine: Int32, horos_engine: Int32, horos_fullDepthEngineCopy: Int32 = 0, horos_fullDepthMode: Int32 = 0, minimumStep = 0
    var horosFullDepthMode: Bool { horos_fullDepthMode != 0 }
    var horos_fusedFullDepth = false
    var lowResLODFactor: Float = 1, horos_LOD: Float = 2, needsDisplay = false, horos_firstTime = true, horosProjectedValues: Projected?
    var horos_volumeAwaitsCast = false, horos_fusedAwaitsCast = false, horos_controllerReleased = false
    var horos_splash: WaitRendering?, horos_projectionMode: Int32 = 0, horos_noWaitDialog = false, horos_bestRenderingWasGenerated = false

    init(_ kind: String, colour: Bool = false, fusion: ViewerController? = nil) {
        horos_controller = VRController(kind); series = ViewerController(base: 1); horos_isRGB = colour
        horos_firstObject = Slice(isRGB: colour)
        horos_engine = kind == "noNib" ? 0 : 2; engine = horos_engine
        horos_dst8 = buffer(horos_data8); horos_blendingDst8 = buffer(horos_blendingData8)
        horos_vtk.hook = { [unowned self] _ in self.horosEnsureData8() }
        horos_vtk.main.colour = colour
        horos_blendingController = fusion; horos_vtk.hasFusion = fusion != nil
        showMovieFrame(series.times[0])
        display()
        forget()
    }
    func forget() { horos_vtk.main.reads = []; horos_vtk.fused.reads = []; horos_vtk.frames = 0; BrowserController.conversions = 0 }
    /// The window's display pass.
    func displayIfNeeded() { if needsDisplay { display() } }
    func display() { needsDisplay = false; updateLayer() }
    func draw(_ rect: NSRect) { horos_firstTime = false; horos_vtk.renderWindow() }
    func horosRenderFrame() -> Bool { horos_vtk.renderWindow(); return true }
    func prepareRenderWindow() -> Bool { true }
    func invalidateOvalStatistics() {}
    func refreshBlendingScale() -> Bool { false }
    func buildBlendingFunctions() {}
    func applyMovieRangeGuardTo16BitVolume() {}
    func horosWriteDirectPictureIntoImage() {}
    func setLOD(_ value: Float) { needsDisplay = true }
    func instantiateEngine(_ engine: Int32) { needsDisplay = true }
    func setBlendingEngine(_ engine: Int, showWait: Bool) { display() }
    func rawPixels(_ width: UnsafeMutablePointer<Int>, _ height: UnsafeMutablePointer<Int>, _ spp: UnsafeMutablePointer<Int>, _ bpp: UnsafeMutablePointer<Int>,
                   _ force8bits: Bool, _ offset: UnsafeMutablePointer<Int32>?, _ isSigned: UnsafeMutablePointer<ObjCBool>?,
                   _ sampleSlope: UnsafeMutablePointer<Float>?) -> UnsafeMutablePointer<UInt8>? {
        guard let value = force8bits ? horos_vtk.frame : picture() else { return nil }
        let pixel = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        pixel.pointee = UInt8(value)
        return pixel
    }
MEMBERS
    /// The player shows a time, the MPR sets the capture as its mode has it, and the window displays.
    func show(_ time: Int, projection: Bool) {
        horos_controller!.time = time
        showMovieFrame(series.times[time])
        if horos_controller!.kind == "noNib" { if projection { prepareFullDepthCapture() } else { restoreFullDepthCapture() } }
        displayIfNeeded()
    }
    func picture(fused: Bool = false) -> Float? {
        var w = 0, h = 0, colour: ObjCBool = false
        return fullDepthImage(&w, &h, &colour, blendingView: fused)?.pointee
    }
    func pixels(_ eight: Bool) -> Float? {
        var w = 0, h = 0, s = 0, b = 0
        return getRawPixels(&w, &h, &s, &b, true, eight, offset: nil, isSigned: nil).map { Float($0.pointee) }
    }
    /// What a plugin finds behind a handle.
    var copy: Float { horos_isRGB ? horos_data!.pointee : Float(UnsafeMutableRawPointer(horos_data8!).load(as: UInt16.self)) }
}

var failures = 0
func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL: " + message) } }

for projection in [true, false] {
    for fusion in [false, true] {
        let name = (projection ? "a projection" : "the volume mode") + (fusion ? " with a fused series" : "")
        let view = VRView("noNib", fusion: fusion ? ViewerController(base: 2) : nil)
        let main = view.horos_vtk.main, fused = view.horos_vtk.fused
        for time in [1, 2, 3, 0, 1, 2] { view.show(time, projection: projection) }
        check(main.reads.isEmpty && fused.reads.isEmpty, "\(name): six changes of time prepare the volume, reading \(main.reads), and the fused one, reading \(fused.reads)")
        check(BrowserController.conversions == (fusion ? 6 : 0), "\(name): \(BrowserController.conversions) conversions to 16 bits in six changes of time")
        check(view.horos_vtk.frames == 0, "\(name): \(view.horos_vtk.frames) frames drawn that nobody sees")
        view.forget()
        // Asked for, the present time is prepared once, for the three planes.
        for _ in 0..<3 { view.render(); if fusion { view.renderBlendedVolume() } }
        check(main.reads == [21] && (!fusion || fused.reads == [22]), "\(name): three casts at time 2 read \(main.reads) and \(fused.reads)")
        check(view.picture() == 21 && (!fusion || view.picture(fused: true) == 22), "\(name): the planes cast at time 2 are not of it")

        // Each reader, first after a change of time.
        let readers: [(String, (VRView) -> Float?)] = [
            ("the picture in full depth", { $0.picture() }), ("the raw pixels in 16 bits", { $0.pixels(false) }),
            ("the raw pixels in 8 bits", { $0.pixels(true) }),
            ("the rendering of an export", { $0.renderImage(withBestQuality: false, waitDialog: false, display: true); return $0.horos_vtk.main.picture }),
            ("the mapper's handle", { _ = $0.mapper(); return $0.copy }), ("the volume's handle", { _ = $0.volume(); return $0.copy }),
            ("the renderer's handle", { _ = $0.renderer(); return $0.copy }), ("the window's handle", { _ = $0.renderWindow(); return $0.copy }),
            ("the 16-bit copy", { UnsafeMutableRawPointer($0.data8()).map { Float($0.load(as: UInt16.self)) } })]
        for (index, reader) in readers.enumerated() {
            let time = [3, 1][index % 2]
            view.show(time, projection: projection)
            view.forget()
            let read = reader.1(view), expected = Float(time * 10 + 1)
            check(read == expected, "\(name): at time \(time) \(reader.0) gives \(read.map { "\($0)" } ?? "nothing"), not \(expected)")
            check(main.reads.count <= 1 && main.reads.allSatisfy { $0 == expected }, "\(name): \(reader.0) prepares \(main.reads)")
        }
        if fusion {
            view.show(2, projection: projection)
            check(view.picture(fused: true) == 22, "\(name): the picture of the fused series is not of the time shown")
        }
        // A window that opens on a time has no picture of it until it is cast.
        view.show(3, projection: projection)
        check(!view.hasFullDepthPicture(), "\(name): a volume never cast is said to have a picture")
        view.render()
        check(view.hasFullDepthPicture(), "\(name): a volume cast is said to have no picture")
        // Voxels written over in place, between two times and at the same one.
        view.series.times[3].pointee = 77
        view.movieChangeSource(view.series.times[3], showWait: false)
        view.displayIfNeeded()
        check(view.picture() == 77, "\(name): voxels written over are not read again")
        view.show(1, projection: projection)
        view.show(3, projection: projection)
        view.render()
        check(view.picture() == 77, "\(name): coming back to edited voxels does not read them")
    }
}
do {
    let view = VRView("noNib", colour: true)
    for time in [1, 2, 3] { view.show(time, projection: false) }
    check(view.horos_vtk.main.reads.isEmpty, "RGB: changes of time prepare \(view.horos_vtk.main.reads)")
    view.render()
    check(view.horos_vtk.main.reads == [31], "RGB: a cast at time 3 reads \(view.horos_vtk.main.reads)")
}
// The controller goes with a time still to be converted: its volume is freed.
do {
    let view = VRView("noNib")
    view.show(2, projection: true)
    view.forget()
    view.horos_controllerReleased = true
    _ = view.volume()
    _ = view.data8()
    check(BrowserController.conversions == 0, "a view without its controller reads the volume that went with it")
}
// The window of the volume rendering shows its view: drawn at each time, whatever is asked.
do {
    let view = VRView("standard")
    var frames: [Float?] = []
    for time in [1, 2, 3, 0] { view.show(time, projection: false); frames.append(view.horos_vtk.frame) }
    check(frames == [11, 21, 31, 1] && view.horos_vtk.main.reads == [11, 21, 31, 1], "the volume rendering window drew \(frames), reading \(view.horos_vtk.main.reads)")
    view.needsDisplay = true
    view.displayIfNeeded()
    check(view.horos_vtk.frames == 5, "the volume rendering window did not draw again when asked")
}
if failures == 0 { print("PASS: the hidden view of an MPR prepares nothing at a change of time, and the time shown once when it is read") }
exit(failures == 0 ? 0 : 1)
'''

program = PROGRAM.replace('READBACK', readback, 1).replace('MEMBERS\n', members, 1)
with tempfile.TemporaryDirectory(prefix='horos-mpr-hidden-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(program)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'check')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the view does not compile over the stand-ins:\n' + built.stderr[-4000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=60).returncode)
