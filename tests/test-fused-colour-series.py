#!/usr/bin/env python3
"""A series in colour fused over another is drawn in its own colours, and mixes with the image under it.

In the "B/W Inverse" PET mode, the one a new installation has, every fused
series went through the PET table: a series in colour too, whose grey of 40 came
out dark red. The planes of an MPR gave it the full opacity of its rays, which
the fusion's slider in its middle shows as opaque; a colour image of a file has
the mean of its red, green and blue there, and mixed.

What draws is compiled as it is: the view's snapshot (DCMView+PlanarSnapshot.swift)
and its fused colour tables, the choice of the PET table, the reading of the ray
caster's picture, and the Metal renderer, whose pixels are read. The view, the
image and the PET preset are stand-ins that hold data. For a 2D viewer and for the
plane of an MPR, in the PET mode and in the others:
- with the slider at its end, the picture shows the series' own colours;
- in the middle, it shows them over the image, the same in both;
- at the other end, the image alone;
- a table given to the series' own viewer applies, the PET table never does;
- a grey series is drawn through the PET table, or its own, as it was.

    python3 tests/test-fused-colour-series.py [<git revision>]

A revision reads the drawing from it: the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import isix_modules
import process_graph_stand_in

ROOT = Path(__file__).resolve().parents[1]


def source(name):
    path = 'Horos/Sources/' + name
    if len(sys.argv) > 1:
        return subprocess.run(['git', '-C', str(ROOT), 'show', sys.argv[1] + ':' + path], capture_output=True, check=True).stdout.decode('latin1')
    return (ROOT / path).read_bytes().decode('latin1')


def method(text, declaration, required=True):
    at = text.find(declaration)
    if at < 0:
        if required:
            sys.exit('FAIL: no %s; this test needs a new look' % declaration)
        return ''
    end = text.index('\n', at)
    if not text[at:end].endswith('}'):
        end = text.index('\n    }\n', at) + 6
    return '    ' + text[at:end] + '\n'


geometry, capture = source('DCMView+Geometry.swift'), source('VRView+Capture.swift')
view = ''.join(method(geometry, 'func ' + name) for name in ('setAlpha(', 'colorTables(', 'blendingColorTables('))
choice = method(source('PETBlendingTables.swift'), 'static func drawsSeries(', required=False)
start = capture.index('enum VRFullDepthReadback {')
readback = capture[start:capture.index('\n}\n', start) + 3]
# How the view reads the fused series' picture, its arguments as they are.
call = re.search(r'VRFullDepthReadback\.colour\((im, .*?)\) else', capture, re.S).group(1)

PROGRAM = r"""
import Accelerate
import AppKit
import IsiXImaging
import Metal

READBACK

typealias Channel = UnsafeMutablePointer<UInt8>
func channel(_ values: [UInt8]) -> Channel { let c = Channel.allocate(capacity: 256); c.initialize(from: values, count: 256); return c }
let same = (0..<256).map { UInt8($0) }, inverse = Array(same.reversed())
// A PET table: black, red, orange, yellow, white.
let pet = [same.map { UInt8(min(255, 2 * Int($0))) }, same.map { UInt8(max(0, min(255, 2 * Int($0) - 156))) }, same.map { UInt8(max(0, 2 * Int($0) - 255)) }]

