#!/usr/bin/env python3
"""The image in memory, captured at its original resolution, as the view turns it.

Printing «As stored, original resolution» and dragging an image with Shift out
of the viewer take the pixels in memory, flipped and turned as the view shows
them. The branch of the capture that reads them (DCMView+Capture.swift) and
the rendering of a flipped or turned image (DCMPix+Geometry.swift) are compiled
from the sources with the real IsiXImaging and run over doubles of the view
and of the image:

* an image whose pixels are not square has them made square once, whether it
  is flipped, turned or neither: its size is that of its millimetres;
* a colour image is flipped and turned too, each of its corners where the view
  shows it, with the colours its window gives them and black around;
* a DICOM export of an image that gives no pixels ends in an alert.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def method(source, signature):
    """A method of a type, from its signature to the brace that closes it."""
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

capture = text('DCMView+Capture.swift')
start = capture.index('            // The pixels in memory: only RGB or 16 bits.\n')
in_memory = capture[start:capture.index('\n        }\n\n        return buf?', start)]

PROGRAM = r'''
import Accelerate
import AppKit
import IsiXImaging

/// An image in memory: grey values shown as they are, or ARGB bytes.
final class DCMPix: NSObject {
    var pwidth = 0, pheight = 0, fImage: UnsafeMutablePointer<Float>!, isRGB = false
    var horos_pixelSpacingX = 1.0, horos_pixelSpacingY = 1.0, stackMode = 0
    var pixelSpacingX: Double { get { horos_pixelSpacingX } set { horos_pixelSpacingX = newValue } }
    var pixelSpacingY: Double { get { horos_pixelSpacingY } set { horos_pixelSpacingY = newValue } }
    var horos_pixelRatio: Double { horos_pixelSpacingY / horos_pixelSpacingX }
    var horos_width: Int { pwidth }
    var horos_height: Int { pheight }
    var minValueOfSeries: Float = 0, maxValueOfSeries: Float = 255, fullwl: Float = 127, fullww: Float = 256, displayInverted = false
    var shutterEnabled = false, shutterRect = NSRect.zero, horos_shutterRect = NSRect.zero, horos_shutterCircular = NSPoint.zero
    var horos_shutterCircular_radius = 0, shutterPolygonal: UnsafeMutablePointer<NSPoint>?, horos_shutterPolygonalSize = 0
    var missingPixelsReason: String?, originIsFirstPixelCentre = true, shownOverlay: OverlayLayer?, overlayLayer: OverlayLayer?
    override func copy() -> Any {
        let copy = DCMPix()
        (copy.pwidth, copy.pheight, copy.fImage, copy.isRGB) = (pwidth, pheight, fImage, isRGB)
        (copy.horos_pixelSpacingX, copy.horos_pixelSpacingY, copy.shutterEnabled) = (horos_pixelSpacingX, horos_pixelSpacingY, shutterEnabled)
        return copy
    }
    func freefImage(whenDone: Bool) {}
    var fixedWindow = false
    func setFixed8bitsWLWW(_ fixed: Bool) { fixedWindow = fixed }
    func thickSlabVRActivated() -> Bool { false }
    func computefImage() -> UnsafeMutablePointer<Float>? { fImage }
    func imageWithOverlays() -> UnsafeMutablePointer<Float>? { fImage }
    func orientationCorrected(_ v: inout [Float], rotation: Float, xFlipped: Bool, yFlipped: Bool) {}
    func setOrientation(_ v: inout [Float]) {}
    func convertX(_ x: Float, pixY: Float, toDICOMCoords d: inout [Float], pixelCenter: Bool) { d = [x, pixY, 0] }
    func setOrigin(_ o: inout [Float]) {}
    /// The 8-bit picture; the window of a colour image halves its colours, unless it is fixed.
    var baseAddr: UnsafeMutablePointer<CChar>? {
        let count = pwidth * pheight, picture = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        if isRGB {
            let colours = UnsafeRawPointer(fImage!).assumingMemoryBound(to: UInt8.self)
            for i in 0..<count * 4 { picture[i] = fixedWindow ? colours[i] : colours[i] / 2 }
        } else { for i in 0..<count { picture[i] = UInt8(min(max(fImage[i], 0), 255)) } }
        return UnsafeMutableRawPointer(picture).assumingMemoryBound(to: CChar.self)
    }
}
extension DCMPix {
RENDERING
}
enum CaptureSampleScale {
    static func scale(of pix: DCMPix, _ samples: UnsafeMutablePointer<Float>?, count: Int, minimumOfSeries: Float, in view: DCMView,
                      told: Int?) -> CaptureRaster.SampleScale { .whole(samples!, count: count, minimumOfSeries: minimumOfSeries) }
}
final class DCMView: NSObject {
    var curDCM: DCMPix?, xFlipped = false, yFlipped = false, rotation: Float = 0
    var pixelSpacingX: Double { curDCM!.pixelSpacingX }
    var pixelSpacingY: Double { curDCM!.pixelSpacingY }
    func display() {}
    func writeCaptureOrigin(of pix: DCMPix, to origin: UnsafeMutablePointer<Float>) {}

    /// The image in memory as printed and dragged: 8 bits, square pixels.
    func captured() -> (width: Int, height: Int, samples: Int, bytes: [UInt8])? {
        let request = ViewCaptureRequest.copy(originalSize: true, allViewers: false, includeAllTiledViews: false, allowSmartCropping: false)
        let numbers = UnsafeMutablePointer<Int>.allocate(capacity: 4)
        numbers.initialize(repeating: 0, count: 4)
        let width = numbers, height = numbers + 1, spp = numbers + 2, bpp = numbers + 3
        let imOrigin: UnsafeMutablePointer<Float>? = nil, imSpacing: UnsafeMutablePointer<Float>? = nil
        let isSigned: UnsafeMutablePointer<ObjCBool>? = nil, offset: UnsafeMutablePointer<Int32>? = nil, sampleScale: Int? = nil
        var buf: UnsafeMutableRawPointer?
CAPTURE
        guard let buf else { return nil }
        return (width.pointee, height.pointee, spp.pointee,
                Array(UnsafeRawBufferPointer(start: buf, count: width.pointee * height.pointee * spp.pointee * bpp.pointee / 8)))
    }
}

enum HorosAlertPanel {
    nonisolated(unsafe) static var messages: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) { messages.append(message) }
}
final class Exporter {
    nonisolated(unsafe) static var captureFailure: String?
    let imageView: DCMView? = DCMView()
    func write(_ data: UnsafeMutablePointer<UInt8>?) {
        if data != nil {
WITHOUT
    }
REPORT
}

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)); exit(1) }
}
/// How a view may show an image: its flips, its rotation, and whether that lays it on its side.
let turns: [(x: Bool, y: Bool, rotation: Float, sideways: Bool)] = [
    (false, false, 0, false), (true, false, 0, false), (false, true, 0, false), (false, false, 180, false), (true, true, 180, false),
    (false, false, 90, true), (true, false, 270, true)]
let view = DCMView()

// 8 x 6 grey pixels. Of 0.5 mm by 1 mm, 4 mm by 6 mm: 8 x 12 square ones; of 0.5 mm by 0.5 mm, as they are.
let grey = DCMPix()
(grey.pwidth, grey.pheight, grey.fImage) = (8, 6, .allocate(capacity: 48))
for i in 0..<48 { grey.fImage[i] = Float(i * 5) }
view.curDCM = grey
for (spacingY, rows) in [(1.0, 12), (0.5, 6)] {
    (grey.pixelSpacingX, grey.pixelSpacingY) = (0.5, spacingY)
    for turn in turns {
        (view.xFlipped, view.yFlipped, view.rotation) = (turn.x, turn.y, turn.rotation)
        let made = view.captured()
        let size = turn.sideways ? (rows, 8) : (8, rows)
        check(made?.samples == 1 && made?.width == size.0 && made?.height == size.1,
              "pixels of 0.5 x \(spacingY) mm, \(turn), are captured \(made?.width ?? 0) x \(made?.height ?? 0), not \(size.0) x \(size.1)")
        if spacingY == 0.5 && turn.rotation == 0 && !turn.x && !turn.y {
            check(made!.bytes == (0..<48).map { UInt8($0 * 5) }, "square pixels, not turned, are not the image's")
        }
    }
}

// 80 x 60 colour pixels, a block of another colour in each corner.
let colour = DCMPix(), blocks: [(x: Int, y: Int, colour: [UInt8])] = [
    (0, 0, [255, 200, 0, 0]), (60, 0, [255, 0, 200, 0]), (0, 40, [255, 0, 0, 200]), (60, 40, [255, 200, 200, 0])]
(colour.isRGB, colour.pwidth, colour.pheight, colour.fImage) = (true, 80, 60, .allocate(capacity: 4800))
let argb = UnsafeMutableRawPointer(colour.fImage!).assumingMemoryBound(to: UInt8.self)
for y in 0..<60 { for x in 0..<80 {
    let block = blocks.first { ($0.x..<$0.x + 20).contains(x) && ($0.y..<$0.y + 20).contains(y) }
    for (k, byte) in (block?.colour ?? [255, 100, 100, 100]).enumerated() { argb[(y * 80 + x) * 4 + k] = byte }
} }
view.curDCM = colour
for spacingY in [0.5, 1.0] {
    (colour.pixelSpacingX, colour.pixelSpacingY) = (0.5, spacingY)
    let tall = spacingY / 0.5
    for turn in turns + [(false, false, 30, false), (true, false, 30, false)] {
        (view.xFlipped, view.yFlipped, view.rotation) = (turn.x, turn.y, turn.rotation)
        guard let made = view.captured() else { check(false, "a colour image, \(turn), gives no pixels"); exit(1) }
        // Each flip reverses the turn that follows it.
        let angle = Double(turn.rotation) * .pi / 180 * (turn.x != turn.y ? -1 : 1)
        let size = (abs(80 * cos(angle)) + abs(60 * tall * sin(angle)), abs(80 * sin(angle)) + abs(60 * tall * cos(angle)))
        check(made.samples == 3 && abs(Double(made.width) - size.0) <= 1.01 && abs(Double(made.height) - size.1) <= 1.01,
              "a colour image, \(turn), is captured \(made.width) x \(made.height), not \(size)")
        for block in blocks {
            let dx = Double(block.x + 10 - 40) * (turn.x ? -1 : 1), dy = Double(block.y + 10 - 30) * tall * (turn.y ? -1 : 1)
            let x = Int(Double(made.width) / 2 + dx * cos(angle) - dy * sin(angle)), y = Int(Double(made.height) / 2 + dx * sin(angle) + dy * cos(angle))
            let pixel = Array(made.bytes[(y * made.width + x) * 3 ..< (y * made.width + x) * 3 + 3]), wanted = block.colour.dropFirst().map { $0 / 2 }
            check(zip(pixel, wanted).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(turn), pixel (\(x), \(y)) is \(pixel), not \(wanted)")
        }
        if turn.rotation == 30 { check(made.bytes.prefix(3) == [0, 0, 0], "the corner a turn uncovers is \(made.bytes.prefix(3))") }
    }
}

// An export told of no pixels says so once; one that wrote its images says nothing.
let exporter = Exporter()
exporter.reportCaptureFailure()
check(HorosAlertPanel.messages.isEmpty, "an export that wrote its images shows an alert")
exporter.write(nil)
exporter.write(nil)
exporter.reportCaptureFailure()
exporter.reportCaptureFailure()
check(HorosAlertPanel.messages.count == 1, "an export without pixels shows \(HorosAlertPanel.messages.count) alerts")
'''

geometry = text('DCMPix+Geometry.swift')
exporter = text('ViewerImageExporter.swift')
without = exporter.index('        } else {\n            NSLog("No Data")')
program = PROGRAM.replace('WITHOUT', exporter[without:exporter.index('\n        }\n', without) + 11]).replace(
    'REPORT', method(exporter, '    private func reportCaptureFailure()').replace('private func', 'func')).replace('CAPTURE', in_memory).replace('RENDERING', ''.join(
    method(geometry, signature) for signature in (
        '    public dynamic func usefulRect(withRotation r: Float', '    final func renderedWithOverlays(rotation r: Float',
        '    private var greatestValue: Float {', '    private func rendered(rotation r: Float',
        '    final func renderedPicture(', '    private func rendering(')) + method(
    text('DCMPix+DisplaySource.swift'), '    final func writePicture('))

with tempfile.TemporaryDirectory() as work:
    folder = Path(work)
    (folder / 'main.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                            *isix_modules.module_flags('IsiXImaging', folder / 'modules'), '-o', str(folder / 'probe')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the capture does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the capture stopped with %d' % ran.returncode)
print('PASS: pixels that are not square are made square once and colours are turned, however the view shows the image')
