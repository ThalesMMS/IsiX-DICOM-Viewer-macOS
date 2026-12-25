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
import Testing
@testable import IsiXROI

/// A brush whose image moves and zooms under it, as a ROI follows its image:
/// the mask it has is the edited one, or is taken for it, and the next is made
/// from the reference.
@Suite struct ROIBrushReferenceTests {

    private final class Brush {
        var mask = ROIBrushMask()
        var grid: ROIBrushReference.Grid
        var reference: ROIBrushReference?

        init(diameter: Int32, at x: Int32, _ y: Int32, on grid: ROIBrushReference.Grid) {
            self.grid = grid
            mask.width = diameter
            mask.height = diameter
            mask.buffer = calloc(Int(diameter) * Int(diameter), 1)!.assumingMemoryBound(to: UInt8.self)
            ROIBrushMask.fillCircle(mask.buffer!, width: diameter, value: 0xFF)
            mask.upLeftX = x
            mask.upLeftY = y
            mask.downRightX = x + diameter
            mask.downRightY = y + diameter
        }

        deinit { free(mask.buffer) }

        func follow(_ next: ROIBrushReference.Grid) {
            if reference?.made(mask, on: grid) != true { reference = ROIBrushReference(mask, on: grid) }
            let made = reference!.mask(on: next)!
            free(mask.buffer)
            mask = made
            grid = next
        }

        var bytes: [UInt8] { [UInt8](UnsafeBufferPointer(start: mask.buffer, count: Int(mask.width * mask.height))) }

        /// The middle of the mask, in mm.
        var centre: CGPoint {
            CGPoint(x: grid.origin.x + (Double(mask.upLeftX) + Double(mask.width) / 2) * grid.spacing.width,
                    y: grid.origin.y + (Double(mask.upLeftY) + Double(mask.height) / 2) * grid.spacing.height)
        }
    }

    private func grid(_ spacing: Double, _ x: Double, _ y: Double) -> ROIBrushReference.Grid {
        .init(spacing: CGSize(width: spacing, height: spacing), origin: CGPoint(x: x, y: y), centres: false)
    }

    /// A slow drag: each event moves the image by less than half a pixel of
    /// the plane, and the mask made from the one before never moved.
    @Test func aSlowDragDoesNotLeaveTheBrushBehind() {
        let brush = Brush(diameter: 17, at: 100, 80, on: grid(0.7, -120, -90))
        let painted = brush.centre
        for step in 1...200 {
            brush.follow(grid(0.7, -120 + 0.21 * Double(step), -90 - 0.3 * Double(step)))
            #expect(abs(brush.centre.x - painted.x) <= 0.7 && abs(brush.centre.y - painted.y) <= 0.7)
        }
        // The same steps, each from the mask of the one before.
        let old = Brush(diameter: 17, at: 100, 80, on: grid(0.7, -120, -90))
        for step in 1...200 {
            old.reference = nil
            old.follow(grid(0.7, -120 + 0.21 * Double(step), -90 - 0.3 * Double(step)))
        }
        #expect(abs(old.centre.x - painted.x) > 40)
    }

    @Test func zoomingInAndBackGivesThePaintedMaskBack() {
        let first = grid(0.7, -120, -90)
        let brush = Brush(diameter: 17, at: 100, 80, on: first)
        let bytes = brush.bytes, area = Double(bytes.count { $0 != 0 }) * 0.49
        for step in 1...40 {
            let spacing = 0.7 / (1 + 3 * Double(step) / 40)
            brush.follow(grid(spacing, -120 + 0.4 * Double(step), -90 + 0.35 * Double(step)))
            let now = Double(brush.bytes.count { $0 != 0 }) * spacing * spacing
            #expect(now > area * 0.85 && now < area * 1.15)
        }
        #expect(brush.mask.width == 68)
        brush.follow(first)
        #expect(brush.bytes == bytes && brush.mask.width == 17 && brush.mask.upLeftX == 100 && brush.mask.upLeftY == 80)
    }

    /// What the user, a filter or a plugin did to the mask on screen is the
    /// brush from then on.
    @Test func anEditOnTheZoomedMaskIsTheNewReference() {
        let brush = Brush(diameter: 17, at: 100, 80, on: grid(0.7, -120, -90))
        let zoomed = grid(0.35, -100, -70)
        brush.follow(zoomed)
        #expect(brush.reference!.made(brush.mask, on: zoomed))
        // Painted: two pixels of the zoomed mask, in place.
        brush.mask.buffer![0] = 0xFF
        brush.mask.buffer![1] = 0xFF
        #expect(!brush.reference!.made(brush.mask, on: zoomed))
        let edited = brush.bytes
        brush.follow(grid(0.7, -120, -90))
        brush.follow(zoomed)
        #expect(brush.bytes == edited)

        // Moved by hand: its corner only.
        brush.mask.upLeftX += 9
        let moved = brush.centre
        #expect(!brush.reference!.made(brush.mask, on: zoomed))
        for step in 1...50 { brush.follow(grid(0.35, -100 + 0.1 * Double(step), -70)) }
        #expect(abs(brush.centre.x - moved.x) <= 0.35 && brush.bytes == edited)
        // Its image taken for another one is a change too.
        #expect(!brush.reference!.made(brush.mask, on: zoomed))
    }

    /// Empty borders cut off, and an origin counted from another place, are no
    /// edits: the painted mask still comes back.
    @Test func trimmingAndMovingTheOriginKeepTheReference() {
        let first = grid(0.7, -120, -90)
        let brush = Brush(diameter: 17, at: 100, 80, on: first)
        for i in 0..<17 * 5 { brush.mask.buffer![i] = 0 } // Five empty rows, twenty of the zoomed mask.
        let bytes = brush.bytes
        let zoomed = grid(0.175, -100, -70)
        brush.follow(zoomed)
        #expect(brush.mask.reduceIfPossible().replaced)
        brush.reference!.trimmed(to: brush.mask)
        #expect(brush.reference!.made(brush.mask, on: zoomed))

        brush.reference!.moveOrigin(by: CGPoint(x: 0.25, y: -0.5))
        brush.grid.origin.x += 0.25
        brush.grid.origin.y -= 0.5
        #expect(brush.reference!.made(brush.mask, on: brush.grid))
        brush.follow(grid(0.7, -119.75, -90.5))
        #expect(brush.bytes == bytes && brush.mask.upLeftX == 100 && brush.mask.upLeftY == 80)
    }

    @Test func aMaskWithoutPixelsHasNoReference() {
        #expect(ROIBrushReference(ROIBrushMask(), on: grid(1, 0, 0)) == nil)
    }
}
