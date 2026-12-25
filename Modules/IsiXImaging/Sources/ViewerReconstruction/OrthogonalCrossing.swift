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

/// The crossing of the orthogonal PET-CT window, from an image of one row to
/// the image of the same plane in another, whose pixels have another size.
///
/// A crossing is counted from the corner of the first pixel: column 3 goes
/// from 3 to 4, and the row or column a crossing cuts is its whole part. The
/// origin of an image is the centre of its first pixel, half a pixel further
/// in, and half a pixel of a CT is not half a pixel of a PET: the crossing
/// goes through the place in the patient under it.
public enum OrthogonalCrossing {
    /// An image by its place in the patient, in mm, and its size in pixels.
    public struct Image: Equatable, Sendable {
        public var origin: SIMD3<Double>
        /// The cosines of the rows, of the columns and of the normal.
        public var orientation: [Double]
        public var spacing: SIMD2<Double>
        public var width, height: Int

        public init(origin: SIMD3<Double>, orientation: [Double], spacing: SIMD2<Double>, width: Int, height: Int) {
            self.origin = origin
            // An image without cosines lies flat at its origin.
            self.orientation = orientation.count == 9 && orientation[6...].contains { $0 != 0 } ? orientation : [1, 0, 0, 0, 1, 0, 0, 0, 1]
            self.spacing = spacing
            self.width = width
            self.height = height
        }
    }

    /// The index of the one of parallel slices, each by its origin, that lies
    /// nearest to `place` along `normal`; `current` where none lies nearer.
    public static func slice(nearestTo place: SIMD3<Double>, normal: SIMD3<Double>, among origins: [SIMD3<Double>], current: Int) -> Int {
        func distance(_ index: Int) -> Double { abs(((origins[index] - place) * normal).sum()) }
        guard origins.indices.contains(current) else { return current }
        let nearest = origins.indices.min { distance($0) < distance($1) } ?? current
        // Half way between two, the rounding of the positions does not choose.
        return distance(nearest) < distance(current) - 0.001 ? nearest : current
    }

    /// The crossing (x, y) of `source` in `destination`, kept from 0 to its
    /// width and height; 0 along an axis whose pixels have no size.
    public static func position(x: Float, y: Float, from source: Image, to destination: Image) -> SIMD2<Float> {
        func inside(_ pixels: Float, _ size: Int) -> Float {
            pixels.isFinite ? min(max(pixels, 0), Float(size)) : 0
        }
        // The very crossing where the image is the same: no rounding moves it to the next pixel.
        if source == destination { return SIMD2(inside(x, source.width), inside(y, source.height)) }
        let patient = ImagePlaneCoordinates.patientPoint(x: Double(x), y: Double(y), pixelCenter: true,
                                                         originX: source.origin.x, originY: source.origin.y, originZ: source.origin.z,
                                                         orientation: source.orientation, spacingX: source.spacing.x, spacingY: source.spacing.y)
        let place = ImagePlaneCoordinates.slicePoint(patient, pixelCenter: true,
                                                     originX: destination.origin.x, originY: destination.origin.y, originZ: destination.origin.z,
                                                     orientation: destination.orientation, spacingX: destination.spacing.x,
                                                     spacingY: destination.spacing.y)
        return SIMD2(inside(Float(place.x / destination.spacing.x), destination.width),
                     inside(Float(place.y / destination.spacing.y), destination.height))
    }
}
