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

import CryptoKit
import Foundation
import IsiXImaging

/// One coplanar layer of a PET/CT fusion, in the same units DCMPix uses.
///
/// `samples` are native pixel values, row-major, one `Float` per pixel.
/// `spacing` is pixelSpacingX then pixelSpacingY — the distance between
/// columns first and between rows second, matching DCMPix rather than the
/// DICOM Pixel Spacing tag, which writes those two the other way round.
/// `orientation` is the 6- or 9-vector DCMPix keeps: increasing column
/// index, then increasing row index, then the slice normal when present.
@objc(HorosOrthogonalFusionLayer)
public final class OrthogonalFusionLayer: NSObject {
    @objc public var samples = Data()
    @objc public var width = 0
    @objc public var height = 0
    @objc public var origin = [NSNumber]()
    @objc public var orientation = [NSNumber]()
    @objc public var spacing = [NSNumber]()
    @objc public var sliceLocation = 0.0
    @objc public var sliceThickness = 0.0
    @objc public var windowCenter = 0.0
    @objc public var windowWidth = 0.0

    /// The colour of each of the 256 levels of the window, RGBA as the view draws them: over another image, the alpha is how
    /// much of it the level hides. Empty for opaque greys.
    var colours = Data()
    /// The opacity table the samples go through in place of the window.
    var opacity: Opacity?

    struct Opacity {
        /// 4096 floats from 0 to 1, along the window.
        let table: Data
        let level, width: Float
        let inverted: Bool
    }

    /// The level of a sample, as the planar renderer finds it: its window's, rounded, or its opacity table's, truncated. Nil
    /// for one that is not a number, which is not drawn.
    fileprivate func levels() -> [UInt8?] {
        let count = width * height
        return samples.withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Float.self)
            guard let opacity, opacity.width != 0, opacity.table.count == 4096 * MemoryLayout<Float>.size else {
                let width = Float(windowWidth), low = Float(windowCenter) - width * 0.5
                return (0..<count).map { i in
                    guard samples[i].isFinite else { return nil }
                    return width == 0 ? 0 : UInt8(min(max((samples[i] - low) / width, 0), 1) * 255 + 0.5)
                }
            }
            let from = Float(Double(opacity.level) - Double(opacity.width) / 2), ratio = Float(4096 / Double(opacity.width))
            return opacity.table.withUnsafeBytes { raw in
                let table = raw.bindMemory(to: Float.self)
                return (0..<count).map { i in
                    let place = ratio * (samples[i] - from)
                    let value = 255 * Double(table[place.isNaN ? 0 : Int(min(max(place, 0), 4095))])
                    let level = value.isNaN ? 0 : UInt8(min(max(value, 0), 255))
                    return opacity.inverted ? 255 - level : level
                }
            }
        }
    }
}

/// One fused RGB frame, with the geometry of the primary (CT) slice.
@objc(HorosOrthogonalFusionSlice)
public final class OrthogonalFusionSlice: NSObject {
    @objc public let pixelRGB: Data
    @objc public let width: Int
    @objc public let height: Int
    @objc public let origin: [NSNumber]
    @objc public let orientation: [NSNumber]
    @objc public let spacing: [NSNumber]
    @objc public let sliceLocation: Double
    @objc public let sliceThickness: Double
    @objc public let instanceNumber: Int
    @objc public let digest: String

    @objc public init(pixelRGB: Data, width: Int, height: Int, origin: [NSNumber],
                      orientation: [NSNumber], spacing: [NSNumber],
                      sliceLocation: Double, sliceThickness: Double,
                      instanceNumber: Int) {
        self.pixelRGB = pixelRGB
        self.width = width
        self.height = height
        self.origin = origin
        self.orientation = orientation
        self.spacing = spacing
        self.sliceLocation = sliceLocation
        self.sliceThickness = sliceThickness
        self.instanceNumber = instanceNumber
        self.digest = OrthogonalFusionSliceExport.digest(ofPixels: pixelRGB)
        super.init()
    }
}

