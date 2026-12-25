/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation

// The interval between the slices of a 2D viewer's series and its correction:
// what the viewer learns from the first slices when the series has no interval
// yet, the stacking of slices that have no position, the reversal of a
// descending stack so that 3D texture mapping gets ascending data, the gantry
// tilt of the stack, and the geometry the slice interval sheet gives every
// slice. The viewer reads its DCMPix and applies the answers; nothing here
// knows DCMPix or the viewer.

/// What -computeIntervalFlipNow: does to a stack of more than two slices whose
/// interval is unknown (or always, when it flips now): read from slices 1 and 2.
public struct SliceIntervalCorrection: Sendable, Equatable {

    /// The orientation and the intervals slices 1 and 2 give.
    public let spacing: SliceStackSpacing
    /// The slices have no position (the first carries none, is read at
    /// 0, 0, 0, and the axis interval is 0): they are stacked along z by their
    /// spacing between slices, in the axial negative orientation.
    public let stacksWithoutPosition: Bool
    /// The axis interval, the spacing between slices when they are stacked.
    public let interval: Double
    /// The 3D interval, minus the spacing between slices when they are stacked.
    public let interval3D: Double
    /// Everything is loaded and the viewer asked to flip now.
    public let flipsNow: Bool

    /// nil when slices 1 and 2 do not have the same orientation, or have none:
    /// the viewer then leaves the stack as it is. `spacingBetweenSlices` is the
    /// first slice's, used only when the slices have no position.
    ///
    /// `firstOriginIsDefined` says the first slice carries its position. One
    /// that says it is at 0, 0, 0 is there: frames that all say so are frames
    /// of one place, a cine, and their spacing between slices does not make
    /// them a volume. Only slices that say nothing of where they are are
    /// stacked.
    public init?(orientation1: [Double], orientation2: [Double], origin1: [Double], origin2: [Double],
                 firstOrigin: [Double], firstOriginIsDefined: Bool, spacingBetweenSlices: Double, flipNow: Bool) {
        guard let spacing = SliceStackSpacing(orientation1: orientation1, orientation2: orientation2,
                                              origin1: origin1, origin2: origin2) else { return nil }
        var interval = spacing.interval, interval3D = spacing.interval3D
        var stacks = false
        if interval == 0 && !firstOriginIsDefined && firstOrigin[0] == 0 && firstOrigin[1] == 0 && firstOrigin[2] == 0 {
            interval = spacingBetweenSlices
            if interval != 0 {
                interval3D = -interval
                stacks = true
            }
        }
        self.spacing = spacing
        stacksWithoutPosition = stacks
        self.interval = interval
        self.interval3D = interval3D
        flipsNow = flipNow
    }

    /// A descending stack is reversed for 3D texture mapping, when the viewer
    /// flips now (and its slices all have the same size).
    public var reversesStack: Bool { interval < 0 && flipsNow }

    /// The interval every slice gets when the stack is not reversed.
    public var sliceInterval: Double {
        SliceStackSpacing.sliceInterval(interval: interval, interval3D: interval3D)
    }

    /// The interval every slice gets once the stack is reversed.
    public var reversedSliceInterval: Double {
        SliceStackSpacing.reversedSliceInterval(interval: interval, interval3D: interval3D)
    }

    // MARK: Slices without a position

    /// The orientation slices without a position get, as the viewer has always
    /// written it (a normal of 1, 0, 1, which the slice recomputes).
    public static let orientationWithoutPosition: [Float] = [1, 0, 0, 0, 1, 0, 1, 0, 1]

    /// The origins of `count` slices without a position, stacked along z
    /// `interval` apart from 0, 0, 0, accumulated in float.
    public static func originsWithoutPosition(count: Int, interval: Double) -> [[Float]] {
        var position: [Float] = [0, 0, 0]
        var origins: [[Float]] = []
        origins.reserveCapacity(count)
        for _ in 0..<count {
            origins.append(position)
            position[2] = Float(Double(position[2]) + interval)
        }
        return origins
    }

    // MARK: Gantry tilt

    /// What the angle between a stack's slices and its stacking direction says.
    public enum GantryTilt: Sendable, Equatable {
        /// 90 degrees or more: nothing is recorded.
        case none
        /// Below the tolerance: recorded, the series stays a volume; logged
        /// when above 0.001 degrees.
        case tolerated(degrees: Double)
        /// Above the tolerance: not a real 3D data set.
        case tilted(degrees: Double)

        public var degrees: Double? {
            switch self {
            case .none: return nil
            case .tolerated(let degrees), .tilted(let degrees): return degrees
            }
        }

        public var isTilted: Bool {
            if case .tilted = self { return true }
            return false
        }
    }

    /// `static float deg2rad = M_PI/180.0` of the former viewer: computed in
    /// double, kept as a float.
    static let degreesToRadians = Float(Double.pi / 180.0)

    /// The tilt of a stack from the angle, in radians, between the step from
    /// a slice to the next and the slices' normal, against the tolerance of the
    /// "MinimumTitledGantryTolerance" preference, in degrees.
    public static func gantryTilt(angle radians: Double, tolerance: Float) -> GantryTilt {
        let degrees = abs(radians) / Double(degreesToRadians)
        guard degrees < 90 else { return .none }
        return degrees > Double(tolerance) ? .tilted(degrees: degrees) : .tolerated(degrees: degrees)
    }

