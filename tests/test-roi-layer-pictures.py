#!/usr/bin/env python3
"""A picture file made a layer ROI shows as it is, and still does once reopened.

computeLayerPixels and generateEncodedLayerImage of ROI+Layer.swift are compiled
as they are over a double of the ROI, with the real ROILayerPixels of IsiXROI.
Small pictures whose samples differ from pixel to pixel are written by AppKit as
PNG, JPEG and TIFF: RGB, RGB with alpha, grey and grey with alpha, of 8 and 16
bits. The layer's pixels must be those AppKit tells of the file, four bytes a
pixel in rows without padding, and the same again from the PNG the ROI is
archived with. Grey and RGBA of 8 bits must give the bytes they always gave:
the samples taken one after another, clear pixels included.

A picture in other samples is shown in the colours CoreGraphics draws it in: CMYK
as JPEG and TIFF, opaque; and TIFF of floating point of 16 and 32 bits, grey and
RGB. A TIFF whose colours are multiplied by their alpha, of 8 and 16 bits, grey
and RGB, gives the bytes the PNG of the same picture gives. All of them keep their
resolution, and so the size of the image, once reopened.

    python3 tests/test-roi-layer-pictures.py
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
from isix_modules import module_flags  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
LAYER = ROOT / 'Horos/Sources/ROI+Layer.swift'
SKIPPED = 2

DOUBLE = r"""
import AppKit
import IsiXROI

final class ROI {
    var _layerImage: NSImage?, layerImageJPEG: NSData?
    var mask = ROIBrushMask()
    var _opacity: Float = 1, _isLayerOpacityConstant = true, _canColorizeLayer = false
    var layerColor: NSColor?
    var width: Int32 = 0, height: Int32 = 0, bytesPerRow: Int32 = 0
    func textureBufferHasChanged() {}
    func setLayerPixelsMarker(width: Int32, height: Int32, bytesPerRow: Int32) {
        (self.width, self.height, self.bytesPerRow) = (width, height, bytesPerRow)
    }
    /// The bytes the canvas is given.
    var pixels: [UInt8]? { mask.buffer.map { Array(UnsafeBufferPointer(start: $0, count: Int(bytesPerRow) * Int(height))) } }
}
"""

DRIVER = r"""
import AppKit

let width = 37, height = 11
var failures = 0
func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1; print("FAIL: " + what) }
}

func picture(samples: Int, bits: Int) -> NSBitmapImageRep {
    let hasAlpha = samples == 2 || samples == 4
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: bits, samplesPerPixel: samples, hasAlpha: hasAlpha,
        isPlanar: false, colorSpaceName: samples < 3 ? .deviceWhite : .deviceRGB, bitmapFormat: hasAlpha ? .alphaNonpremultiplied : [],
        bytesPerRow: 0, bitsPerPixel: 0)!
    for y in 0..<height {
        for x in 0..<width {
            var values = (0..<samples).map { sample in
                let value = hasAlpha && sample == samples - 1 ? [255, 128, 0, 64][(x + y) % 4] : (x * 5 + y * 11 + sample * 70) % 256
                return bits == 16 ? min(value * 257 + 90, 65535) : value
            }
            bitmap.setPixel(&values, atX: x, y: y)
        }
    }
    return bitmap
}

/// The ARGB bytes of a file's own pixels, as AppKit tells each of them.
func expected(_ file: Data) -> [UInt8] {
    let bitmap = NSBitmapImageRep(data: file)!, samples = bitmap.samplesPerPixel
    var bytes: [UInt8] = []
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            var values = [Int](repeating: 0, count: 5)
            bitmap.getPixel(&values, atX: x, y: y)
            let eight = values.map { UInt8(bitmap.bitsPerSample == 16 ? Int((Double($0) / 257).rounded()) : $0) }
            bytes.append(bitmap.hasAlpha ? eight[samples - 1] : 255)
            bytes += samples < 3 ? [eight[0], eight[0], eight[0]] : Array(eight[0..<3])
        }
    }
    return bytes
}

/// How grey and RGBA of 8 bits were read before the layout was looked at.
func readByCount(_ image: NSImage) -> [UInt8] {
    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!, source = bitmap.bitmapData!, grey = bitmap.samplesPerPixel == 1
    return stride(from: 0, to: bitmap.bytesPerRow * bitmap.pixelsHigh, by: bitmap.samplesPerPixel).flatMap { i in
        grey ? [255, source[i], source[i], source[i]] : [source[i + 3], source[i], source[i + 1], source[i + 2]]
    }
}

