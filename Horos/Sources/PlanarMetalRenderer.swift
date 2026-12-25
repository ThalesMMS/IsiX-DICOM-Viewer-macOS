//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Metal
import Accelerate
import simd

/// The opacity table the host applies after the window.
///
/// For a scalar image `applyNonLinearWLWWThread:` (DCMPix.m) makes each 8-bit
/// display byte from the calibrated value, reading the image's own WL/WW:
///
///     from  = wl - ww/2                        evaluated in double, stored as float
///     ratio = 4096 / ww                        evaluated in double, stored as float
///     index = clamp(int(ratio * (value - from)), 0, 4095)
///     byte  = 255 * table[index]               truncated
///
/// and `compute8bitRepresentation` inverts the byte afterwards when the display
/// is inverted. `PlanarTransferPass` runs exactly that on the GPU, per source
/// pixel, before any interpolation: the original renderer interpolates these
/// bytes, never the calibrated values under a nonlinear table, and parity with
/// it is the acceptance. The fragment then reads the bytes as an already
/// windowed image, as the original's scalar CLUT program does, and applies the
/// CLUT.
///
/// A colour image takes the table in its 256-entry conversion instead
/// (`compute8bitRepresentation`, the RGB branch), which does not depend on the
/// pixel: it is composed into the CLUT here, so the fragment is unchanged.
struct PlanarTransfer: Equatable {
    /// The host's 4096 floats, unchanged.
    let table: Data
    let from: Float, ratio: Float
    let inverted: Bool

    init(table: Data, level: Float, width: Float, inverted: Bool) {
        self.table = table; self.inverted = inverted
        // The host's expressions, float operands promoted to double and the
        // result rounded back to float on assignment, as C does.
        from = Float(Double(level) - Double(width) / 2)
        ratio = Float(4096 / Double(width))
    }

    /// The RGB conversion's table step, `val = 255.*transferFunctionPtr[val*16]`
    /// on a `long` and clamped to 0...255. The product is double, as the host's
    /// is; a NaN converts to zero, as arm64's conversion does.
    static func rgbByte(_ value: Float) -> UInt8 {
        let product = 255 * Double(value)
        guard !product.isNaN else { return 0 }
        return UInt8(min(255, max(0, product.rounded(.towardZero))))
    }
}

/// What the host bridge asks of the planar renderer for a 2D thick slab: the
/// composite of the volume-rendering slab, here, and the slices a slab is
/// made of, which PlanarThickSlabSlices.swift answers from the rule
/// `computeThickSlab` follows. A slab in mean, maximum or minimum mode never
/// reaches the renderer as slices: the bridge reduces it with the reduction
/// `computeThickSlab` uses (`ThickSlabReduction.slab`) and hands the result
/// over as the frame's pixels.
@objc(HorosPlanarThickSlab)
public final class PlanarThickSlab: NSObject {
    /// The volume-rendering slab's ARGB bytes, composed on the GPU by
    /// `PlanarVolumeSlabPass`: `slices` holds `count` float slices of
    /// `width * height`, in the order of `volumeSliceIndices`, and `level` and
    /// `windowWidth` are the window `setWLWW::` gets. The bridge keeps the
    /// result with the image, as the host keeps its composite in `baseAddr`.
    /// nil when it cannot be composed.
    @objc public static func volumeComposite(slices: Data, count: Int, width: Int, height: Int, level: Float,
                                             windowWidth: Float, tables: Data) -> Data? {
        guard width > 0, height > 0, count >= 1, count <= 2048, level.isFinite, windowWidth.isFinite, windowWidth != 0,
              let device = MTLCreateSystemDefaultDevice() else { return nil }
        let slab = PlanarVolumeSlab(slices: slices, count: count, level: level, width: windowWidth, tables: tables)
        return try? PlanarVolumeSlabPass.shared(for: device).composite(slab, width: width, height: height)
    }
}

/// The 2D viewer's thick slab in volume-rendering mode (modes 4 and 5):
/// `-[ThickSlabVR renderSlab]`'s composite, not VTK's ray cast, which the file
/// no longer calls. Every slice is windowed to bytes by
/// `vImageConvert_PlanarFtoPlanar8`, and each pixel adds, front to back, the
/// opacity table's value of its byte, clipped to what is left of 1, and that
/// opacity times the colour tables' values of the byte. The three sums are
/// converted to bytes by the same vImage call, 0 to 255, under an opaque alpha.
/// Nothing else applies: no opacity table of the image, filter, polarity - the
/// window is inverted instead - or shutter.
struct PlanarVolumeSlab: Equatable {
    /// Every slice composed, the current one included, in the host's order.
    let slices: Data
    let count: Int
    /// The window the host hands `setWLWW::`; negative width when inverted.
    let level: Float, width: Float
    /// ThickSlabVR's opacity, red, green and blue tables, 256 floats each.
    let tables: Data
}

/// One label mask over the slice an image shows: a label per image pixel, 8
/// or 16 bits, rows from the top, and the palette its labels are drawn with,
/// RGBA bytes with straight alpha, 256 labels a row, label 0 never drawn.
/// The keys name the bytes - equal keys, equal bytes - so frames compare
/// their masks, and the pass keeps their textures, without reading them.
struct PlanarMaskPlane: Equatable {
    /// A viewer lays at most four masks, over the DICOM overlays of the image.
    static let maximumCount = 5

    let labels: Data
    let bytesPerLabel: Int
    let width: Int, height: Int
    let palette: Data
    let paletteRows: Int
    let planeKey: String, paletteKey: String
    /// Its labels are strokes, as those of a DICOM overlay: in a picture reduced
    /// to fit, a screen pixel that covers part of one shows it. A mask shows the
    /// label at the pixel's centre, which leaves out a line finer than the pixel.
    var isStrokes = false

    static func == (lhs: PlanarMaskPlane, rhs: PlanarMaskPlane) -> Bool {
        lhs.planeKey == rhs.planeKey && lhs.paletteKey == rhs.paletteKey && lhs.width == rhs.width
            && lhs.height == rhs.height && lhs.bytesPerLabel == rhs.bytesPerLabel && lhs.paletteRows == rhs.paletteRows
    }

    /// Whether the mask covers an image of `width` x `height` pixels and its
    /// bytes are what it says; its textures are never larger than a texture.
    func fits(width imageWidth: Int, height imageHeight: Int) -> Bool {
        width == imageWidth && height == imageHeight && width <= PlanarMetalRenderer.maximumTextureSide
            && height <= PlanarMetalRenderer.maximumTextureSide && (1...2).contains(bytesPerLabel)
            && labels.count == width * height * bytesPerLabel && (1...256).contains(paletteRows)
            && palette.count == paletteRows * 256 * 4 && !planeKey.isEmpty && !paletteKey.isEmpty
    }
}

/// The masks of a snapshot, as the host puts them in its dictionary.
final class PlanarMaskPlanes: NSObject {
    let planes: [PlanarMaskPlane]

    init(_ planes: [PlanarMaskPlane]) {
        self.planes = planes
    }
}

/// Immutable presentation of already decoded host pixels. Coordinates are
/// supplied by DCMView/N3Geometry, not recomputed from DICOM by this renderer.
struct PlanarFrame: Equatable {
    let width: Int, height: Int
    let pixels: Data, clut: Data
    let identifier: String
    let background: Float
    /// How many times larger than the image the uploaded texture is: the
    /// host's enlargement of its 8-bit bytes. A scalar image's float samples
    /// are never enlarged: the fragment interpolates them with a bounded cubic
    /// instead (`window.w` 2).
    let softwareScale: Int
    /// A scalar image's opacity table; nil without one, and for colour, whose
    /// table is already in `clut`.
    let transfer: PlanarTransfer?
    /// Colour bytes whose alpha byte is their own, which no table lays over,
    /// fused or not: the 12-bit LUT mode's packed bytes, and the
    /// volume-rendering slab's composite, opaque.
    let bytesCarryAlpha: Bool
    /// The menu's convolution filter, run on the pixels (a thick slab's arrive
    /// already reduced) before the window and the table; nil without one.
    let convolution: PlanarConvolution?
    /// The host's own 8-bit presentation: with a subtraction or a DICOM
    /// shutter the host prepares these bytes - vImage's half-precision gamma or
    /// window conversion, the polarity, the shutter mask with the CLUT's black
    /// index - and the original renderer draws them. Slab, filter and table are
    /// already in them. One byte per pixel, four for colour; nil otherwise.
    /// Every colour image comes this way: its windowed ARGB bytes.
    let hostBytes: Data?
    /// The table the host lays over a colour image's bytes before they are
    /// interpolated: `vImageTableLookUp_ARGB8888` with the opaque alpha
    /// table and the CLUT, or the CLUT times the channel factors. Alpha, red,
    /// green and blue, 256 bytes each; nil when the host lays none.
    let colourTable: Data?
    var mapping: SIMD4<Float>
    var geometry: SIMD4<Float>
    var window: SIMD4<Float>
    /// The series fused over this one, at most one: its own pixels,
    /// window and CLUT, the CLUT's fourth column the host's alpha table, and a
    /// mapping from this view to its pixels. The host draws it with
    /// `-[DCMView drawRectIn::::::]` after the image, blended source-alpha over
    /// it, through its scalar CLUT program; a colour series as its bytes, whose
    /// alpha byte the fusion's alpha table has set. An array only because
    /// a struct cannot hold a value of its own type.
    private(set) var fusion: [PlanarFrame] = []
    /// The label masks over the slice the image shows, in the order laid:
    /// drawn by `PlanarMaskPass` over the finished picture. Empty without one,
    /// and then nothing more is drawn or bound.
    private(set) var masks: [PlanarMaskPlane] = []

