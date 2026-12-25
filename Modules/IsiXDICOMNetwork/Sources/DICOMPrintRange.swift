//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The sliders show one-based inclusive image numbers in either order.
/// The converter walks zero-based indices from the lower end of the selection.
public struct DICOMPrintRange: Sendable {
    public let indices: Range<Int32>
    public let interval: Int32

    public init(from: Int32, to: Int32, interval: Int32) {
        let first = max(1, min(from, to))
        let last = max(first, max(from, to))
        indices = (first - 1)..<last
        self.interval = max(1, interval)
    }

    public var imageCount: Int32 {
        1 + (indices.upperBound - indices.lowerBound - 1) / interval
    }
}