    // MARK: The slice interval sheet

    /// The sheet describes one stack in patient space, shared by all time points.
    public struct Sheet: Sendable, Equatable {
        public let interval: Float
        public let spacingX: Float
        public let spacingY: Float
        /// The nine cosines given to every slice.
        public let orientation: [Float]
        /// The closest orthogonal plane for the viewer's orientation tool.
        public let axis: Int
        /// The origin of the first slice at each time point.
        public let origin: [Float]
        private let step: SIMD3<Double>

        /// Use the same unit vectors as the image plane. Scaled axes are fine,
        /// but a zero vector or skewed axes cannot describe a rectangular image.
        public static func unitOrientation(_ vectors: [Float]) -> [Double]? {
            guard vectors.count == 6, vectors.allSatisfy(\.isFinite) else { return nil }
            let v = ImagePlaneGeometry.normalizedOrientation(vectors.map(Double.init))
            let dot = v[0] * v[3] + v[1] * v[4] + v[2] * v[5]
            guard abs(dot) <= sliceOrientationTolerance, v[6...8].contains(where: { $0 != 0 }) else { return nil }
            return v
        }

        /// nil when a value is missing or not a finite number, a spacing is not
        /// positive, or the interval is 0 for a series of more than one slice.
        /// `vectors` are the six cosines typed, `origin` the three coordinates.
        public init?(interval: Float?, spacingX: Float?, spacingY: Float?, vectors: [Float?], origin: [Float?], sliceCount: Int) {
            guard let interval, interval.isFinite, let spacingX, spacingX.isFinite, spacingX > 0,
                  let spacingY, spacingY.isFinite, spacingY > 0, sliceCount > 0,
                  interval != 0 || sliceCount == 1, vectors.count == 6, origin.count == 3 else { return nil }
            let typed = vectors.compactMap { $0 }, position = origin.compactMap { $0 }
            guard let v = Self.unitOrientation(typed), position.count == 3, position.allSatisfy(\.isFinite) else { return nil }
            let step = SIMD3(v[6], v[7], v[8]) * Double(interval)
            let axis = (0..<3).max { abs(v[6 + $0]) < abs(v[6 + $1]) }!
            // Image geometry is also used in single precision. Validate the
            // far end of the longest frame before changing any slice.
            for i in 0..<3 {
                let end = Double(position[i]) + step[i] * Double(sliceCount - 1)
                guard Float(end).isFinite else { return nil }
                if i == axis && sliceCount > 1 && (end - step[i] == end || Double(position[i]) + step[i] == Double(position[i])) {
                    return nil
                }
            }
            self.interval = interval
            self.spacingX = spacingX
            self.spacingY = spacingY
            orientation = v.map(Float.init)
            self.axis = axis
            self.step = step
            self.origin = position
        }

        /// The pixel ratio of the spacings.
        public var pixelRatio: Double { Double(spacingY) / Double(spacingX) }

        /// Whether an image of spacing `x`, `y` gets another one. The sheet
        /// shows seven digits of it, so one left as it was comes back rounded.
        public func changesSpacing(fromX x: Double, y: Double) -> Bool {
            abs(Double(spacingX) - x) > 1e-6 * abs(x) || abs(Double(spacingY) - y) > 1e-6 * abs(y)
        }

        /// Whether a stack gets another place in the patient, or its slices
        /// another distance: a stack at `origins`, whose first slice has the
        /// cosines `orientation` and the interval `interval`. A sheet closed as
        /// it opened, with the first slice's values in seven digits, changes
        /// nothing, unless the slices were not at even distances and one goes
        /// further than half a pixel to be so.
        public func movesSlices(at origins: [[Double]], orientation current: [Float], interval currentInterval: Double) -> Bool {
            guard let first = origins.first else { return false }
            func differs(_ typed: Float, _ value: Double) -> Bool { abs(Double(typed) - value) > 1e-6 * abs(value) }
            // Without an orientation the sheet shows the axial one.
            let cosines = Self.unitOrientation(Array(current.prefix(6))) ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
            if differs(interval, currentInterval) || zip(origin, first).contains(where: { differs($0, $1) })
                || zip(orientation, cosines).contains(where: { abs(Double($0) - $1) > 1e-5 }) { return true }
            let halfPixel = Double(min(spacingX, spacingY)) / 2
            return zip(origins, self.origins(sliceCounts: [origins.count])[0]).contains { old, new in
                let step = SIMD3(new[0] - old[0], new[1] - old[1], new[2] - old[2])
                return (step * step).sum().squareRoot() > halfPixel
            }
        }

        /// The origins of `counts[t]` slices of each time point t, in order.
        public func origins(sliceCounts counts: [Int]) -> [[[Double]]] {
            let start = SIMD3(Double(origin[0]), Double(origin[1]), Double(origin[2]))
            return counts.map { count in
                (0..<count).map { index in
                    let point = start + Double(index) * step
                    return [point.x, point.y, point.z]
                }
            }
        }
    }
}
