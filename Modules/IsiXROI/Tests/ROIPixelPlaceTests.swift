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

@Suite struct ROIPixelPlaceTests {
    private let shift = CGVector(dx: -2.25, dy: 40.5), spacing = CGSize(width: 0.5, height: 0.25)

    @Test func aROIFollowsTheContentOfItsImage() {
        let outline = ROIPixelPlace(points: [CGPoint(x: 10, y: 20), CGPoint(x: 1, y: 500)], imageOrigin: CGPoint(x: 100, y: -30)).moved(by: shift, spacing: spacing)
        // Past the edge of the image too: its content went there.
        #expect(outline.points == [CGPoint(x: 7.75, y: 60.5), CGPoint(x: -1.25, y: 540.5)])
        // Its place in the plane, in mm, is the one it had.
        #expect(outline.imageOrigin == CGPoint(x: 101.125, y: -40.125))
        #expect(outline.imageOrigin.y + outline.points[0].y * spacing.height == -30 + 20 * spacing.height)
        #expect(outline.rectOrigin == nil && outline.brushCorners == nil)

        let oval = ROIPixelPlace(rectOrigin: CGPoint(x: 3, y: 4), imageOrigin: .zero).moved(by: shift, spacing: spacing)
        #expect(oval.rectOrigin == CGPoint(x: 0.75, y: 44.5))
    }

    @Test func aBrushMovesByWholePixelsAndComesBack() {
        let brush = ROIPixelPlace(brushCorners: SIMD4(5, 6, 15, 26), imageOrigin: .zero)
        let moved = brush.moved(by: shift, spacing: spacing)
        #expect(moved.brushCorners == SIMD4(3, 47, 13, 67))
        #expect(moved.moved(by: CGVector(dx: -shift.dx, dy: -shift.dy), spacing: spacing) == brush)
    }
}