@MainActor enum PETBlendingTables {
    static var drawFusedSeries = true
    static let redTable: Channel? = channel(pet[0]), greenTable: Channel? = channel(pet[1]), blueTable: Channel? = channel(pet[2])
CHOICE
}
final class DicomImage { let objectID = NSManagedObjectID(), frameID: NSNumber? = nil; func sopInstanceUID() -> String? { "image" } }
final class ViewerMaskLayers {
    static func laid(over snapshot: NSMutableDictionary, of view: DCMView, image: DCMPix) -> NSMutableDictionary { snapshot }
}
final class Slab { let composesInMemoryOrder = false, compositeTables: Data? = nil }
/// An image: the pixels, their bytes through the window, and nothing done to them.
final class DCMPix: NSObject {
    let pwidth = 4, pheight = 4, pixelRatio = 1.0, isLUT12Bit = false, readsReleasedVolume = false
    var isRGB = false, hasItsColours = false, wl: Float = 128, ww: Float = 256, fImage: UnsafeMutablePointer<Float>!
    let stackMode: Int16 = 0, stack: Int16 = 1, stackDirection: Int16 = 0, pixPos = 0, seriesList: NSArray? = nil, subtractedfImage: UnsafeMutablePointer<Float>? = nil
    let shutterEnabled = false, displayInverted = false, lut12baseAddr: Channel? = nil, horosMPRDisplayPixels: NSData? = nil
    let transferFunctionPtr: UnsafeMutablePointer<Float>? = nil, transferTable: NSData? = nil, drawsSigmoidWindow = false
    static func maxProcessors() -> Int { 1 }
    func horosPlanarThickSlab() -> Slab? { nil }
    func horosPlanarUsesFixedWindow() -> Bool { false }
    func horosPlanarHasPresentationFilter() -> Bool { false }
    func kernelsize() -> Int16 { 0 }
    func kernel() -> UnsafeMutablePointer<Float>! { nil }
    func normalization() -> Float { 1 }
    /// The bytes of a colour image through its window, as the host makes them.
    var baseAddr: Channel? {
        let bytes = Channel.allocate(capacity: 64)
        WindowRendering.colour(fImage, into: bytes, width: 4, height: 4, table: WindowRendering.colourTable(level: wl, window: ww, table: nil))
        return bytes
    }
    init(values: [Float]) {
        fImage = .allocate(capacity: 16)
        for i in 0..<16 { fImage[i] = values[i % 4] }
    }
    init(argb: [UInt8]) {
        fImage = .allocate(capacity: 16)
        isRGB = true
        UnsafeMutableRawPointer(fImage).copyMemory(from: argb, byteCount: 64)
    }
}
@MainActor final class PlanarHostState { var slabKey: String?, slabData: NSData?, slabCurrent: NSData?, scalarSnapshot: NSData? }
class DCMView: NSView {
    let planarHostState = PlanarHostState(), planarSession: VolumeSession? = nil
    let horos_alphaTable: Channel! = channel(same)
    var horos_redTable: Channel! = channel(same), horos_greenTable: Channel! = channel(same), horos_blueTable: Channel! = channel(same)
    var curDCM: DCMPix!, horos_blending: DCMView?, fusionBlend = FusionBlend(mode: 0)
    var blending: DCMView? { horos_blending }
    let horos_redFactor: Float = 1, horos_greenFactor: Float = 1, horos_blueFactor: Float = 1, horos_noScale = false, horos_syncOnLocationImpossible = false
    var horos_colorTransfer = false
    let horos_xFlipped = false, horos_yFlipped = false, horos_scaleValue: Float = 1, horos_rotation: Float = 0, horos_origin = NSPoint.zero
    let curImage = -1, dcmFilesList: NSArray? = nil, whiteBackground = false, isKeyView = true
    var curWL: Float { curDCM.wl }
    var curWW: Float { curDCM.ww }
    var drawingFrameRect: NSRect { bounds }
    func is2DViewer() -> Bool { false }
    func softwareInterpolation() -> Bool { false }
    func convert(fromNSView2GL point: NSPoint) -> NSPoint { NSPoint(x: point.x, y: bounds.height - point.y) }
    func getCLUT(_ r: UnsafeMutablePointer<Channel?>, _ g: UnsafeMutablePointer<Channel?>, _ b: UnsafeMutablePointer<Channel?>) { (r.pointee, g.pointee, b.pointee) = (horos_redTable, horos_greenTable, horos_blueTable) }
VIEW
}

@MainActor func read(_ im: UnsafeMutablePointer<UInt16>) -> [UInt8] {
    let fullSize0 = 4, size = (4, 4), blendingView = true, renderingMode = 1, inColour = true, horos_isBlendingRGB = true
    let w = withUnsafePointer(to: size.0) { UnsafeMutablePointer(mutating: $0).pointee }, h = size.1
    _ = (blendingView, renderingMode, inColour, horos_isBlendingRGB)
    return Array(UnsafeBufferPointer(start: VRFullDepthReadback.colour(CALL)!, count: 64))
}