/// Fuses PET onto CT in patient space, without reading the OpenGL front buffer.
///
/// The orthogonal PET/CT series export used to capture `GL_FRONT` after
/// `NSDisableScreenUpdates`, so every frame was the first image. Isolated
/// CT/PET already walk the 16-bit buffer in memory. This helper does the same
/// for the fused RGB: window each layer, sample the PET at the CT pixel's
/// patient coordinate, and keep the CT Image Position / Slice Location.
///
/// The colours and the blend are those of the planar renderer, level by
/// level: the CT opaque in its colours, and the PET over it, hiding of each
/// pixel what the alpha of its own level says. A mean of the two at one
/// opacity darkened the CT to half where the PET has no uptake.
@objc(HorosOrthogonalFusionSliceExport)
public final class OrthogonalFusionSliceExport: NSObject {
    /// 0-based half-open indices, after the exporter subtracts 1 from the
    /// 1-based From/To fields. A reversed range is ordered; a non-positive
    /// interval becomes 1 so the loop cannot run forever.
    @objc(sliceIndicesFrom:to:interval:)
    public static func sliceIndices(from: Int, to: Int, interval: Int) -> [NSNumber] {
        var start = from
        var end = to
        if end < start { swap(&start, &end) }
        let step = interval > 0 ? interval : 1
        var indices: [NSNumber] = []
        var i = start
        while i < end {
            indices.append(NSNumber(value: i))
            i += step
        }
        return indices
    }

    /// The 0-based slices a series export walks for the 1-based "From" and
    /// "To" of the sheet, both included. "From" after "To" takes both ends
    /// too, as the 2D viewer's DICOM export, the movie and the print do.
    @objc(seriesIndicesFrom:to:interval:)
    public static func seriesIndices(from first: Int, to last: Int, interval: Int) -> [NSNumber] {
        var from = first - 1
        var to = last
        if from >= to {
            to = first
            from = last - 1
        }
        return sliceIndices(from: from, to: to, interval: interval)
    }

    /// The "%d images" of the sheet: as many as seriesIndices walks, the last
    /// partial step included.
    @objc(seriesImageCountFrom:to:interval:)
    public static func seriesImageCount(from first: Int, to last: Int, interval: Int) -> Int {
        return seriesIndices(from: first, to: last, interval: interval).count
    }

    /// The 0-based row, slice or column a series export walks for the 1-based
    /// value of a "From" or "To" field: the one the views show while that value
    /// changes. The former preview took the 1-based value as the row, one past
    /// the first exported. A value below 1 is the first, as its slider keeps it.
    @objc(previewIndexForField:)
    public static func previewIndex(forField value: Int) -> Int {
        return Swift.max(value, 1) - 1
    }

    /// The value a "From", "To" or interval field of the sheet keeps, in the
    /// bounds of its slider. The former check bounded only the maximum: 0 and
    /// negative values passed, and "From" 0 walked slice −1. The arithmetic is
    /// the arm64 conversion of the former C (toward zero, saturated, NaN to 0).
    @objc(exportFieldValue:minValue:maxValue:)
    public static func exportFieldValue(_ value: Int32, minValue: Double, maxValue: Double) -> Int32 {
        func int32(_ x: Double) -> Int32 {
            if x.isNaN { return 0 }
            if x >= 2147483647.0 { return Int32.max }
            if x <= -2147483648.0 { return Int32.min }
            return Int32(x)
        }
        if Double(value) > maxValue { return int32(maxValue) }
        if Double(value) < minValue { return int32(minValue.rounded(.up)) }
        return value
    }

    /// WL/WW as Horos uses them: the window runs from center − width/2.
    @objc(windowedByteForValue:windowCenter:windowWidth:)
    public static func windowedByte(value: Double, windowCenter: Double, windowWidth: Double) -> UInt8 {
        guard windowWidth.isFinite, windowWidth > 0, value.isFinite, windowCenter.isFinite else { return 0 }
        let low = windowCenter - windowWidth / 2
        let scaled = (value - low) / windowWidth * 255
        return UInt8(max(0, min(255, scaled.rounded())))
    }

    @objc(digestOfPixels:)
    public static func digest(ofPixels pixels: Data) -> String {
        SHA256.hash(data: pixels).map { String(format: "%02x", $0) }.joined()
    }

    /// The PET in `lut`, a table of 256 RGB colours, over the CT in greys, with the linear ramp of the fusion at
    /// `blendingFactor`, from −256 to 256.
    @objc(sliceFromPrimary:secondary:lut:blendingFactor:instanceNumber:)
    public static func slice(fromPrimary primary: OrthogonalFusionLayer,
                              secondary: OrthogonalFusionLayer?,
                              lut: Data?,
                              blendingFactor: Double,
                              instanceNumber: Int) -> OrthogonalFusionSlice? {
        let ramp = ViewTransform.alphaTable(mode: 0, alpha: Float(blendingFactor))
        var colours = palette(nil)
        let table = lut.flatMap { $0.count == 768 ? [UInt8]($0) : nil }
        for i in 0..<256 {
            if let table { colours.replaceSubrange(i * 4 ..< i * 4 + 3, with: table[i * 3 ..< i * 3 + 3]) }
            colours[i * 4 + 3] = ramp[i]
        }
        return blend(primary, secondary, colours: colours, instanceNumber: instanceNumber)
    }

