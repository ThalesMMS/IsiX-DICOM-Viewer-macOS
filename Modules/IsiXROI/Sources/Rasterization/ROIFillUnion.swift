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

/// The occupied runs on an axial image. Merge before painting so that no
/// exterior pass can touch pixels protected by another region on this slice.
public struct ROIFillUnion {
    private let width: Int
    private var rows: [RangeSet<Int>]

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        rows = Array(repeating: RangeSet(), count: max(0, height))
    }

    public mutating func include(polygon: [ROIPixelPoint]) {
        guard width > 0, !rows.isEmpty, polygon.count > 1 else { return }
        let clip = polygon.contains { $0.x < 0 || $0.y < 0 || $0.x >= width || $0.y >= rows.count }
        let vertices = clip ? ROIPolygonClip.clip(polygon, min: .zero, max: CGPoint(x: width, y: rows.count)) : polygon
        ROIScanline.forEachRow(of: vertices, rows: rows.count) { y, columns in
            for i in stride(from: 0, to: columns.count, by: 2) {
                let start = clamped(columns[i], 0, width)
                let end = clamped(columns[i + 1], 0, width - 1) + 1
                if start < end { rows[y].insert(contentsOf: start..<end) }
            }
        }
    }

    public mutating func include(brush: ROITexture) {
        guard brush.bytes != nil, brush.width > 0, brush.height > 0 else { return }
        let left = max(0, brush.originX), right = min(width, brush.originX + brush.width)
        let top = max(0, brush.originY), bottom = min(rows.count, brush.originY + brush.height)
        guard left < right, top < bottom else { return }
        for y in top..<bottom {
            var x = left
            while x < right {
                while x < right && !brush.painted(column: x, row: y) { x += 1 }
                let start = x
                while x < right && brush.painted(column: x, row: y) { x += 1 }
                if start < x { rows[y].insert(contentsOf: start..<x) }
            }
        }
    }

    /// Every gap, including the entire row if it has no covered pixels.
    public func fillOutside(on plane: ROIPlane, minimum: Float, maximum: Float, value: Float) {
        guard plane.isValid, plane.orientation == 2, width == plane.width, rows.count == plane.height else { return }
        for y in rows.indices {
            var start = 0
            for run in rows[y].ranges {
                plane.paint(row: y, from: start, count: run.lowerBound - start,
                            minimum: minimum, maximum: maximum, value: value, addition: false)
                start = run.upperBound
            }
            plane.paint(row: y, from: start, count: width - start, minimum: minimum, maximum: maximum, value: value, addition: false)
        }
    }
}