@main struct Check {
    @MainActor static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { print("skipped: no Metal device"); exit(2) }
        let metal = try PlanarMetalRenderer(device: device), frame = NSRect(x: 0, y: 0, width: 4, height: 4)
        var failures = 0
        func check(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAIL: " + message) } }
        func close(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
        // The colours, a column each, over a grey of 77.
        let colours = [[40, 40, 40], [250, 0, 0], [0, 0, 0], [200, 90, 0]], under = 77
        func picture(_ fused: DCMPix, factor: Float, table: [[UInt8]]? = nil) throws -> [[Int]] {
            let host = DCMView(frame: frame), layer = DCMView(frame: frame)
            host.curDCM = DCMPix(values: [Float](repeating: Float(under), count: 4))
            layer.curDCM = fused
            host.horos_blending = layer
            if let table {
                (layer.horos_redTable, layer.horos_greenTable, layer.horos_blueTable) = (channel(table[0]), channel(table[1]), channel(table[2]))
                layer.horos_colorTransfer = true
            }
            layer.setAlpha(factor)
            try metal.update(try PlanarFrame(host.horosPlanarSnapshot()))
            let bytes = [UInt8](try metal.renderBGRA(width: 4, height: 4))
            return (0..<4).map { x in let o = (4 + x) * 4; return [Int(bytes[o + 2]), Int(bytes[o + 1]), Int(bytes[o])] }
        }
        // In a 2D viewer, the image as a file is loaded; in an MPR, as the plane takes the ray caster's.
        var loaded: [UInt8] = []
        for _ in 0..<4 { for c in colours { loaded += [255] + c.map { UInt8($0) } } }
        loaded.withUnsafeMutableBufferPointer { ColourChannels.fillAlpha($0.baseAddress!, count: 16) }
        let words = UnsafeMutablePointer<UInt16>.allocate(capacity: 64)
        for i in 0..<16 {
            for c in 0..<3 { words[4 * i + c] = UInt16((colours[i % 4][c] * 32767 + 254) / 255) }
            words[4 * i + 3] = 32767
        }
        let plane = read(words)
        for petMode in [true, false] {
            PETBlendingTables.drawFusedSeries = petMode
            for (place, bytes) in [("a 2D viewer", loaded), ("a plane of an MPR", plane)] {
                let name = place + (petMode ? " in the PET mode" : " in the other modes")
                let full = try picture(DCMPix(argb: bytes), factor: 256), middle = try picture(DCMPix(argb: bytes), factor: 0)
                let none = try picture(DCMPix(argb: bytes), factor: -256), own = try picture(DCMPix(argb: bytes), factor: 256, table: [inverse, same, same])
                for (i, c) in colours.enumerated() {
                    let a = Double(c.reduce(0, +) / 3) / 255
                    check(close(full[i], c), "\(name): \(c) shows as \(full[i])")
                    let mixed = c.map { Int((Double($0) * a + Double(under) * (1 - a)).rounded()) }
                    check(close(middle[i], mixed), "\(name), the slider in the middle: \(c) over \(under) shows as \(middle[i]), not \(mixed)")
                    check(close(none[i], [under, under, under]), "\(name), the slider at 0: \(c) shows as \(none[i])")
                    check(close(own[i], [255 - c[0], c[1], c[2]]), "\(name): \(c) through a table of its own viewer shows as \(own[i])")
                }
            }
            // A grey series: values at a window, through the PET table or its own.
            let values = DCMPix(values: [0, 2000, 3000, 4000])
            (values.wl, values.ww) = (2500, 5000)
            let table = petMode ? pet : [inverse, inverse, inverse]
            let shown = try picture(values, factor: 256, table: [inverse, inverse, inverse])
            for (i, value) in [0, 2000, 3000, 4000].enumerated() {
                let near = [-1, 0, 1].map { max(0, min(255, value * 255 / 5000 + $0)) }.contains { index in close(shown[i], table.map { Int($0[index]) }) }
                check(near, "a grey series of \(value), \(petMode ? "in the PET mode" : "in the other modes"), shows as \(shown[i])")
            }
        }
        if failures == 0 { print("PASS: a fused series in colour is drawn in its own colours, and mixes alike in a 2D viewer and in the planes of an MPR; a grey one goes through its table") }
        exit(failures == 0 ? 0 : 1)
    }
}
"""

program = PROGRAM.replace('READBACK', readback, 1).replace('CHOICE\n', choice, 1).replace('VIEW\n}', view + '}', 1)
program = program.replace('CALL', re.sub(r'\b([wh])\.pointee', r'\1', call), 1)
with tempfile.TemporaryDirectory(prefix='horos-fused-colour-') as directory:
    folder = Path(directory)
    (folder / 'Check.swift').write_text(program, encoding='utf-8')
    names = ['DCMView+PlanarSnapshot.swift', 'VolumeAllocation.swift', 'VolumeSession.swift', 'MPRMetalReslicer.swift', 'MetalPerformanceTrace.swift',
             'MetalComputePipelineCache.swift', 'Metal4ComputeSubmitter.swift', 'PlanarMetalRenderer.swift', 'PlanarMetal4Renderer.swift',
             'PlanarThickSlabSlices.swift']
    for name in names:
        (folder / name).write_bytes(source(name).encode('latin1'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-suppress-warnings', *[str(folder / name) for name in names],
                            *process_graph_stand_in.swift_flags(folder / 'modules'), *isix_modules.module_flags('IsiXImaging', folder / 'modules'),
                            str(folder / 'Check.swift'), '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the drawing does not compile over the stand-ins:\n' + '\n'.join(l for l in built.stderr.splitlines() if 'error:' in l)[-5000:])
    sys.exit(subprocess.run([str(folder / 'check')], timeout=120).returncode)