    /// `image` with `fused` over it, each in its own colours: the frame a view shows of them, on the pixels of `image`.
    static func slice(showing image: OrthogonalFusionLayer, under fused: OrthogonalFusionLayer?) -> OrthogonalFusionSlice? {
        blend(image, fused, colours: palette(fused), instanceNumber: 0)
    }

    private static func palette(_ layer: OrthogonalFusionLayer?) -> [UInt8] {
        if let layer, layer.colours.count == 1024 { return [UInt8](layer.colours) }
        return (0...255).flatMap { (grey: UInt8) -> [UInt8] in [grey, grey, grey, 255] }
    }

    private static func blend(_ primary: OrthogonalFusionLayer, _ secondary: OrthogonalFusionLayer?, colours over: [UInt8],
                              instanceNumber: Int) -> OrthogonalFusionSlice? {
        guard let image = Plane(primary) else { return nil }
        var fused: Plane?
        if let secondary {
            guard let plane = Plane(secondary) else { return nil }
            fused = plane
        }
        let under = palette(primary)

        var pixels = [UInt8](repeating: 0, count: primary.width * primary.height * 3)
        for row in 0..<primary.height {
            for column in 0..<primary.width {
                let index = row * primary.width + column
                if let level = image.levels[index] {
                    for channel in 0..<3 { pixels[index * 3 + channel] = under[Int(level) * 4 + channel] }
                }
                guard let fused, let level = fused.level(at: image.patient(column: column, row: row)) else { continue }
                let alpha = Int(over[Int(level) * 4 + 3])
                for channel in 0..<3 {
                    let mixed = Int(over[Int(level) * 4 + channel]) * alpha + Int(pixels[index * 3 + channel]) * (255 - alpha)
                    pixels[index * 3 + channel] = UInt8((mixed + 127) / 255)
                }
            }
        }

        return OrthogonalFusionSlice(pixelRGB: Data(pixels),
                                       width: primary.width,
                                       height: primary.height,
                                       origin: primary.origin,
                                       orientation: primary.orientation,
                                       spacing: primary.spacing,
                                       sliceLocation: primary.sliceLocation,
                                       sliceThickness: primary.sliceThickness,
                                       instanceNumber: instanceNumber)
    }

    /// A layer's levels, by their place in the patient.
    private struct Plane {
        let levels: [UInt8?]
        let width, height: Int
        let origin, across, down: SIMD3<Double>
        let spacingX, spacingY: Double

        init?(_ layer: OrthogonalFusionLayer) {
            let count = layer.width * layer.height
            guard layer.width > 0, layer.height > 0, layer.samples.count >= count * MemoryLayout<Float>.size,
                  layer.origin.count == 3, layer.spacing.count == 2 else { return nil }
            spacingX = layer.spacing[0].doubleValue
            spacingY = layer.spacing[1].doubleValue
            origin = SIMD3(layer.origin[0].doubleValue, layer.origin[1].doubleValue, layer.origin[2].doubleValue)
            guard spacingX.isFinite, spacingY.isFinite, spacingX != 0, spacingY != 0,
                  origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else { return nil }
            let cosines = layer.orientation.map { $0.doubleValue }
            across = cosines.count >= 3 ? SIMD3(cosines[0], cosines[1], cosines[2]) : SIMD3(1, 0, 0)
            down = cosines.count >= 6 ? SIMD3(cosines[3], cosines[4], cosines[5]) : SIMD3(0, 1, 0)
            width = layer.width
            height = layer.height
            levels = layer.levels()
        }

        func patient(column: Int, row: Int) -> SIMD3<Double> {
            origin + across * (Double(column) * spacingX) + down * (Double(row) * spacingY)
        }

        /// The level of the pixel over a point of the patient, nil outside the image.
        func level(at patient: SIMD3<Double>) -> UInt8? {
            let away = patient - origin
            let column = ((away * across).sum() / spacingX).rounded(), row = ((away * down).sum() / spacingY).rounded()
            guard column >= 0, row >= 0, column < Double(width), row < Double(height) else { return nil }
            return levels[Int(row) * width + Int(column)]
        }
    }
}
