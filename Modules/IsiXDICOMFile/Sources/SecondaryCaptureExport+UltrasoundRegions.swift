//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXImaging

/// The calibration of an image written over an ultrasound one. An ultrasound
/// image is calibrated by regions, each with its scale and its units: two
/// panels of different depths, a Doppler strip in seconds and cm/s under the
/// tissue it samples. The Pixel Spacing of an image is one, in millimetres,
/// for all of it: it is written only when every region has that one scale.
/// Otherwise the regions are written, placed in the rows and columns of the
/// picture, or, when it is not known where the picture lies in the image it
/// shows, no scale at all.
extension SecondaryCaptureExport {

    /// The ultrasound image a picture shows, as the view holds it: where its
    /// plane is, in the coordinates the position and the orientation of the
    /// picture are given in, and its regions, with the scale the user gave
    /// them if he calibrated the image again.
    public struct UltrasoundPlane: Sendable {
        public var origin: SIMD3<Double>
        /// The direction of the rows and that of the columns.
        public var row: SIMD3<Double>
        public var column: SIMD3<Double>
        /// 0 when the regions do not lie in this plane as they are placed:
        /// only their scale is known, for an export in the source's place.
        public var spacingX: Double
        public var spacingY: Double
        public var regions: [UltrasoundRegion]

        public init(origin: SIMD3<Double>, row: SIMD3<Double>, column: SIMD3<Double>, spacingX: Double, spacingY: Double,
                    regions: [UltrasoundRegion]) {
            self.origin = origin
            self.row = row
            self.column = column
            self.spacingX = spacingX
            self.spacingY = spacingY
            self.regions = regions
        }
    }

    /// A region of a source, from the text of its attributes: only what tells
    /// its scale (`UltrasoundRegion.measures`, `.pixelSpacing`).
    public static func ultrasoundScale(_ text: (UInt32) -> String?) -> UltrasoundRegion {
        func number(_ tag: UInt32) -> Double {
            text(tag).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        }
        var region = UltrasoundRegion()
        region.regionSpatialFormat = Int32(exactly: number(0x0018_6012)) ?? 0
        region.physicalUnitsXDirection = Int32(exactly: number(0x0018_6024)) ?? 0
        region.physicalUnitsYDirection = Int32(exactly: number(0x0018_6026)) ?? 0
        region.physicalDeltaX = number(0x0018_602c)
        region.physicalDeltaY = number(0x0018_602e)
        return region
    }

    /// The scale to write in the regions of the source, which stay under an
    /// image in place, one for each of them in their order; none when they are
    /// what the source says. The ruler scales every region in centimetres of
    /// the image it calibrates again, and a reader takes the scale of the
    /// regions before the Pixel Spacing.
    public static func ultrasoundScaleEdits(_ image: Image, source: Source) -> [[(tag: UInt32, value: String)]] {
        guard isInPlace(of: source, written(image, over: source)), let shown = calibratedAgain(image, source: source) else { return [] }
        return shown.map { region in
            region.pixelSpacing == nil ? [] : [(0x0018_602c, "\(region.physicalDeltaX)"), (0x0018_602e, "\(region.physicalDeltaY)")]
        }
    }

    /// The regions `image` shows when the scale of one is not that of the
    /// source's; nil when all are, or when they are not the regions of the source.
    private static func calibratedAgain(_ image: Image, source: Source) -> [UltrasoundRegion]? {
        guard let shown = image.shownUltrasound?.regions, shown.count == source.ultrasoundRegions.count,
              zip(shown, source.ultrasoundRegions).contains(where: { shown, stored in
                  guard let scale = shown.pixelSpacing, stored.pixelSpacing != nil else { return false }
                  return !sameScale(scale, stored.pixelSpacing, within: 1e-6)
              }) else { return nil }
        return shown
    }

    /// The items of the Sequence of Ultrasound Regions written with `image`,
    /// each its attributes; none when its Pixel Spacing says it all, when its
    /// scale is not known, or when the source's own regions stay.
    public static func ultrasoundItems(_ image: Image, source: Source) -> [[(tag: UInt32, value: String)]] {
        ultrasoundCalibration(image, source: source).regions.map(attributes(of:))
    }

