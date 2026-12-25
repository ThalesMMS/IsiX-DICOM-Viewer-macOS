//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Where the frames of a fly-through lie on the curve through its steps. The
/// curve runs from 0, the first step, to 1, the last one.
public enum FlyThruPath {
    /// The place on the curve of point `index` of `count` spread evenly over
    /// it. Each place comes from its index, not from a sum of intervals, whose
    /// rounding passed 1 before the last point for nearly half of the counts;
    /// the last one is exactly 1. A single point is at the start.
    public static func parameter(_ index: Int, of count: Int) -> Float {
        guard count > 1, index > 0 else { return 0 }
        return index >= count - 1 ? 1 : Float(Double(index) / Double(count - 1))
    }

    /// The place of each step on a scale from 0 to `frames`, the number of
    /// frames of the path: one for each step, the last one at `frames`.
    public static func stepPositions(steps: Int, frames: Int) -> [Int] {
        return (0 ..< max(steps, 0)).map { $0 * max(frames, 0) / max(steps - 1, 1) }
    }

    /// The index in the path's `count` cameras of a frame counted from 1, as
    /// the slider counts them. A frame before the first or after the last is
    /// that one, where the slider stops too; nil for a path without cameras.
    public static func index(ofFrame frame: Int, count: Int) -> Int? {
        return count > 0 ? min(max(frame, 1), count) - 1 : nil
    }
}
