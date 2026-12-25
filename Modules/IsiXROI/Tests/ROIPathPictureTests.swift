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
import Testing
@testable import IsiXROI

/// The pictures of a curved path of 120 mm as their view changes shape: the
/// vessel runs along the middle of the height, and what is drawn on it stays.
@Suite struct ROIPathPictureTests {

    /// The picture a view of this size asks for, a fifth larger than itself.
    private struct Picture {
        let columns: Int, rows: Int
        var spacing: CGFloat { 120 / CGFloat(columns) }
        init(_ width: Double, _ height: Double) { (columns, rows) = (Int(width * 1.2), Int(height * 1.2)) }
    }

    /// Where a row of `former` goes on `next`, moved from the middle or, as before, from the top.
    private func row(_ row: CGFloat, of former: Picture, on next: Picture, centres: Bool, aboutTheMiddle: Bool = true) -> CGFloat {
        let old = CGSize(width: former.spacing, height: former.spacing), new = CGSize(width: next.spacing, height: next.spacing)
        let shift = aboutTheMiddle ? ROIPlanarGeometry.middleShift(height: former.rows, spacing: former.spacing, newHeight: next.rows,
                                                                  newSpacing: next.spacing, centres: centres) : 0
        let moved = ROIPlanarGeometry.translation(from: CGPoint(x: 0, y: shift), spacing: old, to: .zero, newSpacing: new, centres: centres)
        return (row + moved.y) * former.spacing / next.spacing
    }

    @Test(arguments: [true, false]) func aRulerAcrossTheVesselStaysCentredOnIt(centres: Bool) {
        // The window made larger, and the Stenosis strip opened under the view, by how much the top moves from the middle.
        for (former, next, apart) in [(Picture(800, 400), Picture(1400, 850), 6.43), (Picture(800, 600), Picture(800, 394), -15.5)] {
            let middle = CGFloat(former.rows) / 2, half = 1.5 / former.spacing
            for (from, to) in [(former, next), (next, former)] {
                let centre = CGFloat(from.rows) / 2, reach = 1.5 / from.spacing
                let top = row(centre - reach, of: from, on: to, centres: centres), bottom = row(centre + reach, of: from, on: to, centres: centres)
                #expect(abs((top + bottom) / 2 - CGFloat(to.rows) / 2) < 1e-6)
                #expect(abs((bottom - top) * to.spacing - 3) < 1e-6)
            }
            // Moved from the top, the ruler left the vessel by the distances of the two shapes.
            let left = (row(middle - half, of: former, on: next, centres: false, aboutTheMiddle: false) + half * former.spacing / next.spacing
                - CGFloat(next.rows) / 2) * next.spacing
            #expect(abs(left + apart) < 0.05)
        }
    }
}