    /// Whether the Pixel Spacing of `image` holds over all of it, and the
    /// regions to write when it does not. `image` as the caller gave it: the
    /// rules may take away the position by which it is placed.
    static func ultrasoundCalibration(_ image: Image, source: Source) -> (pixelSpacing: Bool, regions: [UltrasoundRegion]) {
        if !isInPlace(of: source, written(image, over: source)), let placed = placedRegions(of: image) {
            let spacing = (Double(image.spacingX), Double(image.spacingY))
            let one = placed.allSatisfy { !$0.measures || sameScale($0.pixelSpacing, spacing) }
            return (one, one ? [] : placed)
        }
        let scales = (calibratedAgain(image, source: source) ?? source.ultrasoundRegions).filter(\.measures).map(\.pixelSpacing)
        guard let first = scales.first else { return (true, []) }
        return (scales.allSatisfy { sameScale($0, first) }, [])
    }

    /// Two pixel spacings that differ by less than a part, a thousandth, both ways.
    private static func sameScale(_ a: (x: Double, y: Double)?, _ b: (x: Double, y: Double)?, within part: Double = 1e-3) -> Bool {
        guard let a, let b else { return false }
        return abs(a.x - b.x) <= b.x * part && abs(a.y - b.y) <= b.y * part
    }

    /// How an axis of the picture runs over an axis of the image it shows:
    /// where it starts and the step of one pixel, in pixels of that image
    /// counted from the corner of its first.
    private struct Axis {
        var start: Double
        var step: Double
        /// The pixels of the picture along the axis.
        var count: Int
    }

    /// The regions of the image that `image` is a picture of, in the rows and
    /// columns of the picture and cut to it. Nil when their place is not
    /// known: without that image, a position or a scale, or turned by other
    /// than quarter turns, when a region is no longer a rectangle.
    static func placedRegions(of image: Image) -> [UltrasoundRegion]? {
        guard let plane = image.shownUltrasound, let p = image.position, p.count >= 3, image.orientation.count >= 6,
              image.spacingX > 0, image.spacingY > 0, plane.spacingX > 0, plane.spacingY > 0 else { return nil }
        let o = image.orientation.map { Double($0) }
        func pixels(_ v: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2((v * plane.row).sum() / plane.spacingX, (v * plane.column).sum() / plane.spacingY)
        }
        let right = pixels(SIMD3(o[0], o[1], o[2]) * Double(image.spacingX))
        let down = pixels(SIMD3(o[3], o[4], o[5]) * Double(image.spacingY))
        // The position is the centre of the first pixel.
        let corner = pixels(SIMD3(Double(p[0]), Double(p[1]), Double(p[2])) - plane.origin) + 0.5 - (right + down) / 2
        guard corner.x.isFinite, corner.y.isFinite else { return nil }
        func runs(_ along: Double, _ across: Double) -> Bool { abs(along) > 1e-6 && abs(across) < abs(along) / 1000 }

        if runs(right.x, right.y), runs(down.y, down.x) {
            let x = Axis(start: corner.x, step: right.x, count: image.width)
            let y = Axis(start: corner.y, step: down.y, count: image.height)
            return plane.regions.compactMap { place($0, x: x, y: y) }
        }
        if runs(right.y, right.x), runs(down.x, down.y) {
            let x = Axis(start: corner.y, step: right.y, count: image.width)
            let y = Axis(start: corner.x, step: down.x, count: image.height)
            return plane.regions.compactMap { place($0.transposed, x: x, y: y) }
        }
        return nil
    }