let files: [(samples: Int, bits: Int, type: NSBitmapImageRep.FileType, name: String)] = [
    (3, 8, .png, "PNG"), (3, 8, .jpeg, "JPEG"), (3, 8, .tiff, "TIFF"), (3, 16, .png, "PNG"), (3, 16, .tiff, "TIFF"),
    (2, 8, .png, "PNG"), (2, 8, .tiff, "TIFF"), (2, 16, .png, "PNG"), (4, 8, .png, "PNG"), (4, 16, .png, "PNG"),
    (1, 8, .png, "PNG"), (1, 8, .jpeg, "JPEG"), (1, 16, .png, "PNG")]
for (samples, bits, type, name) in files {
    let what = "\(name) of \(samples) samples of \(bits) bits"
    let file = picture(samples: samples, bits: bits).representation(using: type, properties: [:])!
    let roi = ROI()
    roi._layerImage = NSImage(data: file)
    roi.computeLayerPixels()
    check(roi.width == width && roi.height == height && roi.bytesPerRow == width * 4, "\(what): \(roi.width) x \(roi.height), rows of \(roi.bytesPerRow)")
    let pixels = roi.pixels ?? []
    check(pixels == expected(file), "\(what): the layer has not the colours of the file")
    // A picture, not one colour that any reading would give.
    check(Set(pixels).count > 40, "\(what): only \(Set(pixels).count) different bytes")
    if bits == 8 && (samples == 1 || samples == 4) { check(pixels == readByCount(roi._layerImage!), "\(what): not the bytes it always gave") }

    roi.generateEncodedLayerImage()
    let reopened = ROI()
    reopened._layerImage = roi.layerImageJPEG.flatMap { NSImage(data: $0 as Data) }
    reopened.computeLayerPixels()
    check(reopened.pixels == roi.pixels, "\(what): another picture once reopened")
}

/// The layer of a file: its pixels, which must be the same once it is archived and reopened.
func layer(_ file: Data, _ what: String) -> [UInt8] {
    let roi = ROI(), reopened = ROI()
    roi._layerImage = NSImage(data: file)
    roi.computeLayerPixels()
    roi.generateEncodedLayerImage()
    reopened._layerImage = roi.layerImageJPEG.flatMap { NSImage(data: $0 as Data) }
    reopened.computeLayerPixels()
    check(roi.pixels?.count == width * height * 4, "\(what): the layer has \(roi.pixels?.count ?? 0) bytes")
    check(reopened.pixels == roi.pixels, "\(what): another picture once reopened")
    let size = roi._layerImage?.size ?? .zero, kept = reopened._layerImage?.size ?? .zero
    check(abs(size.width - CGFloat(width) / 2) < 0.01 && abs(kept.width - size.width) < 0.01 && abs(kept.height - size.height) < 0.01,
          "\(what): a picture of \(size) is of \(kept) once reopened")
    return roi.pixels ?? []
}

/// A picture of `T` samples at 144 pixels an inch: `value` tells those of the pixel at x, y.
func picture<T>(_ colours: NSColorSpaceName, _ samples: Int, alpha: Bool = false, _ format: NSBitmapImageRep.Format = [], _ value: (Int, Int) -> [T]) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: MemoryLayout<T>.size * 8,
                                  samplesPerPixel: samples, hasAlpha: alpha, isPlanar: false, colorSpaceName: colours, bitmapFormat: format,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    for y in 0..<height {
        let row = UnsafeMutableRawPointer(bitmap.bitmapData! + y * bitmap.bytesPerRow).assumingMemoryBound(to: T.self)
        for x in 0..<width { for (i, sample) in value(x, y).enumerated() { row[x * samples + i] = sample } }
    }
    bitmap.size = NSSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2)
    return bitmap
}

/// The colours CoreGraphics draws an opaque file in.
func drawn(_ file: Data) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    context.draw(NSBitmapImageRep(data: file)!.cgImage!, in: CGRect(x: 0, y: 0, width: width, height: height))
    for i in stride(from: 0, to: bytes.count, by: 4) { bytes[i] = 255 }
    return bytes
}
func ramp(_ x: Int, _ y: Int, _ sample: Int) -> Int { (x * 5 + y * 11 + sample * 70) % 256 }
func checkDrawn(_ file: Data, _ what: String) {
    let pixels = layer(file, what), expected = drawn(file)
    let far = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 255
    check(far <= 2 && Set(pixels).count > 40, "\(what): a colour is \(far) away from the one drawn, of \(Set(pixels).count)")
    check(stride(from: 0, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 }, "\(what): the layer is not opaque")
}

