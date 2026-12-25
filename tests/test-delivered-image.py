#!/usr/bin/env python3
"""What leaves the app has the shades and the proportions the viewer shows.

The database keeps the window level of an image shown inverted (MONOCHROME1)
with its sign changed. The pages and the movies of the portal, its WADO answers
without a window in the request and the JPEG dragged out of the list read it as
it was: with the level 2000 kept as -2000, the picture came out black.

The window the exports, the drag and the portal make their picture through
(SelectionMovieExport.swift, keptWindow and applyKeptWindow) and
WADOImageRendering.swift, with the images the portal holds
(WADOImageCache.swift), run here over a DCMPix double that windows and inverts
a synthetic ramp as DCMPix does, with IsiXImaging's WindowRendering. The picture of the viewer, windowed by the calibrated level,
is the reference; the stored level read as it is gives a black one, which is
what the readers did. A window given in a WADO request is in the values of the
image, and a MONOCHROME2 image has the same picture as before.

An image whose rows and columns are not equally far apart left with one pixel
for each of the file, and a round lesion came out oval. DCMPix+Delivery.swift
gives the picture square pixels, over the same double: a disc is round, in grey
and in colour, in the colour space of the picture; without a ratio, or with one
that is none, it is the very picture of -image; and a WADO answer keeps the
pixels of the file.

Each reader is then checked, in its source, to take the window and the picture
that way.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

import isix_modules

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
failures = []

PROBE = r'''
import AppKit
import CoreData
import IsiXImaging

final class DicomSeries {
    var windowWidth: NSNumber!, windowLevel: NSNumber!, modality: String? = "CR"
}
final class DicomImage {
    var windowWidth: NSNumber!, windowLevel: NSNumber!
    let series: DicomSeries! = DicomSeries()
    /// An image without a window, of a series with the one given.
    init(_ seriesWidth: Float?, _ storedLevel: Float?) {
        (series.windowWidth, series.windowLevel) = (seriesWidth.map(NSNumber.init(value:)), storedLevel.map(NSNumber.init(value:)))
    }
}
/// A viewer in which the images of a series have one window.
enum DCMViewSettings { static func windowIsOfEachImage(modality: String?) -> Bool { false } }
enum SelectionMovieExport {
KEPT}

/// A grey ramp, windowed and inverted as DCMPix does.
public class DCMPix: NSObject {
    let pixels: [Float], pwidth: Int, pheight: Int, displayInverted: Bool
    var pixelRatio = 1.0, isColour = false
    let savedWW: Float = 1000, savedWL: Float = 500
    let notAbleToLoadImage = false, missingPixelsReason: String! = nil
    private(set) var ww: Float = 0, wl: Float = 0
    init(_ pixels: [Float], width: Int, inverted: Bool) {
        (self.pixels, pwidth, pheight, displayInverted) = (pixels, width, pixels.count / width, inverted)
    }
    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { displayInverted ? -level : level }
    func storedWindowLevel(forCalibratedLevel level: Float) -> Float { displayInverted ? -level : level }
    func checkImageAvailble(_ width: Float, _ level: Float) { (ww, wl) = (width, level) }
    func changeWLWW(_ level: Float, _ width: Float) { (ww, wl) = (width, level) }
    func image() -> NSImage! {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pwidth, pixelsHigh: pheight, bitsPerSample: 8, samplesPerPixel: 1,
                                   hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedWhite, bytesPerRow: pwidth, bitsPerPixel: 8)!
        WindowRendering.linear(pixels, into: rep.bitmapData!, width: pwidth, height: pheight, level: wl, window: ww)
        if displayInverted { WindowRendering.invert(rep.bitmapData!, count: pwidth * pheight) }
        let image = NSImage()
        image.addRepresentation(isColour ? coloured(rep) : rep)
        return image
    }
    /// The shades in green, the other two channels at 10 and 20.
    private func coloured(_ grey: NSBitmapImageRep) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pwidth, pixelsHigh: pheight, bitsPerSample: 8, samplesPerPixel: 3,
                                   hasAlpha: false, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: pwidth * 3, bitsPerPixel: 24)!
        for i in 0..<pwidth * pheight {
            (rep.bitmapData![i * 3], rep.bitmapData![i * 3 + 1], rep.bitmapData![i * 3 + 2]) = (10, grey.bitmapData![i], 20)
        }
        return rep
    }
}
extension NSImage {
    func imageByScalingProportionally(toSize size: NSSize) -> NSImage! { self }
}

var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}
func bytes(_ rep: NSBitmapImageRep) -> [UInt8] {
    (0..<rep.pixelsHigh).flatMap { y in (0..<rep.pixelsWide * rep.samplesPerPixel).map { rep.bitmapData![y * rep.bytesPerRow + $0] } }
}
func shades(_ image: NSImage?) -> [UInt8] { (image?.representations.first as? NSBitmapImageRep).map(bytes) ?? [] }

let ramp = (0..<64).map { Float($0) * 65 }
let level: Float = 2000, width: Float = 4000
for inverted in [true, false] {
    let name = inverted ? "MONOCHROME1" : "MONOCHROME2"
    func pix() -> DCMPix { DCMPix(ramp, width: 8, inverted: inverted) }
    let viewer = pix()
    viewer.changeWLWW(level, width)
    let shown = shades(viewer.image())
    check(Set(shown).count > 50, "\(name): the picture of the viewer has no shades")

    let image = DicomImage(width, viewer.storedWindowLevel(forCalibratedLevel: level)), kept = SelectionMovieExport.keptWindow(of: image)!
    let raw = pix()
    raw.checkImageAvailble(kept.width, kept.storedLevel)
    check((Set(shades(raw.image())) == [0]) == inverted, "\(name): the stored level read as it is tells nothing")

    let delivered = pix()
    SelectionMovieExport.applyKeptWindow(delivered, of: image)
    check(shades(delivered.image()) == shown, "\(name): an exported image has not the shades of the viewer")
    let own = pix()
    SelectionMovieExport.applyKeptWindow(own, of: DicomImage(nil, nil))
    check(own.ww == 1000 && own.wl == 500, "\(name): the window of the file is not taken for a series without one")

    let wado = WADOImageRendering(contentType: "image/png", columns: 0, rows: 0, frame: 0)
    func answer(_ width: Float, _ level: Float, stored: Bool) -> [UInt8] {
        wado.data(of: WADOHeldImage(pix()), width: width, level: level, levelIsStored: stored).flatMap { NSBitmapImageRep(data: $0) }.map(bytes) ?? []
    }
    check(answer(kept.width, kept.storedLevel, stored: true) == shown,
          "\(name): a WADO answer without a window in the request has not the shades of the viewer")
    check(answer(width, level, stored: false) == shown, "\(name): the window of a WADO request is changed")
    // The same image, asked in both ways, keeps an answer for each.
    let held = WADOHeldImage(pix())
    _ = wado.data(of: held, width: width, level: -level, levelIsStored: false)
    let second = wado.data(of: held, width: width, level: viewer.storedWindowLevel(forCalibratedLevel: level), levelIsStored: true)
    check(second.flatMap { NSBitmapImageRep(data: $0) }.map(bytes) == shown, "\(name): a WADO answer kept for another window is given")
}

// A disc of 24 mm in 48 × 48 mm, its rows and its columns so many mm apart.
for (row, column) in [(1.0, 0.5), (0.5, 1.0), (1.0, 1.0)] {
    let across = Int(48 / column), down = Int(48 / row)
    let pixels = (0..<across * down).map { i in
        hypot((Double(i % across) + 0.5) * column - 24, (Double(i / across) + 0.5) * row - 24) <= 12 ? Float(1000) : 0
    }
    for colour in [false, true] {
        let name = "\(row)\\\(column) \(colour ? "in colour" : "in grey")", pix = DCMPix(pixels, width: across, inverted: false)
        (pix.isColour, pix.pixelRatio) = (colour, row / column)
        pix.checkImageAvailble(1000, 500)
        let matrix = pix.image()!, samples = colour ? 3 : 1, green = colour ? 1 : 0
        let rep = pix.deliveredImage()!.representations[0] as! NSBitmapImageRep, picture = bytes(rep), wide = rep.pixelsWide
        check(rep.pixelsWide == rep.pixelsHigh && rep.pixelsWide == Int(48 / min(row, column)), "\(name): \(rep.pixelsWide) × \(rep.pixelsHigh)")
        check(rep.samplesPerPixel == samples && rep.colorSpaceName == (colour ? .calibratedRGB : .calibratedWhite), "\(name): another colour space")
        check(!colour || (picture[0] == 10 && picture[2] == 20), "\(name): the channels are mixed")
        func isDisc(_ x: Int, _ y: Int) -> Bool { picture[(y * wide + x) * samples + green] > 127 }
        let columns = (0..<wide).filter { x in (0..<wide).contains { isDisc(x, $0) } }.count
        let rows = (0..<wide).filter { y in (0..<wide).contains { isDisc($0, y) } }.count
        check(abs(columns - wide / 2) <= 1 && abs(rows - wide / 2) <= 1, "\(name): a disc is \(columns) × \(rows) of \(wide)")
        for ratio in [1, 0, -2, Double.nan, .infinity] {
            pix.pixelRatio = ratio
            check(shades(pix.deliveredImage()) == shades(matrix), "\(name): the ratio \(ratio) changes the picture")
        }
        pix.pixelRatio = row / column
        let wado = WADOImageRendering(contentType: "image/png", columns: 0, rows: 0, frame: 0)
        let answer = wado.data(of: WADOHeldImage(pix), width: 1000, level: 500).flatMap { NSBitmapImageRep(data: $0) }
        check(answer?.pixelsWide == across && answer?.pixelsHigh == down, "\(name): a WADO answer has not the pixels of the file")
    }
}
print("done")
exit(failed ? 1 : 0)
'''


def text(name):
    return (sources / name).read_text(encoding='utf-8')


def check(condition, message):
    if not condition:
        failures.append(message)


def part(source, signature):
    start = source.index('    ' + signature)
    return source[start:source.index('\n    }\n', start) + 7]


portal = text('WebPortalConnection+Data.swift')
check(portal.count('SelectionMovieExport.applyKeptWindow(dcmPix, of: ') == 2, 'the pages and the movies of the portal do not take the window of the viewer')
check('kept = SelectionMovieExport.keptWindow(of: image)' in portal and 'level: curWL, levelIsStored: isStored)' in portal and '.windowLevel' not in portal,
      'the portal reads the stored level of a series as a level of its values')
drag = text('DatabaseFilePromiseWriter.swift')
check('SelectionMovieExport.applyKeptWindow(pix, of: image)' in drag and '.windowLevel' not in drag, 'the dragged JPEG does not take the window of the viewer')
exports = text('SelectionMovieExport.swift')
for name, source, readers in (('the dragged JPEG', drag, 1), ('the exports', exports, 1), ('a dragged thumbnail', text('BrowserMatrix.swift'), 1),
                              ('the picture of a report', part(text('DicomImage.swift'), 'func imageWithPixels('), 1),
                              ('the pages and the movies of the portal', portal, 2)):
    check(source.count('.deliveredImage()') == readers, '%s: not in the proportions of the viewer' % name)
check(portal.count('?.image()') == 1 and 'newImage = squarePixels ? dcmPix?.deliveredImage() : dcmPix?.image()' in portal
      and portal.count('(NSNumber(value: true), "squarePixels")') == 1, 'the movie of a WADO answer has not the pixels of the files')
check('raster.image = pix.image()' in text('PrintSelection+DatabaseSelection.swift'), 'the print, which has the ratio apart, applies it twice')
KEPT = part(exports, 'static func keptWindow(') + part(exports, 'static func applyKeptWindow(')

with tempfile.TemporaryDirectory(prefix='delivered-image-') as scratch:
    work = Path(scratch)
    (work / 'main.swift').write_text(PROBE.replace('KEPT}', KEPT + '}'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(work / 'main.swift'),
                            *(str(sources / name) for name in ('DCMPix+Delivery.swift', 'WADOImageRendering.swift', 'WADOImageCache.swift')),
                            *isix_modules.module_flags('IsiXImaging', work / 'module'), '-o', str(work / 'probe')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        failures.append('the probe does not compile:\n' + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(work / 'probe')], capture_output=True, text=True, timeout=120)
        if ran.returncode or 'done' not in ran.stdout:
            failures.append('the probe (exit %d):\n%s' % (ran.returncode, (ran.stdout + ran.stderr)[-3000:]))

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: an exported, dragged or served image has the shades and the proportions of the viewer')