    init(_ value: NSDictionary) throws {
        func fail() -> NSError { NSError(domain: "HorosPlanar", code: 1,
            userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("This image cannot be displayed.", comment: "")]) }
        guard let w = value["width"] as? NSNumber, let h = value["height"] as? NSNumber,
              let data = value["pixels"] as? Data, var table = value["clut"] as? Data,
              let id = value["frameIdentity"] as? String, !id.isEmpty,
              let points = value["screenToPixel"] as? [NSNumber], points.count == 6,
              let size = value["viewSize"] as? [NSNumber], size.count == 2,
              let level = value["level"] as? NSNumber, let ww = value["widthWindow"] as? NSNumber
        else { throw fail() }
        width = w.intValue; height = h.intValue
        // Past the largest texture the device makes the layer is read from a
        // buffer; DICOM's rows and columns stop at 65535.
        guard width > 0, height > 0, width <= 65535, height <= 65535,
              VolumeAllocation.byteCount(width: width, height: height, slices: 1, bytesPerVoxel: 4) == data.count,
              table.count == 1024, points.allSatisfy({ $0.floatValue.isFinite }),
              size.allSatisfy({ $0.floatValue.isFinite && $0.floatValue > 0 }),
              level.floatValue.isFinite, ww.floatValue.isFinite, abs(ww.floatValue) > 0
        else { throw fail() }
        let isColor = (value["isColor"] as? NSNumber)?.boolValue == true
        let nearest = (value["nearest"] as? NSNumber)?.boolValue == true
        var hostBytes: Data?
        if let bytes = value["hostBytes"] {
            guard let presented = bytes as? Data, presented.count == width * height * (isColor ? 4 : 1) else { throw fail() }
            hostBytes = presented
        }
        let bytesCarryAlpha = (value["bytesCarryAlpha"] as? NSNumber)?.boolValue == true
        guard !bytesCarryAlpha || (isColor && hostBytes != nil && value["colourTable"] == nil) else { throw fail() }
        var colourTable: Data?
        if let tables = value["colourTable"] {
            guard isColor, hostBytes != nil, let bytes = tables as? Data, bytes.count == 1024 else { throw fail() }
            colourTable = bytes
        }
        var transfer: PlanarTransfer?
        if hostBytes == nil, let function = value["transferFunction"] {
            guard let floats = function as? Data, floats.count == 4096 * MemoryLayout<Float>.size,
                  let transferLevel = (value["transferLevel"] as? NSNumber)?.floatValue,
                  let transferWidth = (value["transferWidth"] as? NSNumber)?.floatValue,
                  transferLevel.isFinite, transferWidth.isFinite, transferWidth != 0
            else { throw fail() }
            if isColor {
                // The host maps each channel through T(L(value)) and then the
                // CLUT, so the CLUT entry the fragment reads for L is CLUT(T(L)).
                let composed = table
                floats.withUnsafeBytes { raw in
                    let values = raw.bindMemory(to: Float.self)
                    for index in 0..<256 {
                        let entry = Int(PlanarTransfer.rgbByte(values[index * 16]))
                        for channel in 0..<3 { table[4 * index + channel] = composed[4 * entry + channel] }
                    }
                }
            } else {
                transfer = PlanarTransfer(table: floats, level: transferLevel, width: transferWidth,
                    inverted: (value["transferInverted"] as? NSNumber)?.boolValue == true)
            }
        }
        var convolution: PlanarConvolution?
        if hostBytes == nil, let size = value["convolutionSize"] {
            guard let n = (size as? NSNumber)?.intValue, let kernel = value["convolutionKernel"] as? Data,
                  kernel.count == 25 * MemoryLayout<Float>.size,
                  let normalization = (value["convolutionNormalization"] as? NSNumber)?.floatValue,
                  let made = PlanarConvolution(size: n, kernel: kernel.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) },
                                               normalization: normalization, colour: isColor)
            else { throw fail() }
            convolution = made
        }
        pixels = data; clut = table; identifier = id; self.transfer = transfer; self.convolution = convolution
        self.hostBytes = hostBytes
        self.bytesCarryAlpha = bytesCarryAlpha
        self.colourTable = colourTable
        background = (value["background"] as? NSNumber)?.boolValue == true ? 1 : 0
        let hostScale = (value["softwareScale"] as? NSNumber)?.intValue ?? 1
        // The host enlarges only small images; an enlarged one stays a texture.
        guard (1...3).contains(hostScale), hostScale == 1 || (width * hostScale <= 16384 &&
              height * hostScale <= 16384 && data.count <= 512 * 1024 * 1024 / (hostScale * hostScale))
        else { throw fail() }
        mapping = SIMD4(points[0].floatValue, points[1].floatValue,
                        points[2].floatValue - points[0].floatValue,
                        points[3].floatValue - points[1].floatValue)
        geometry = SIMD4(points[4].floatValue - points[0].floatValue,
                         points[5].floatValue - points[1].floatValue, size[0].floatValue, size[1].floatValue)
        // The table's bytes are the window's output; the fragment reads them the
        // way the original's scalar CLUT program reads host-prepared bytes, with
        // level 0.5 and width 1, polarity already in the bytes.
        // Host bytes are drawn as the host's are: scalar through the level 0.5,
        // width 1 read of the table path; colour as the fixed-function texture
        // draws them, the interpolated bytes themselves (window.z 2).
        // Polarity, mask and table are already in the bytes.
        if hostBytes != nil {
            window = isColor ? SIMD4(127.5, 255, 2, nearest ? 1 : 0) : SIMD4(0.5, 1, 0, nearest ? 1 : 0)
        } else {
            window = transfer == nil ? SIMD4(level.floatValue, ww.floatValue, isColor ? 1 : 0, nearest ? 1 : 0)
                                     : SIMD4(0.5, 1, 0, nearest ? 1 : 0)
        }
        // The host enlarges a scalar image's samples or bytes, and a colour
        // image's bytes; never with nearest sampling, which turns it off.
        let sampling = window
        guard hostScale == 1 || (sampling.w == 0 && (sampling.z == 0 || hostBytes != nil)) else { throw fail() }
        // The enlargement of a scalar image's float samples, Lanczos in HU
        // before the window, rang across an edge of thousands of HU: the
        // padding a CT writes outside its field of view (-8192 HU on one
        // scanner) turned the edge of the field into a dotted ring, and the
        // body it cuts into white streaks. The fragment interpolates those
        // samples itself, with a Catmull-Rom over the samples held within the
        // window widened by half its width on each side and kept within the four
        // texels a linear sample reads: no edge overshoots, whatever the window,
        // an edge against a value far outside the window is smoothed, and the
        // window is still a uniform. Bytes keep the host's enlargement: windowed already,
        // they cannot leave the window.
        let boundedCubic = hostScale > 1 && hostBytes == nil && transfer == nil && sampling.z == 0
        softwareScale = boundedCubic ? 1 : hostScale
        if boundedCubic { window.w = 2 }
        guard [mapping.x,mapping.y,mapping.z,mapping.w,geometry.x,geometry.y,geometry.z,geometry.w,
               window.x-window.y*0.5].allSatisfy({ $0.isFinite }) else { throw fail() }
        if window.z != 0 {
            let span = ((window.x + window.y*0.5) - (window.x - window.y*0.5)).rounded(.towardZero)
            guard span.isFinite, abs(span) >= 1 else { throw fail() }
        }
        if let fused = value["fusion"] {
            // A scalar series, as the host's CLUT program draws it, or colour
            // bytes, blended with their alpha byte: a colour series'
            // tabled by the fusion's alpha table, a volume-rendering slab's
            // composite, opaque, and the 12-bit LUT mode's packed bytes, whose
            // fourth byte the host uses as it is. One carrying a fusion of its
            // own is not drawn here.
            guard let layer = fused as? NSDictionary, let frame = try? PlanarFrame(layer), frame.fusion.isEmpty,
                  frame.window.z == 0 || (frame.window.z > 1.5 && (frame.colourTable != nil || frame.bytesCarryAlpha))
            else { throw fail() }
            fusion = [frame]
        }
        if let laid = value["masks"] {
            guard let list = laid as? PlanarMaskPlanes, list.planes.count <= PlanarMaskPlane.maximumCount,
                  list.planes.allSatisfy({ $0.fits(width: width, height: height) }) else { throw fail() }
            masks = list.planes
        }
    }

    /// This frame without the series fused over it: what its own textures hold.
    var unfused: PlanarFrame {
        var frame = self
        frame.fusion = []
        return frame
    }

    /// Equality of the inputs that actually reach `uploadPixels`, independent of presentation.
    /// Host bytes already include slab/filter/window; their optional colour table is applied here.
    /// With floats, convolution and transfer are part of the upload, while ordinary WL/WW,
    /// mapping and the shader CLUT are uniforms/resources applied after sampling. A thick
    /// slab is in the floats themselves: the bridge hands it over reduced.
    func hasSameUpload(as other: PlanarFrame) -> Bool {
        guard width == other.width, height == other.height, softwareScale == other.softwareScale,
              (window.z == 0) == (other.window.z == 0) else { return false }
        if let hostBytes {
            return hostBytes == other.hostBytes && (window.z == 0 || colourTable == other.colourTable)
        }
        return other.hostBytes == nil && pixels == other.pixels
            && convolution == other.convolution && transfer == other.transfer
    }

    /// The pixels both backends upload, and their format: the host's float
    /// samples, its ARGB bytes, or, with an opacity table, the display bytes
    /// `PlanarTransferPass` made from the float samples. An enlarged table image
    /// is enlarged after the table, from those bytes, as the host enlarges its
    /// 8-bit buffer (`vImageScale_Planar8`, the same flags). A thick slab's
    /// samples arrive already reduced, as `-[DCMPix computefImage]` reduces
    /// them before anything else: the host windows, tables and enlarges the
    /// reduction. A convolution filter runs on those samples, then the table.
    /// Colour host bytes are tabled, then enlarged, in the order and with the
    /// vImage calls of `loadTextureIn:`.
    func uploadPixels(device: MTLDevice) throws -> (pixels: Data, format: MTLPixelFormat, bytesPerPixel: Int) {
        if let hostBytes {
            if window.z != 0 {
                var bytes = hostBytes
                if let colourTable { bytes = try PlanarFrame.lookUp(bytes: bytes, tables: colourTable, width: width, height: height) }
                return (try PlanarFrame.enlargeARGB(bytes: bytes, width: width, height: height, scale: softwareScale), .rgba8Unorm, 4)
            }
            return (try PlanarFrame.enlarge(bytes: hostBytes, width: width, height: height, scale: softwareScale), .r8Unorm, 1)
        }
        var samples = pixels
        if let convolution, let transfer, softwareScale == 1, !convolution.colour {
            let bytes = try PlanarConvolutionPass.shared(for: device).apply(convolution, transfer: transfer,
                                                                            to: samples, width: width, height: height)
            return (bytes, .r8Unorm, 1)
        }
        if let convolution {
            samples = try PlanarConvolutionPass.shared(for: device).apply(convolution, to: samples, width: width, height: height)
        }
        // Float samples go up as they are: the fragment interpolates them.
        guard let transfer else { return (samples, window.z == 0 ? .r32Float : .rgba8Unorm, 4) }
        let bytes = try PlanarTransferPass.shared(for: device).apply(transfer, to: samples, count: width * height)
        return (try PlanarFrame.enlarge(bytes: bytes, width: width, height: height, scale: softwareScale), .r8Unorm, 1)
    }

    /// The host's table over a colour image's ARGB bytes,
    /// `vImageTableLookUp_ARGB8888` with the alpha, red, green and blue tables.
    static func lookUp(bytes: Data, tables: Data, width: Int, height: Int) throws -> Data {
        guard bytes.count == width * height * 4, tables.count == 1024 else { throw PlanarMetalRenderer.failure() }
        var result = Data(count: bytes.count)
        // vImage reads the source through a mutable pointer it never writes:
        // no copy of the bytes to get one.
        let status = result.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBytes { source in
                tables.withUnsafeBytes { table in
                    var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: width * 4)
                    var to = vImage_Buffer(data: destination.baseAddress!, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: width * 4)
                    let entries = table.bindMemory(to: Pixel_8.self)
                    return vImageTableLookUp_ARGB8888(&from, &to, entries.baseAddress!, entries.baseAddress! + 256,
                                                      entries.baseAddress! + 512, entries.baseAddress! + 768, vImage_Flags(kvImageNoFlags))
                }
            }
        }
        guard status == kvImageNoError else { throw PlanarMetalRenderer.failure() }
        return result
    }

    /// The host's enlargement of a colour image's bytes, `vImageScale_ARGB8888`
    /// with no flags; the bytes as they are at 1x.
    static func enlargeARGB(bytes: Data, width: Int, height: Int, scale: Int) throws -> Data {
        guard scale > 1 else { return bytes }
        let w = width * scale, h = height * scale
        var result = Data(count: w * h * 4)
        let status = result.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBytes { source in
                var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width * 4)
                var to = vImage_Buffer(data: destination.baseAddress!, height: vImagePixelCount(h),
                    width: vImagePixelCount(w), rowBytes: w * 4)
                return vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        guard status == kvImageNoError else { throw PlanarMetalRenderer.failure() }
        return result
    }

    /// The host's enlargement of an 8-bit image, `vImageScale_Planar8` with no
    /// flags; the bytes as they are at 1x.
    static func enlarge(bytes: Data, width: Int, height: Int, scale: Int) throws -> Data {
        guard scale > 1 else { return bytes }
        let w = width * scale, h = height * scale
        var input = bytes, result = Data(count: w * h)
        let status = result.withUnsafeMutableBytes { destination in
            input.withUnsafeMutableBytes { source in
                var from = vImage_Buffer(data: source.baseAddress!, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width)
                var to = vImage_Buffer(data: destination.baseAddress!, height: vImagePixelCount(h),
                    width: vImagePixelCount(w), rowBytes: w)
                return vImageScale_Planar8(&from, &to, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        guard status == kvImageNoError else { throw PlanarMetalRenderer.failure() }
        return result
    }
}

/// A convolution filter from the 2D viewer's menu, where the host runs it:
/// on the source values, after a thick slab and before the window, the opacity
/// table and any enlargement (`-[DCMPix computefImage]`; for colour, on the ARGB
/// bytes before the window table). The host calls vImage, with edge extension
/// and the kernel applied as a correlation, not flipped:
///
/// - scalar, `vImageConvolve_PlanarF`, the kernel divided by the normalisation
///   in float (as it is when that is zero); DCMPix then writes the source's first
///   value over the whole first row. vImage sums in an order of its own, so the
///   pass is not bit for bit: it sums each window row by row, one rounding per
///   product and per sum, which stays within the float summation bound of
///   vImage's result (`tests/test-planar-convolution.py`);
/// - colour, the first byte left alone and a divisor of zero treated as one.
///   Integral filters match `vImageConvolve_ARGB8888` exactly. Fractional
///   filters divide the float sum before rounding to the nearest byte.
struct PlanarConvolution: Equatable {
    let size: Int
    let colour: Bool
    /// The host normalizes scalar weights up front and colour sums at the end.
    let weights: [Float]
    let divisor: Float
    let integral: Bool

    init?(size: Int, kernel: [Float], normalization: Float, colour: Bool) {
        guard size >= 1, size <= 5, size % 2 == 1, kernel.count >= size * size, normalization.isFinite,
              Double(abs(normalization)) < 2_147_483_647, kernel.prefix(size * size).allSatisfy({ $0.isFinite && abs($0) < 32768 })
        else { return nil }
        self.size = size
        self.colour = colour
        let used = Array(kernel.prefix(size * size))
        weights = colour || normalization == 0 ? used : used.map { $0 / normalization }
        divisor = normalization == 0 ? 1 : normalization
        integral = colour && Int32(exactly: divisor) != nil && used.allSatisfy { Int16(exactly: $0) != nil }
    }
}

/// Runs `PlanarConvolution` on the GPU, compiled with safe math. One compiled
/// pass per device, shared by both backends.
final class PlanarConvolutionPass {
    static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct ConvolutionParams { uint width; uint height; uint size; float divisor; uint integral; };
    // vImageConvolve_PlanarF with edge extension: a correlation over the clamped
    // neighbourhood, summed row by row. DCMPix then writes the source's first
    // value over the first row.
    kernel void planarConvolveScalar(device const float *source [[buffer(0)]], constant float *weights [[buffer(1)]],
        device float *destination [[buffer(2)]], constant ConvolutionParams &p [[buffer(3)]],
        uint2 id [[thread_position_in_grid]]) {
        if (id.x >= p.width || id.y >= p.height) return;
        int n = int(p.size), radius = n / 2;
        float sum = 0.0f;
        for (int j = 0; j < n; ++j) {
            uint y = uint(clamp(int(id.y) + j - radius, 0, int(p.height) - 1));
            for (int i = 0; i < n; ++i) {
                uint x = uint(clamp(int(id.x) + i - radius, 0, int(p.width) - 1));
                sum = sum + source[y * p.width + x] * weights[j * n + i];
            }
        }
        destination[id.y * p.width + id.x] = id.y == 0 ? source[0] : sum;
    }
    // Extend the edges and keep the alpha of the centre pixel. The integer
    // path matches vImage even when a large sum would lose float precision.
    kernel void planarConvolveARGB(device const uchar4 *source [[buffer(0)]], constant float *weights [[buffer(1)]],
        device uchar4 *destination [[buffer(2)]], constant ConvolutionParams &p [[buffer(3)]],
        uint2 id [[thread_position_in_grid]]) {
        if (id.x >= p.width || id.y >= p.height) return;
        int n = int(p.size), radius = n / 2;
        int3 sum = int3(0);
        float3 weighted = float3(0);
        for (int j = 0; j < n; ++j) {
            uint y = uint(clamp(int(id.y) + j - radius, 0, int(p.height) - 1));
            for (int i = 0; i < n; ++i) {
                uint x = uint(clamp(int(id.x) + i - radius, 0, int(p.width) - 1));
                uchar3 rgb = source[y * p.width + x].yzw;
                float weight = weights[j * n + i];
                if (p.integral) sum += int3(rgb) * int(weight);
                else weighted += float3(rgb) * weight;
            }
        }
        uchar3 value;
        if (p.integral) {
            int divisor = int(p.divisor);
            value = uchar3(clamp((sum + divisor / 2) / divisor, 0, 255));
        } else {
            value = uchar3(clamp(round(weighted / p.divisor), 0.0f, 255.0f));
        }
        uint index = id.y * p.width + id.x;
        destination[index] = uchar4(source[index].x, value);
    }
    """#

    private static let lock = NSLock()
    // nonisolated(unsafe): read and written only inside `lock.withLock`, as every
    // use below shows. Remove when the lock becomes a Mutex that holds it.
    nonisolated(unsafe) private static var passes: [UInt64: PlanarConvolutionPass] = [:]

    /// A compilation that fails is not remembered.
    static func shared(for device: MTLDevice) throws -> PlanarConvolutionPass {
        try lock.withLock {
            if let existing = passes[device.registryID] { return existing }
            let created = try PlanarConvolutionPass(device: device)
            passes[device.registryID] = created
            return created
        }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let scalar: MTLComputePipelineState
    private let argb: MTLComputePipelineState

    private init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw PlanarMetalRenderer.failure() }
        self.queue = queue
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let library = try device.makeLibrary(source: Self.shader, options: options)
        guard let scalarFunction = library.makeFunction(name: "planarConvolveScalar"),
              let argbFunction = library.makeFunction(name: "planarConvolveARGB") else { throw PlanarMetalRenderer.failure() }
        scalar = try device.makeComputePipelineState(function: scalarFunction)
        argb = try device.makeComputePipelineState(function: argbFunction)
    }

    /// The filtered image: floats for a scalar image, ARGB bytes for colour, the
    /// same size and layout as `samples`.
    func apply(_ convolution: PlanarConvolution, to samples: Data, width: Int, height: Int) throws -> Data {
        try apply(convolution, transfer: nil, to: samples, width: width, height: height)
    }

    /// Separate encoders in one tracked command buffer preserve the dependency
    /// without reading the intermediate float image back to the CPU.
    func apply(_ convolution: PlanarConvolution, transfer: PlanarTransfer?, to samples: Data,
               width: Int, height: Int) throws -> Data {
        guard width > 0, height > 0, samples.count == width * height * 4,
              transfer == nil || !convolution.colour,
              let source = samples.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                       options: .storageModeShared) }),
              let destination = device.makeBuffer(length: samples.count, options: .storageModeShared),
              let command = queue.makeCommandBuffer() else { throw PlanarMetalRenderer.failure() }
        try encode(convolution, source: source, destination: destination, width: width, height: height, command: command)
        let result: MTLBuffer
        if let transfer {
            result = try PlanarTransferPass.shared(for: device).encode(transfer, source: destination,
                                                                       count: width * height, command: command)
        } else { result = destination }
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
        return Data(bytes: result.contents(), count: transfer == nil ? samples.count : width * height)
    }

    private func encode(_ convolution: PlanarConvolution, source: MTLBuffer, destination: MTLBuffer,
                        width: Int, height: Int, command: MTLCommandBuffer) throws {
        guard let encoder = command.makeComputeCommandEncoder() else { throw PlanarMetalRenderer.failure() }
        struct Params { var width: UInt32; var height: UInt32; var size: UInt32; var divisor: Float; var integral: UInt32 }
        var parameters = Params(width: UInt32(width), height: UInt32(height), size: UInt32(convolution.size),
                                divisor: convolution.divisor, integral: convolution.integral ? 1 : 0)
        let pipeline = convolution.colour ? argb : scalar
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(source, offset: 0, index: 0)
        var weights = convolution.weights
        encoder.setBytes(&weights, length: weights.count * MemoryLayout<Float>.stride, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 2)
        encoder.setBytes(&parameters, length: MemoryLayout<Params>.stride, index: 3)
        let side = 16
        encoder.dispatchThreadgroups(MTLSize(width: (width + side - 1) / side, height: (height + side - 1) / side, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: side, height: side, depth: 1))
        encoder.endEncoding()
    }
}

/// The volume-rendering slab's composite on the GPU. The window and the
/// final conversion are the host's own vImage calls, which have no closed form
/// (`vImageConvert_PlanarFtoPlanar8`): the slices are windowed to bytes
/// here, the kernel composes them, one thread a pixel, and the three sums come
/// back to be converted as the host converts them. The kernel runs the host's
/// loop in its order with its operations: the clip, the subtraction, and each
/// sum a fused multiply-add, which clang emits for `+= opacity * table` in the
/// host's Debug and Release builds. Safe math keeps them as written. A pixel
/// stops once nothing of its opacity is left, where every later slice would add
/// zero; the host stops four pixels at a time, when all four have none left.
final class PlanarVolumeSlabPass {
    static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    kernel void planarVolumeSlab(device const uchar *slices [[buffer(0)]], device const float *tables [[buffer(1)]],
        device float *sums [[buffer(2)]], constant uint2 &p [[buffer(3)]], uint id [[thread_position_in_grid]]) {
        uint size = p.x;
        if (id >= size) return;
        float left = 1.0f, red = 0.0f, green = 0.0f, blue = 0.0f;
        for (uint slice = 0; slice < p.y; ++slice) {
            uint value = slices[slice * size + id];
            float opacity = tables[value];
            if (opacity > left) opacity = left;
            left -= opacity;
            red = fma(opacity, tables[256 + value], red);
            green = fma(opacity, tables[512 + value], green);
            blue = fma(opacity, tables[768 + value], blue);
            if (left == 0.0f) break;
        }
        sums[id] = red; sums[size + id] = green; sums[2 * size + id] = blue;
    }
    """#

    private static let lock = NSLock()
    // nonisolated(unsafe): read and written only inside `lock.withLock`, as every
    // use below shows. Remove when the lock becomes a Mutex that holds it.
    nonisolated(unsafe) private static var passes: [UInt64: PlanarVolumeSlabPass] = [:]

    static func shared(for device: MTLDevice) throws -> PlanarVolumeSlabPass {
        try lock.withLock {
            if let existing = passes[device.registryID] { return existing }
            let created = try PlanarVolumeSlabPass(device: device)
            passes[device.registryID] = created
            return created
        }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    /// The windowed slices, the sums and their bytes, kept from one draw to the
    /// next: scrolling composes a new slab every frame, and new buffers of that
    /// size cost the allocator more than the composite. Serialised: both
    /// backends share the pass.
    private let lock = NSLock()
    private var scratch: (bytes: MTLBuffer, sums: MTLBuffer, planes: MTLBuffer)?

    private init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw PlanarMetalRenderer.failure() }
        self.queue = queue
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let library = try device.makeLibrary(source: Self.shader, options: options)
        guard let function = library.makeFunction(name: "planarVolumeSlab") else { throw PlanarMetalRenderer.failure() }
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// Buffers at least this large, the ones kept when they are.
    private func buffers(slices: Int, size: Int) throws -> (bytes: MTLBuffer, sums: MTLBuffer, planes: MTLBuffer) {
        if let kept = scratch, kept.bytes.length >= slices * size, kept.sums.length >= 3 * size * MemoryLayout<Float>.size,
           kept.planes.length >= 4 * size { return kept }
        guard let bytes = device.makeBuffer(length: slices * size, options: .storageModeShared),
              let sums = device.makeBuffer(length: 3 * size * MemoryLayout<Float>.size, options: .storageModeShared),
              let planes = device.makeBuffer(length: 4 * size, options: .storageModeShared) else { throw PlanarMetalRenderer.failure() }
        scratch = (bytes, sums, planes)
        return (bytes, sums, planes)
    }

    /// The slab's ARGB bytes, `width * height` pixels in the host's row order.
    func composite(_ slab: PlanarVolumeSlab, width: Int, height: Int) throws -> Data {
        try lock.withLock { try compose(slab, width: width, height: height) }
    }

    private func compose(_ slab: PlanarVolumeSlab, width: Int, height: Int) throws -> Data {
        let size = width * height
        guard size > 0, slab.count >= 1, slab.slices.count == slab.count * size * MemoryLayout<Float>.size,
              slab.tables.count == 1024 * MemoryLayout<Float>.size,
              let tables = slab.tables.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                           options: .storageModeShared) })
        else { throw PlanarMetalRenderer.failure() }
        let (bytes, sums, planeBuffer) = try buffers(slices: slab.count, size: size)
        // setWLWW::, over every slice at once.
        let windowed = slab.slices.withUnsafeBytes { source -> vImage_Error in
            var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!),
                height: vImagePixelCount(height * slab.count), width: vImagePixelCount(width), rowBytes: width * 4)
            var to = vImage_Buffer(data: bytes.contents(), height: vImagePixelCount(height * slab.count),
                width: vImagePixelCount(width), rowBytes: width)
            return vImageConvert_PlanarFtoPlanar8(&from, &to, slab.level + slab.width / 2, slab.level - slab.width / 2,
                                                  vImage_Flags(kvImageNoFlags))
        }
        guard windowed == kvImageNoError, let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw PlanarMetalRenderer.failure() }
        var parameters = SIMD2<UInt32>(UInt32(size), UInt32(slab.count))
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(bytes, offset: 0, index: 0)
        encoder.setBuffer(tables, offset: 0, index: 1)
        encoder.setBuffer(sums, offset: 0, index: 2)
        encoder.setBytes(&parameters, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 3)
        let group = min(pipeline.maxTotalThreadsPerThreadgroup, 256)
        encoder.dispatchThreadgroups(MTLSize(width: (size + group - 1) / group, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: group, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
        // renderSlab's conversion: each sum to a byte, 0 to 255, under an opaque alpha.
        var result = Data(count: 4 * size)
        let status = { () -> vImage_Error in
            let base = planeBuffer.contents()
            memset(base, 255, size)
            for channel in 0..<3 {
                var from = vImage_Buffer(data: sums.contents() + channel * size * MemoryLayout<Float>.size,
                    height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
                var to = vImage_Buffer(data: base + (channel + 1) * size, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width)
                let converted = vImageConvert_PlanarFtoPlanar8(&from, &to, 255, 0, vImage_Flags(kvImageNoFlags))
                if converted != kvImageNoError { return converted }
            }
            return result.withUnsafeMutableBytes { destination in
                var alpha = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var red = vImage_Buffer(data: base + size, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var green = vImage_Buffer(data: base + 2 * size, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var blue = vImage_Buffer(data: base + 3 * size, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var argb = vImage_Buffer(data: destination.baseAddress!, height: vImagePixelCount(height),
                    width: vImagePixelCount(width), rowBytes: width * 4)
                return vImageConvert_Planar8toARGB8888(&alpha, &red, &green, &blue, &argb, vImage_Flags(kvImageNoFlags))
            }
        }()
        guard status == kvImageNoError else { throw PlanarMetalRenderer.failure() }
        return result
    }
}

/// Window, opacity table and polarity for a scalar image, on the GPU.
///
/// One thread per source pixel writes the byte `applyNonLinearWLWWThread:`
/// writes, with the same float operations: the subtraction, then the product
/// with `ratio`, truncated and clamped to the 4096 entries. The 255 scale is a
/// float product here and a double one in the host; for a table value in
/// [0, 1] both truncate to the same byte, because a float product that rounds up
/// to an integer would need the exact one within half an ulp below it, which
/// 255 times a float in [0, 1) never is. Outside [0, 1] the host's conversion
/// has no defined result (it differs between its Debug and Release builds);
/// this pass clamps, as the host's RGB conversion does. Safe math keeps the
/// operations IEEE and NaN a value, as the host's arm64 conversion treats it:
/// index 0.
final class PlanarTransferPass {
    static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct TransferParams { float from; float ratio; uint count; uint inverted; };
    kernel void planarTransfer(device const float *source [[buffer(0)]], device const float *table [[buffer(1)]],
        device uchar *destination [[buffer(2)]], constant TransferParams &p [[buffer(3)]],
        uint id [[thread_position_in_grid]]) {
        if (id >= p.count) return;
        float scaled = p.ratio * (source[id] - p.from);
        int index = isnan(scaled) ? 0 : int(clamp(scaled, 0.0f, 4095.0f));
        float product = 255.0f * table[index];
        uchar value = isnan(product) ? 0 : uchar(clamp(product, 0.0f, 255.0f));
        destination[id] = p.inverted != 0 ? 255 - value : value;
    }
    """#

    private static let lock = NSLock()
    // nonisolated(unsafe): read and written only inside `lock.withLock`, as every
    // use below shows. Remove when the lock becomes a Mutex that holds it.
    nonisolated(unsafe) private static var passes: [UInt64: PlanarTransferPass] = [:]

    /// One compiled pass per device, shared by both backends. A compilation
    /// that fails is not remembered.
    static func shared(for device: MTLDevice) throws -> PlanarTransferPass {
        try lock.withLock {
            if let existing = passes[device.registryID] { return existing }
            let created = try PlanarTransferPass(device: device)
            passes[device.registryID] = created
            return created
        }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    private init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw PlanarMetalRenderer.failure() }
        self.queue = queue
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let library = try device.makeLibrary(source: Self.shader, options: options)
        guard let function = library.makeFunction(name: "planarTransfer") else { throw PlanarMetalRenderer.failure() }
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// The display bytes of `count` float samples, in source order.
    func apply(_ transfer: PlanarTransfer, to samples: Data, count: Int) throws -> Data {
        guard count > 0, samples.count == count * MemoryLayout<Float>.size,
              let source = samples.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                       options: .storageModeShared) }),
              let command = queue.makeCommandBuffer() else { throw PlanarMetalRenderer.failure() }
        let destination = try encode(transfer, source: source, count: count, command: command)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? PlanarMetalRenderer.failure() }
        return Data(bytes: destination.contents(), count: count)
    }

    /// The command retains both the lookup table and output until completion.
    func encode(_ transfer: PlanarTransfer, source: MTLBuffer, count: Int, command: MTLCommandBuffer) throws -> MTLBuffer {
        guard count > 0, source.length >= count * MemoryLayout<Float>.size,
              transfer.table.count == 4096 * MemoryLayout<Float>.size,
              let table = transfer.table.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                             options: .storageModeShared) }),
              let destination = device.makeBuffer(length: count, options: .storageModeShared),
              let encoder = command.makeComputeCommandEncoder() else { throw PlanarMetalRenderer.failure() }
        struct Params { var from: Float; var ratio: Float; var count: UInt32; var inverted: UInt32 }
        var parameters = Params(from: transfer.from, ratio: transfer.ratio, count: UInt32(count),
                                inverted: transfer.inverted ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(source, offset: 0, index: 0)
        encoder.setBuffer(table, offset: 0, index: 1)
        encoder.setBuffer(destination, offset: 0, index: 2)
        encoder.setBytes(&parameters, length: MemoryLayout<Params>.stride, index: 3)
        let group = min(pipeline.maxTotalThreadsPerThreadgroup, 256)
        encoder.dispatchThreadgroups(MTLSize(width: (count + group - 1) / group, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: group, height: 1, depth: 1))
        encoder.endEncoding()
        return destination
    }
}

/// The textures of a frame and of the series fused over it, which both
/// backends draw. A layer that did not change keeps the textures it has, so
/// moving the fusion factor, which changes only the fused CLUT's alpha column,
/// uploads only the changed resources. Textures are never written after they are made,
/// so one an earlier submission is still reading can be kept.
struct PlanarTextures {
    let frame: PlanarFrame
    let image: MTLTexture, clut: MTLTexture
    /// The image's pixels when they are larger than any texture; `image`
    /// is then a placeholder that keeps its binding valid.
    let buffer: PlanarBufferSource?
    let fused: PlanarLayerTextures?

    init(_ frame: PlanarFrame, reusing previous: PlanarTextures?, device: MTLDevice) throws {
        let own = try PlanarMetalRenderer.makeLayer(for: frame.unfused, device: device,
            reusing: previous.map { PlanarLayerTextures(image: $0.image, clut: $0.clut, buffer: $0.buffer) },
            previousFrame: previous?.frame.unfused)
        (image, clut, buffer) = (own.image, own.clut, own.buffer)
        if let layer = frame.fusion.first {
            fused = try PlanarMetalRenderer.makeLayer(for: layer, device: device,
                reusing: previous?.fused, previousFrame: previous?.frame.fusion.first)
        } else {
            fused = nil
        }
        self.frame = frame
    }

    /// Every resource a submission of these textures reads.
    var resources: [MTLResource] {
        var list: [MTLResource] = [image, clut]
        if let buffer { list.append(buffer.pixels) }
        if let fused {
            list += [fused.image, fused.clut]
            if let buffer = fused.buffer { list.append(buffer.pixels) }
        }
        return list
    }
}

/// One layer on the GPU: its pixels, as a texture or a buffer, and its CLUT.
struct PlanarLayerTextures {
    let image: MTLTexture, clut: MTLTexture
    let buffer: PlanarBufferSource?
}

/// A layer's pixels in a buffer: larger than the largest texture the
/// device makes, the way the original renderer tiles such an image into
/// several textures. The fragment reads texels from it with the arithmetic it
/// uses on a texture: the scalar interpolation is computed in float either
/// way, colour bytes are interpolated in float here where a texture's sampler
/// quantizes its weights.
struct PlanarBufferSource {
    let pixels: MTLBuffer
    /// Width, height, and the texel format: 0 float, 1 one byte, 2 four bytes.
    let info: SIMD4<UInt32>

    static func format(_ pixelFormat: MTLPixelFormat) -> UInt32? {
        switch pixelFormat {
        case .r32Float: return 0
        case .r8Unorm: return 1
        case .rgba8Unorm: return 2
        default: return nil
        }
    }
}

/// The scalar sampling -> window -> CLUT order follows the donor fork's planar
/// fragment shader; provenance in NOTICE. Host decoding, geometry and sessions
/// are deliberately not imported from it.
final class PlanarMetalRenderer {
    static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct Params { float4 mapping; float4 geometry; float4 window; float4 output; };
    struct Vertex { float4 position [[position]]; };
    vertex Vertex planarVertex(uint id [[vertex_id]]) {
        const float2 p[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
        Vertex v; v.position=float4(p[id],0,1); return v;
    }
    // What a sample becomes: the window and the CLUT, alpha from the CLUT's
    // fourth column.
    static float4 planarColour(float4 sampled, constant Params &p, texture2d<float, access::read> clut) {
        float minimum=p.window.x-p.window.y*0.5;
        // The host's colour bytes, tabled and windowed already: the interpolated
        // bytes are the colour, as the fixed-function texture draws them,
        // and the interpolated alpha byte the fused layer's blend factor.
        if(p.window.z > 1.5) return float4(sampled.gba,sampled.r);
        if(p.window.z != 0) {
            // DCMPix's RGB conversion table truncates both its window span
            // (long diff = max-min) and each index before the discrete CLUT.
            float span=trunc((p.window.x+p.window.y*0.5)-minimum);
            float3 rgb=clamp((sampled.gba*255.0-minimum)*255.0/span,0.0,255.0);
            uint3 index=uint3(rgb);
            return float4(clut.read(uint2(index.r,0)).r,clut.read(uint2(index.g,0)).g,
                          clut.read(uint2(index.b,0)).b,1);
        }
        if(!isfinite(sampled.r))return float4(0,0,0,0);
        float normalized=clamp((sampled.r-minimum)/p.window.y,0.0,1.0);
        return clut.read(uint2(uint(normalized*255.0+0.5),0));
    }
    // Catmull-Rom weights of the four texels at offsets -1, 0, 1, 2 for a
    // fraction t: (0, 1, 0, 0) at t = 0, so texel centres come back exactly.
    static float4 planarCatmullRom(float t) {
        float t2=t*t, t3=t2*t;
        return float4(-0.5f*t3+t2-0.5f*t, 1.5f*t3-2.5f*t2+1.0f, -1.5f*t3+2.0f*t2+0.5f*t, 0.5f*t3-0.5f*t2);
    }
    // A scalar sample at texel coordinates `xy` (texel centres at integers):
    // Catmull-Rom over the 4 x 4 texels around it, kept within the four a
    // linear sample reads, so an edge gains no ring or halo. Each texel is
    // first held within [`shownLow`, `shownHigh`], the window with a margin of
    // half its width on each side. The bound keeps a value far outside the
    // window - a CT's padding outside its field of view against tissue - from
    // making the edge snap to the texel grid. The margin keeps what lies just
    // outside the window as it is: held at the window itself, the texels of a
    // partial volume between air and tissue all became the same value, the
    // curve lost where the edge crosses the texel, and at a high magnification
    // a contour came out notched at the texel pitch, where the linear sample
    // draws it smooth. Weights are computed in float, as the bilinear path
    // computes its own.
    static float planarBoundedCubic(texture2d<float> image, float2 xy, float shownLow, float shownHigh) {
        int2 base=int2(floor(xy)), last=int2(image.get_width()-1,image.get_height()-1);
        float2 t=xy-floor(xy);
        float4 wx=planarCatmullRom(t.x), wy=planarCatmullRom(t.y);
        // Seeded from the texel at the base.
        float low=clamp(image.read(uint2(clamp(base,int2(0),last))).r,shownLow,shownHigh), high=low, sum=0.0;
        for(int dy=0;dy<4;++dy) {
            int y=clamp(base.y-1+dy,0,last.y);
            float row=0.0;
            for(int dx=0;dx<4;++dx) {
                float c=clamp(image.read(uint2(clamp(base.x-1+dx,0,last.x),y)).r,shownLow,shownHigh);
                row+=wx[dx]*c;
                if((dx==1||dx==2)&&(dy==1||dy==2)) { low=min(low,c); high=max(high,c); }
            }
            sum+=wy[dy]*row;
        }
        return clamp(sum,low,high);
    }
    // What one target pixel covers of the image: its sides across and down the
    // target, in image pixels, and how many samples are averaged along each.
    // One, the sample at the pixel's centre, unless the picture is reduced:
    // there, that sample reads the four texels around it and leaves out the
    // others the pixel covers, so that a detail finer than the pixel comes and
    // goes with its position. A sample to each image pixel, or less, weighs all
    // of them alike; sixteen along a side bound the work, and past a reduction
    // of sixteen the samples lie further apart than the image's pixels.
    // Sides are measured in the image's own pixels, not in those the host
    // enlarged it to, which are drawn as they are at 1:1.
    struct PlanarFootprint { float2 across; float2 down; int2 count; };
    static PlanarFootprint planarFootprint(constant Params &p, float2 size) {
        PlanarFootprint f;
        f.across=p.mapping.zw/size.x; f.down=p.geometry.xy/size.y;
        float2 sides=float2(length(f.across),length(f.down));
        // Within a hundredth of 1:1 is 1:1: the sides are computed in float.
        f.count=p.window.w == 1.0 ? int2(1) : clamp(int2(ceil(sides-0.01)),int2(1),int2(16));
        return f;
    }
    // The texels of a layer, clamped to its edge, whatever holds them.
    struct PlanarTextureTexels {
        texture2d<float> image;
        float4 read(int2 xy) const thread {
            return image.read(uint2(clamp(xy,int2(0),int2(image.get_width()-1,image.get_height()-1))));
        }
    };
    static bool planarFinite(float v) { return (as_type<uint>(v)&0x7f800000u)!=0x7f800000u; }
    // The mean of the linear samples spread evenly over a footprint around
    // `pixel`, before the window and the CLUT. A scalar texel is held within the
    // window and half its width on each side first, as in planarBoundedCubic: a
    // CT's padding, or metal, would otherwise be all the mean shows. A sample
    // that reads a texel of no value is left out, and a mean of none has none.
    template<typename Texels> static float4 planarMean(Texels texels, float2 pixel, PlanarFootprint f, constant Params &p) {
        bool scalar=p.window.z == 0;
        float bottom=p.window.x-p.window.y*0.5, top=p.window.x+p.window.y*0.5, margin=abs(p.window.y)*0.5;
        float shownLow=min(bottom,top)-margin, shownHigh=max(bottom,top)+margin;
        // Offsets are added to the fraction of the centre, not to its
        // coordinate, whose float is coarse at the far end of a large image.
        float2 centre=pixel*p.output.w-0.5, part=fract(centre);
        int2 origin=int2(floor(centre));
        float4 sum=float4(0); float samples=0;
        for(int j=0;j<f.count.y;++j) for(int i=0;i<f.count.x;++i) {
            float2 offset=(float2(i,j)+0.5)/float2(f.count)-0.5;
            float2 xy=part+(offset.x*f.across+offset.y*f.down)*p.output.w, weight=fract(xy);
            int2 base=origin+int2(floor(xy));
            float4 a=texels.read(base), b=texels.read(base+int2(1,0));
            float4 c=texels.read(base+int2(0,1)), d=texels.read(base+int2(1,1));
            if(scalar) {
                if(!(planarFinite(a.r)&&planarFinite(b.r)&&planarFinite(c.r)&&planarFinite(d.r)))continue;
                float4 shown=clamp(float4(a.r,b.r,c.r,d.r),shownLow,shownHigh);
                a.r=shown.x; b.r=shown.y; c.r=shown.z; d.r=shown.w;
            }
            sum+=mix(mix(a,b,weight.x),mix(c,d,weight.x),weight.y);
            samples+=1;
        }
        return samples>0?sum/samples:float4(NAN,0,0,1);
    }
    // The colour an image contributes at a target position; `inside` is false
    // off the view or the image.
    static float4 planarShade(float2 position, constant Params &p, texture2d<float> image,
        texture2d<float, access::read> clut, thread bool &inside) {
        inside=false;
        float scale=min(p.output.x/p.geometry.z,p.output.y/p.geometry.w);
        float2 size=p.geometry.zw*scale;
        float2 point=(position-(p.output.xy-size)*0.5)/size;
        if(any(point<0.0)||any(point>=1.0))return float4(0);
        float2 pixel=p.mapping.xy+point.x*p.mapping.zw+point.y*p.geometry.xy;
        float2 dimensions=float2(image.get_width(),image.get_height())/p.output.w;
        if(any(pixel<0.0)||any(pixel>=dimensions))return float4(0);
        inside=true;
        constexpr sampler linearSampler(coord::normalized,address::clamp_to_edge,filter::linear);
        constexpr sampler nearestSampler(coord::normalized,address::clamp_to_edge,filter::nearest);
        float4 sampled;
        PlanarFootprint footprint=planarFootprint(p,size);
        if(any(footprint.count>1)) sampled=planarMean(PlanarTextureTexels{image},pixel,footprint,p);
        else if(p.window.w == 1.0) sampled=image.sample(nearestSampler,pixel/dimensions);
        else if(p.window.z != 0) sampled=image.sample(linearSampler,pixel/dimensions);
        else if(p.window.w == 2.0) {
            // An inverted window has a negative width: its bounds swap.
            float a=p.window.x-p.window.y*0.5, b=p.window.x+p.window.y*0.5, margin=abs(p.window.y)*0.5;
            sampled=float4(planarBoundedCubic(image,pixel*p.output.w-0.5,min(a,b)-margin,max(a,b)+margin),0,0,1);
        }
        else {
            // Hardware sampler weights can be quantized. Compute scalar
            // weights in float so an oblique sample does not jump across a
            // discrete CLUT boundary solely because of sampler precision.
            float2 xy=pixel*p.output.w-0.5;
            int2 base=int2(floor(xy)), last=int2(image.get_width()-1,image.get_height()-1);
            float2 weight=fract(xy);
            float a=image.read(uint2(clamp(base,int2(0),last))).r;
            float b=image.read(uint2(clamp(base+int2(1,0),int2(0),last))).r;
            float c=image.read(uint2(clamp(base+int2(0,1),int2(0),last))).r;
            float d=image.read(uint2(clamp(base+int2(1,1),int2(0),last))).r;
            sampled=float4(mix(mix(a,b,weight.x),mix(c,d,weight.x),weight.y),0,0,1);
        }
        return planarColour(sampled,p,clut);
    }
    // One texel of a layer held in a buffer, as a texture read gives it:
    // a float, or bytes normalized to [0, 1]. Clamped to the edge.
    struct PlanarSource { uint width; uint height; uint format; uint unused; };
    static float4 planarTexel(device const uchar *pixels, constant PlanarSource &s, int2 xy) {
        uint2 q=uint2(clamp(xy,int2(0),int2(s.width-1,s.height-1)));
        ulong i=ulong(q.y)*ulong(s.width)+ulong(q.x);
        if(s.format==0) return float4(((device const float *)pixels)[i],0,0,1);
        if(s.format==1) return float4(float(pixels[i])/255.0,0,0,1);
        return float4(((device const uchar4 *)pixels)[i])/255.0;
    }
    struct PlanarBufferTexels {
        device const uchar *pixels; constant PlanarSource *source;
        float4 read(int2 xy) const thread { return planarTexel(pixels,*source,xy); }
    };
    // planarShade for a layer larger than any texture. The same location and
    // colour; the scalar interpolation is the texture path's arithmetic, and a
    // colour one is computed in float where the texture's sampler quantizes.
    static float4 planarShadeBuffer(float2 position, constant Params &p, device const uchar *pixels,
        constant PlanarSource &s, texture2d<float, access::read> clut, thread bool &inside) {
        // The location as planarShade computes it, statement for statement.
        inside=false;
        float scale=min(p.output.x/p.geometry.z,p.output.y/p.geometry.w);
        float2 size=p.geometry.zw*scale;
        float2 point=(position-(p.output.xy-size)*0.5)/size;
        if(any(point<0.0)||any(point>=1.0))return float4(0);
        float2 pixel=p.mapping.xy+point.x*p.mapping.zw+point.y*p.geometry.xy;
        float2 dimensions=float2(s.width,s.height)/p.output.w;
        if(any(pixel<0.0)||any(pixel>=dimensions))return float4(0);
        inside=true;
        float4 sampled;
        PlanarFootprint footprint=planarFootprint(p,size);
        if(any(footprint.count>1)) sampled=planarMean(PlanarBufferTexels{pixels,&s},pixel,footprint,p);
        else if(p.window.w == 1.0) sampled=planarTexel(pixels,s,int2(floor(pixel/dimensions*float2(s.width,s.height))));
        else {
            float2 xy=pixel*p.output.w-0.5;
            int2 base=int2(floor(xy));
            float2 weight=fract(xy);
            float4 a=planarTexel(pixels,s,base), b=planarTexel(pixels,s,base+int2(1,0));
            float4 c=planarTexel(pixels,s,base+int2(0,1)), d=planarTexel(pixels,s,base+int2(1,1));
            sampled=p.window.z != 0 ? mix(mix(a,b,weight.x),mix(c,d,weight.x),weight.y)
                                    : float4(mix(mix(a.r,b.r,weight.x),mix(c.r,d.r,weight.x),weight.y),0,0,1);
        }
        return planarColour(sampled,p,clut);
    }
    fragment float4 planarFragment(Vertex in [[stage_in]], constant Params &p [[buffer(0)]],
        texture2d<float> image [[texture(0)]], texture2d<float, access::read> clut [[texture(1)]]) {
        bool inside;
        float4 colour=planarShade(in.position.xy,p,image,clut,inside);
        return inside?float4(colour.rgb,1):float4(p.output.zzz,1);
    }
    // The fused series, drawn after the image with the host's
    // GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA blend, and only over its own image:
    // elsewhere the image shows, as it does where the host's quad ends.
    fragment float4 planarFusionFragment(Vertex in [[stage_in]], constant Params &p [[buffer(0)]],
        texture2d<float> image [[texture(0)]], texture2d<float, access::read> clut [[texture(1)]]) {
        bool inside;
        float4 colour=planarShade(in.position.xy,p,image,clut,inside);
        if(!inside)discard_fragment();
        return colour;
    }
    fragment float4 planarBufferFragment(Vertex in [[stage_in]], constant Params &p [[buffer(0)]],
        device const uchar *pixels [[buffer(1)]], constant PlanarSource &s [[buffer(2)]],
        texture2d<float, access::read> clut [[texture(1)]]) {
        bool inside;
        float4 colour=planarShadeBuffer(in.position.xy,p,pixels,s,clut,inside);
        return inside?float4(colour.rgb,1):float4(p.output.zzz,1);
    }
    fragment float4 planarBufferFusionFragment(Vertex in [[stage_in]], constant Params &p [[buffer(0)]],
        device const uchar *pixels [[buffer(1)]], constant PlanarSource &s [[buffer(2)]],
        texture2d<float, access::read> clut [[texture(1)]]) {
        bool inside;
        float4 colour=planarShadeBuffer(in.position.xy,p,pixels,s,clut,inside);
        if(!inside)discard_fragment();
        return colour;
    }
    // A label mask over the finished picture, with the image's parameters:
    // the label of the image pixel under the position, read as it is, never
    // interpolated, in its palette colour, blended source-alpha over. Label
    // 0, a label past the palette and a transparent entry leave the picture.
    fragment float4 planarMaskFragment(Vertex in [[stage_in]], constant Params &p [[buffer(0)]],
        constant uint &strokes [[buffer(1)]],
        texture2d<uint, access::read> labels [[texture(0)]], texture2d<float, access::read> palette [[texture(1)]]) {
        // The location as planarShade computes it; the labels are the image's
        // pixels, never enlarged.
        float scale=min(p.output.x/p.geometry.z,p.output.y/p.geometry.w);
        float2 size=p.geometry.zw*scale;
        float2 point=(in.position.xy-(p.output.xy-size)*0.5)/size;
        if(any(point<0.0)||any(point>=1.0))discard_fragment();
        float2 pixel=p.mapping.xy+point.x*p.mapping.zw+point.y*p.geometry.xy;
        if(any(pixel<0.0)||any(pixel>=float2(labels.get_width(),labels.get_height())))discard_fragment();
        uint label=labels.read(uint2(pixel)).r;
        if(strokes!=0u&&label==0u) {
            // The image pixels the screen pixel covers, spread as in planarMean.
            float2 across=p.mapping.zw/size.x, down=p.geometry.xy/size.y;
            int2 n=clamp(int2(ceil(float2(length(across),length(down))-0.01)),int2(1),int2(16));
            for(int j=0;j<n.y&&label==0u;++j) for(int i=0;i<n.x&&label==0u;++i) {
                float2 offset=(float2(i,j)+0.5)/float2(n)-0.5, at=pixel+offset.x*across+offset.y*down;
                if(all(at>=0.0)&&all(at<float2(labels.get_width(),labels.get_height())))label=labels.read(uint2(at)).r;
            }
        }
        if(label==0u||label/256u>=palette.get_height())discard_fragment();
        float4 colour=palette.read(uint2(label%256u,label/256u));
        if(colour.a<=0.0)discard_fragment();
        return colour;
    }
    """#
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let fusionPipeline: MTLRenderPipelineState
    /// The same two draws for a layer read from a buffer.
    let bufferPipeline: MTLRenderPipelineState
    let bufferFusionPipeline: MTLRenderPipelineState
    private var textures: PlanarTextures?
    var image: MTLTexture? { textures?.image }
    /// Read-only validation access to an uploaded layer; never a large-image placeholder.
    func uploadedTexture(layer: Int) -> MTLTexture? {
        guard let textures else { return nil }
        switch layer {
        case 0: return textures.buffer == nil ? textures.image : nil
        case 1: return textures.fused?.buffer == nil ? textures.fused?.image : nil
        default: return nil
        }
    }


    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw Self.failure() }
        self.queue = queue
        func state(_ fragment: String, blending: Bool = false) throws -> MTLRenderPipelineState {
            try PipelineCache.pipeline(device: device, source: Self.shader,
                key: PipelineCache.Key(vertex: "planarVertex", fragment: fragment,
                                       colorFormat: .bgra8Unorm, sampleCount: 1, blending: blending))
        }
        pipeline = try state("planarFragment")
        bufferPipeline = try state("planarBufferFragment")
        fusionPipeline = try state("planarFusionFragment", blending: true)
        bufferFusionPipeline = try state("planarBufferFusionFragment", blending: true)
    }

    /// Immutable compiled objects shared by equal renderers. A per-device/source entry serializes
    /// compilation; queues and every resource written by a viewer remain outside the cache.
    enum PipelineCache {
        struct Key: Hashable {
            let vertex: String, fragment: String
            let colorFormat: MTLPixelFormat
            let sampleCount: Int
            let blending: Bool
            /// A blend that leaves the target's alpha as it is: a layer laid
            /// over a finished picture keeps it opaque.
            var keepsTargetAlpha = false
        }
        private struct LibraryKey: Hashable {
            let device: UInt64
            let source: String
        }
        private final class Entry {
            let lock = NSLock()
            var library: MTLLibrary?
            var pipelines: [Key: MTLRenderPipelineState] = [:]
        }
        private static let lock = NSLock()
        // Access only under `lock`; each entry's contents only under its own lock.
        // Remove this escape hatch when the registry is migrated to a state-holding Mutex.
        nonisolated(unsafe) private static var entries: [LibraryKey: Entry] = [:]

        static func pipeline(device: MTLDevice, source: String, key: Key) throws -> MTLRenderPipelineState {
            let entry = lock.withLock { () -> Entry in
                let id = LibraryKey(device: device.registryID, source: source)
                if let existing = entries[id] { return existing }
                let made = Entry(); entries[id] = made; return made
            }
            return try entry.lock.withLock {
                if let kept = entry.pipelines[key] { return kept }
                let library: MTLLibrary
                if let kept = entry.library { library = kept }
                else {
                    library = try device.makeLibrary(source: source, options: nil)
                    entry.library = library
                }
                guard let vertex = library.makeFunction(name: key.vertex),
                      let fragment = library.makeFunction(name: key.fragment) else { throw PlanarMetalRenderer.failure() }
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = vertex; descriptor.fragmentFunction = fragment
                descriptor.rasterSampleCount = key.sampleCount
                let attachment = descriptor.colorAttachments[0]!
                attachment.pixelFormat = key.colorFormat
                attachment.isBlendingEnabled = key.blending
                if key.blending {
                    attachment.rgbBlendOperation = .add; attachment.alphaBlendOperation = .add
                    attachment.sourceRGBBlendFactor = .sourceAlpha; attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    attachment.sourceAlphaBlendFactor = .sourceAlpha; attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    if key.keepsTargetAlpha { attachment.sourceAlphaBlendFactor = .zero; attachment.destinationAlphaBlendFactor = .one }
                }
                let made = try device.makeRenderPipelineState(descriptor: descriptor)
                // A failed compilation never publishes a pipeline; the next request can retry.
                entry.pipelines[key] = made
                return made
            }
        }
    }

    static func failure() -> NSError {
        NSError(domain: "HorosPlanar", code: 2, userInfo: [NSLocalizedDescriptionKey:
            NSLocalizedString("Metal could not draw this image.", comment: "")])
    }

    /// The storage of a texture a capture draws into and then reads.
    static var readbackStorageMode: MTLStorageMode { MetalReadback.storageMode }

    /// Waits until the CPU's copy of `texture` holds what the GPU drew.
    static func bringToCPU(_ texture: MTLTexture, queue: MTLCommandQueue?) throws {
        try MetalReadback.bringToCPU(texture, queue: queue, failure: failure())
    }

    func update(_ frame: PlanarFrame) throws {
        textures = try PlanarTextures(frame, reusing: textures, device: device)
    }

    /// The fragment parameters of one layer drawn into a target.
    static func parameters(for frame: PlanarFrame, width: Int, height: Int) -> [SIMD4<Float>] {
        [frame.mapping, frame.geometry, frame.window,
         SIMD4<Float>(Float(width), Float(height), frame.background, Float(frame.softwareScale))]
    }

    /// The largest texture side the renderer makes; Apple GPUs make no larger
    /// 2D texture. A larger layer is read from a buffer.
    static let maximumTextureSide = 16384

    /// The pixels and CLUT of one layer. Both backends upload through here, so
    /// the pilot samples exactly what this renderer samples. A layer wider or
    /// taller than any texture goes into a buffer, and `image` is then a 1 x 1
    /// placeholder of its format that keeps the texture binding valid.
    static func makeLayer(for frame: PlanarFrame, device: MTLDevice,
                          reusing previous: PlanarLayerTextures? = nil,
                          previousFrame: PlanarFrame? = nil) throws -> PlanarLayerTextures {
        let image: MTLTexture
        let buffer: PlanarBufferSource?
        if let previous, let previousFrame, previous.image.device.registryID == device.registryID,
           frame.hasSameUpload(as: previousFrame) {
            image = previous.image; buffer = previous.buffer
        } else {
            let (pixels, format, bytesPerPixel) = try frame.uploadPixels(device: device)
            let width = frame.width * frame.softwareScale, height = frame.height * frame.softwareScale
            guard pixels.count == width * height * bytesPerPixel else { throw Self.failure() }
            let large = width > maximumTextureSide || height > maximumTextureSide
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                width: large ? 1 : width, height: large ? 1 : height, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            guard let made = device.makeTexture(descriptor: descriptor) else { throw Self.failure() }
            image = made
            if large {
                guard let code = PlanarBufferSource.format(format), pixels.count <= device.maxBufferLength,
                      let made = pixels.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count,
                                                                             options: .storageModeShared) })
                else { throw Self.failure() }
                buffer = PlanarBufferSource(pixels: made, info: SIMD4(UInt32(width), UInt32(height), code, 0))
            } else {
                buffer = nil
                pixels.withUnsafeBytes { bytes in
                    image.replace(region: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0,
                                  withBytes: bytes.baseAddress!, bytesPerRow: width*bytesPerPixel)
                }
            }
        }
        let table: MTLTexture
        if let previous, previous.clut.device.registryID == device.registryID, previousFrame?.clut == frame.clut {
            table = previous.clut
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                width: 256, height: 1, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = .shaderRead
            guard let made = device.makeTexture(descriptor: descriptor) else { throw Self.failure() }
            table = made
            frame.clut.withUnsafeBytes { bytes in
                table.replace(region: MTLRegionMake2D(0,0,256,1), mipmapLevel: 0,
                              withBytes: bytes.baseAddress!, bytesPerRow: 1024)
            }
        }
        return PlanarLayerTextures(image: image, clut: table, buffer: buffer)
    }

    /// All retained resources belong to this frame; a command buffer retains
    /// its own references until completion, including during cancellation.
    func clear() { textures = nil }

    /// The image, then the fused series over it, in the host's order.
    func encode(into target: MTLTexture, command: MTLCommandBuffer) throws {
        guard let textures else { throw Self.failure() }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw Self.failure() }
        var parameters = Self.parameters(for: textures.frame, width: target.width, height: target.height)
        encoder.setRenderPipelineState(textures.buffer == nil ? pipeline : bufferPipeline)
        encoder.setFragmentBytes(&parameters, length: 4*MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentTexture(textures.image, index: 0); encoder.setFragmentTexture(textures.clut, index: 1)
        if let buffer = textures.buffer {
            var info = buffer.info
            encoder.setFragmentBuffer(buffer.pixels, offset: 0, index: 1)
            encoder.setFragmentBytes(&info, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 2)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let fused = textures.fused, let layer = textures.frame.fusion.first {
            var fusedParameters = Self.parameters(for: layer, width: target.width, height: target.height)
            encoder.setRenderPipelineState(fused.buffer == nil ? fusionPipeline : bufferFusionPipeline)
            encoder.setFragmentBytes(&fusedParameters, length: 4*MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(fused.image, index: 0); encoder.setFragmentTexture(fused.clut, index: 1)
            if let buffer = fused.buffer {
                var info = buffer.info
                encoder.setFragmentBuffer(buffer.pixels, offset: 0, index: 1)
                encoder.setFragmentBytes(&info, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 2)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    /// Shares the actual GPU path with the on-screen renderer; no CPU surrogate.
    func renderTexture(width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { throw Self.failure() }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = Self.readbackStorageMode; descriptor.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer() else { throw Self.failure() }
        try encode(into: target, command: command)
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? Self.failure() }
        try Self.bringToCPU(target, queue: queue)
        return target
    }

    func renderBGRA(width: Int, height: Int) throws -> Data {
        let target = try renderTexture(width: width, height: height)
        var result = Data(count: width*height*4)
        result.withUnsafeMutableBytes { bytes in
            target.getBytes(bytes.baseAddress!, bytesPerRow: width*4,
                            from: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0)
        }
        return result
    }
}
