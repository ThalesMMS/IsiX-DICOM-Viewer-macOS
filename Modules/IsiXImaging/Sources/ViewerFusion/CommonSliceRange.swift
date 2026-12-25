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

/// The slices two fused stacks have in common: each stack is cut to the
/// locations both cover, by its own first location and interval. Stacks of
/// different intervals are cut at different places, up to a slice apart, and
/// their centres with them: the views place one over the other by where the
/// cut slices are (`ImagePlaneCoordinates.originDelta`).
public struct CommonSliceRange: Equatable, Sendable {
    /// A stack by the locations of its first and last slices, in mm. The
    /// interval is negative where the locations descend.
    public struct Stack: Sendable {
        public var first: Float
        public var last: Float
        public var interval: Double
        public var count: Int

        public init(first: Float, last: Float, interval: Double, count: Int) {
            self.first = first
            self.last = last
            self.interval = interval
            self.count = count
        }

        var highest: Float { interval > 0 ? last : first }
        var lowest: Float { interval > 0 ? first : last }

        /// The slice at a location, or the one before it, from the first. A
        /// location a thousandth of an interval from a slice is that slice's:
        /// single precision gives 97.9999 for the 98th, which cut it off.
        func index(at location: Float) -> Int {
            let quotient = Double(location - first) / interval
            let nearest = quotient.rounded()
            return ImagePlaneCoordinates.cLong(abs(quotient - nearest) < 0.001 ? nearest : quotient)
        }

        func range(from lower: Float, to higher: Float) -> (start: Int, count: Int) {
            let ends = (index(at: higher), index(at: lower))
            let start = max(min(ends.0, ends.1), 0)
            let length = Int(Int32(truncatingIfNeeded: ends.0 &- ends.1).magnitude) + 1
            return (start, start &+ length > count ? count &- start : length)
        }
    }

    public let firstStart: Int, firstCount: Int
    public let secondStart: Int, secondCount: Int

    public init(_ first: Stack, _ second: Stack) {
        let higher = min(first.highest, second.highest), lower = max(first.lowest, second.lowest)
        (firstStart, firstCount) = first.range(from: lower, to: higher)
        (secondStart, secondCount) = second.range(from: lower, to: higher)
    }
}