let cmyk = picture(.deviceCMYK, 4) { x, y in (0..<4).map { UInt8($0 == 3 ? ramp(x, y, 3) / 2 : ramp(x, y, $0)) } }
checkDrawn(cmyk.representation(using: .jpeg, properties: [.compressionFactor: 1])!, "CMYK JPEG")
checkDrawn(cmyk.tiffRepresentation!, "CMYK TIFF")
for (colours, samples) in [(NSColorSpaceName.deviceRGB, 3), (.deviceWhite, 1)] {
    let half = picture(colours, samples, .floatingPointSamples) { x, y in (0..<samples).map { Float16(ramp(x, y, $0)) / 255 } }
    let single = picture(colours, samples, .floatingPointSamples) { x, y in (0..<samples).map { Float(ramp(x, y, $0)) / 255 } }
    for (bitmap, bits) in [(half, 16), (single, 32)] {
        let file = bitmap.tiffRepresentation!, read = NSBitmapImageRep(data: file)!
        check(read.bitmapFormat.contains(.floatingPointSamples) && read.bitsPerSample == bits, "the TIFF is not of \(bits) bits in floating point")
        checkDrawn(file, "TIFF of \(samples) samples of \(bits) bits in floating point")
    }
}
for (colours, samples) in [(NSColorSpaceName.deviceRGB, 4), (.deviceWhite, 2)] {
    func multiplied(_ x: Int, _ y: Int) -> [Int] {
        let alpha = [255, 128, 0, 64][(x + y) % 4]
        return (0..<samples).map { $0 == samples - 1 ? alpha : ramp(x, y, $0) * alpha / 255 }
    }
    let eight = picture(colours, samples, alpha: true) { x, y in multiplied(x, y).map { UInt8($0) } }
    let sixteen = picture(colours, samples, alpha: true) { x, y in multiplied(x, y).map { UInt16($0 * 257) } }
    for bitmap in [eight, sixteen] {
        let what = "TIFF of \(samples) samples of \(bitmap.bitsPerSample) bits multiplied by the alpha", tiff = bitmap.tiffRepresentation!
        check(!NSBitmapImageRep(data: tiff)!.bitmapFormat.contains(.alphaNonpremultiplied), "\(what): it is not")
        let pixels = layer(tiff, what), png = layer(bitmap.representation(using: .png, properties: [:])!, "PNG of the " + what)
        // The PNG of 16 bits is rounded once more.
        let far = zip(pixels, png).map { abs(Int($0) - Int($1)) }.max() ?? 255
        check(far <= (bitmap === eight ? 0 : 1) && Set(pixels).count > 40, "\(what): \(far) away from the PNG")
    }
}
print(failures == 0 ? "ok" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
"""


def method(name):
    source = LAYER.read_text(encoding='utf-8')
    start = source.index(f'func {name}(')
    return source[start:source.index('\n    }\n', start) + len('\n    }\n')]


def main():
    if shutil.which('xcrun') is None:
        print('skipped: needs xcrun (swiftc)', file=sys.stderr)
        return SKIPPED
    layer = 'import Accelerate\nimport AppKit\nimport IsiXROI\nextension ROI {\nprivate static ' + method('layerBitmap') + method('computeLayerPixels') + method('generateEncodedLayerImage') + '}\n'
    with tempfile.TemporaryDirectory(prefix='horos-roi-layer-pictures-') as directory:
        work = Path(directory)
        files = {'double.swift': DOUBLE, 'layer.swift': layer, 'main.swift': DRIVER}
        for name, text in files.items():
            (work / name).write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-module-name', 'main',
                                '-module-cache-path', str(work / 'cache'), *module_flags('IsiXROI', work / 'modules'),
                                *(str(work / name) for name in files), '-o', str(work / 'check')], capture_output=True, text=True, timeout=400)
        if built.returncode:
            print('FAIL: the layer does not compile with its double\n' + built.stderr[-5000:])
            return 1
        run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stdout.strip() or run.stderr.strip()[-1500:]) + f'\nFAIL: exit {run.returncode}')
            return 1
    print('PASS: PNG, JPEG and TIFF of grey and RGB, with alpha and without, of 8 and 16 bits, CMYK, floating point and colours multiplied by the alpha, make a layer of their own colours, and the same once reopened')
    return 0


if __name__ == '__main__':
    sys.exit(main())
