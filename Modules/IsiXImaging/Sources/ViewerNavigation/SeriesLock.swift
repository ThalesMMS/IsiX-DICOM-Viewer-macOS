//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreGraphics
import Foundation

/// Where a view stood when the user locked the series of different studies as
/// he had aligned them: one place for each plane he locked them in.
///
/// The offset is a difference of slice locations, and a slice location is a
/// coordinate along the axis its plane is nearest to: z on axial slices, y on
/// coronal ones. Measured in one plane it says nothing in another, where the
/// view has no lock until the user aligns the series there too; back in the
/// first plane, the first alignment holds.
public struct SeriesLock: Sendable, Equatable {

    public struct Place: Sendable, Equatable {
        /// The normal of the plane the view showed; zero for images that state none.
        public var normal: SIMD3<Float>
        /// The view's slice location less that of the viewer the lock came from.
        public var offset: Float
        /// Where it was panned, in pixels of its image.
        public var pan: CGPoint

        public init(normal: SIMD3<Float>, offset: Float, pan: CGPoint) {
            self.normal = normal
            self.offset = offset
            self.pan = pan
        }
    }

    public private(set) var places: [Place] = []

    public init() {}

    /// The place of the plane of `normal`; nil when the view was not locked in it.
    public func place(inPlaneOf normal: SIMD3<Float>) -> Place? {
        places.filter { Self.isSamePlane($0.normal, normal) }
            .min { Self.planeAngle($0.normal, normal) < Self.planeAngle($1.normal, normal) }
    }

    /// Keeps `place`, instead of the one its plane had.
    public mutating func keep(_ place: Place) {
        forget(planeOf: place.normal)
        places.append(place)
    }

    public mutating func forget(planeOf normal: SIMD3<Float>) {
        places.removeAll { Self.isSamePlane($0.normal, normal) }
    }

    /// Whether an offset measured in one of the planes holds in the other:
    /// under the angle at which series locked by hand follow each other, seen
    /// from either side, for a flip of the series turns its normal round.
    /// Images that state no plane are in one of their own.
    public static func isSamePlane(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        planeAngle(a, b) < SliceSynchronizer.manualPlaneTolerance
    }

    private static func planeAngle(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        if a == .zero || b == .zero { return a == b ? 0 : .pi }
        return min(SliceSynchronizer.angle(a, b), SliceSynchronizer.angle(a, -b))
    }
}