    /// The region over the axes of the picture; nil when the picture shows
    /// none of it.
    private static func place(_ region: UltrasoundRegion, x: Axis, y: Axis) -> UltrasoundRegion? {
        guard let columns = pixels(from: region.regionLocationMinX0, to: region.regionLocationMaxX1, on: x),
              let rows = pixels(from: region.regionLocationMinY0, to: region.regionLocationMaxY1, on: y) else { return nil }
        var placed = region
        (placed.regionLocationMinX0, placed.regionLocationMaxX1) = (Int32(clamping: columns.lowerBound), Int32(clamping: columns.upperBound))
        (placed.regionLocationMinY0, placed.regionLocationMaxY1) = (Int32(clamping: rows.lowerBound), Int32(clamping: rows.upperBound))
        placed.physicalDeltaX = region.physicalDeltaX * x.step
        placed.physicalDeltaY = region.physicalDeltaY * y.step
        if region.isReferencePixelX0Present {
            (placed.referencePixelX0, placed.refPixelPhysicalValueX) = reference(
                Double(region.regionLocationMinX0) + Double(region.referencePixelX0), value: region.refPixelPhysicalValueX,
                delta: region.physicalDeltaX, on: x, from: columns.lowerBound)
        }
        if region.isReferencePixelY0Present {
            (placed.referencePixelY0, placed.refPixelPhysicalValueY) = reference(
                Double(region.regionLocationMinY0) + Double(region.referencePixelY0), value: region.refPixelPhysicalValueY,
                delta: region.physicalDeltaY, on: y, from: rows.lowerBound)
        }
        return placed
    }

    /// The pixels of the picture whose centres lie in the pixels `first` to
    /// `last` of the image. Regions side by side stay so, with none in both.
    private static func pixels(from first: Int32, to last: Int32, on axis: Axis) -> ClosedRange<Int>? {
        let a = (Double(first) - axis.start) / axis.step, b = (Double(last) + 1 - axis.start) / axis.step
        // The first pixel whose centre is not before a limit; a centre on it, but for rounding, is on it.
        func pixel(_ limit: Double) -> Int { Int(Swift.min(Swift.max((limit - 0.501).rounded(.up), 0), Double(axis.count))) }
        let start = pixel(Swift.min(a, b)), end = pixel(Swift.max(a, b))
        return start < end ? start...(end - 1) : nil
    }

    /// The reference pixel of a region, counted from `first`, where the region
    /// starts in the picture, and its value: `value` at `point` of the image,
    /// moved to the whole pixel nearest to it.
    private static func reference(_ point: Double, value: Double, delta: Double, on axis: Axis, from first: Int) -> (Int32, Double) {
        let pixel = Int32(clamping: Int(((point - axis.start) / axis.step).rounded()) - first)
        let moved = axis.start + Double(Int(pixel) + first) * axis.step - point
        return (pixel, value + moved * delta)
    }

    private static func attributes(of region: UltrasoundRegion) -> [(tag: UInt32, value: String)] {
        var values: [(tag: UInt32, value: String)] = [
            (0x0018_6012, "\(region.regionSpatialFormat)"), (0x0018_6014, "\(region.regionDataType)"),
            (0x0018_6016, "\(region.regionFlags)"),
            (0x0018_6018, "\(region.regionLocationMinX0)"), (0x0018_601a, "\(region.regionLocationMinY0)"),
            (0x0018_601c, "\(region.regionLocationMaxX1)"), (0x0018_601e, "\(region.regionLocationMaxY1)"),
        ]
        if region.isReferencePixelX0Present { values.append((0x0018_6020, "\(region.referencePixelX0)")) }
        if region.isReferencePixelY0Present { values.append((0x0018_6022, "\(region.referencePixelY0)")) }
        values += [
            (0x0018_6024, "\(region.physicalUnitsXDirection)"), (0x0018_6026, "\(region.physicalUnitsYDirection)"),
            (0x0018_6028, "\(region.refPixelPhysicalValueX)"), (0x0018_602a, "\(region.refPixelPhysicalValueY)"),
            (0x0018_602c, "\(region.physicalDeltaX)"), (0x0018_602e, "\(region.physicalDeltaY)"),
        ]
        if region.dopplerCorrectionAngle != 0 { values.append((0x0018_6034, "\(region.dopplerCorrectionAngle)")) }
        return values
    }
}
