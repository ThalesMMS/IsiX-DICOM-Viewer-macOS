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

/// The spline of curved outlines, the brush mask, the drag constraints and the
/// ultrasound units: what the ROI class draws and edits with.
@Suite struct ROIInteractionSupportTests {
    @Test func splinePassesThroughItsPoints() throws {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 35), CGPoint(x: 45, y: -10), CGPoint(x: 60, y: 15)]
        let pieces = try #require(ROISpline.pieces(points, scale: 1))
        #expect(pieces.count == points.count - 1)
        for (index, piece) in pieces.enumerated() {
            // Each piece, a cubic of the distance along it, starts at its
            // point and ends, its length further, at the next.
            #expect(abs(piece.x.a - Double(points[index].x)) < 1e-9 && abs(piece.y.a - Double(points[index].y)) < 1e-9)
            let h = piece.length
            let x = piece.x.a + h * (piece.x.b + h * (piece.x.c + h * piece.x.d))
            let y = piece.y.a + h * (piece.y.b + h * (piece.y.c + h * piece.y.d))
            #expect(abs(x - Double(points[index + 1].x)) < 1e-6 && abs(y - Double(points[index + 1].y)) < 1e-6)
            #expect(piece.segment == index && piece.length > 0)
        }
        let smooth = ROISpline.smooth(points, scale: 1)
        #expect(smooth.points.first == points.first && smooth.points.last == points.last)
        #expect(smooth.points.count == smooth.segments.count && smooth.points.count > points.count)
        // A larger zoom samples the curve more finely.
        #expect(ROISpline.smooth(points, scale: 5).points.count > smooth.points.count)
        // One point has no piece; two equal points cannot be smoothed.
        #expect(ROISpline.pieces([CGPoint(x: 1, y: 1)], scale: 1)?.isEmpty == true)
        // The closed outline is the curve back to the first point, or the points no curve goes through.
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)]
        #expect(ROISpline.closedOutline(through: corners) == ROISpline.smooth(corners + [corners[0]], scale: 5).points)
        #expect(ROISpline.closedOutline(through: corners + [corners[0]]) == corners + [corners[0]])
        #expect(ROISpline.closedOutline(through: Array(corners.prefix(2))) == Array(corners.prefix(2)))
        #expect(ROISpline.pieces([CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 4, y: 2)], scale: 1) == nil)
    }

    /// A vertex of a damaged file: the segments to it are straight, so that the
    /// outline ends, and it holds no point that is not finite.
    @Test(arguments: [1e8, 1e200, -1e200, .greatestFiniteMagnitude])
    func splineOfAVertexFarBeyondTheImageEnds(far: Double) {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: far, y: 50), CGPoint(x: 0, y: 40)]
        for scale in [1.0, 5] {
            let smooth = ROISpline.smooth(corners + [corners[0]], scale: scale)
            #expect(smooth.points.count <= 5000 && smooth.points.count == smooth.segments.count)
            #expect(smooth.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            #expect(corners.allSatisfy { smooth.points.contains($0) } && smooth.points.last == corners[0])
            // Nothing between the vertices of the segments to and from the far one.
            #expect(smooth.segments.filter { $0 == 1 }.count == 1 && smooth.segments.filter { $0 == 2 }.count == 1)
        }
    }

    /// Curves drawn in the application are sampled along their whole length.
    @Test func splineSamplesEveryPixelOfItsSegments() throws {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 0.1, y: 0.1), CGPoint(x: 400, y: 35), CGPoint(x: 65535, y: -10)]
        let pieces = try #require(ROISpline.pieces(points, scale: 5))
        let smooth = ROISpline.smooth(points, scale: 5)
        #expect(smooth.points.count == pieces.reduce(1) { $0 + 1 + Int($1.length) })
        for piece in pieces {
            let samples = zip(smooth.points, smooth.segments).filter { $0.1 == piece.segment }.map(\.0)
            for (j, sample) in samples.prefix(1 + Int(piece.length)).enumerated() where j % 97 == 0 {
                let t = Double(j)
                let x = piece.x.a.addingProduct(piece.x.b, t).addingProduct(piece.x.c, t * t).addingProduct(piece.x.d, t * t * t)
                let y = piece.y.a.addingProduct(piece.y.b, t).addingProduct(piece.y.c, t * t).addingProduct(piece.y.d, t * t * t)
                #expect(sample == CGPoint(x: x, y: y))
            }
        }
    }

    @Test func brushPaintsReducesAndConverts() {
        var mask = ROIBrushMask()
        var released = 0
        mask.paint(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 20), thickness: 6, value: 0xFF) { released += 1 }
        #expect(mask.buffer != nil && mask.width > 0 && mask.height > 0)
        #expect(mask.upLeftX <= 17 && mask.downRightX >= 43 && mask.upLeftY <= 17 && mask.downRightY >= 23)
        // The painted line's middle is set, a point far above it is not.
        let inside = Int((30 - mask.upLeftX) + mask.width * (20 - mask.upLeftY))
        #expect(mask.buffer![inside] == 0xFF)
        // Erasing everything leaves an empty mask.
        mask.paint(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 50, y: 20), thickness: 20, value: 0) { released += 1 }
        #expect(mask.reduceIfPossible().empty)
        #expect(released >= 1)
        free(mask.buffer)
        // Coordinates convert as the Objective-C (int) cast did on arm64.
        #expect(ROIBrushMask.int32(2.9) == 2 && ROIBrushMask.int32(-2.9) == -2)
        #expect(ROIBrushMask.int32(.nan) == 0 && ROIBrushMask.int32(1e12) == .max && ROIBrushMask.int32(-1e12) == .min)
    }

    /// A mask of `width` × `height` painted pixels from (`x`, `y`) on.
    private func block(_ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) -> ROIBrushMask {
        var mask = ROIBrushMask()
        let count = Int(width) * Int(height)
        mask.buffer = malloc(count)?.assumingMemoryBound(to: UInt8.self)
        if let buffer = mask.buffer { memset(buffer, 0xFF, count) }
        mask.width = width
        mask.height = height
        mask.upLeftX = x
        mask.upLeftY = y
        mask.downRightX = x + width - 1
        mask.downRightY = y + height - 1
        return mask
    }

    /// The painted pixels of a mask, where they are in the image.
    private func painted(_ mask: ROIBrushMask) -> Set<SIMD2<Int>> {
        var pixels: Set<SIMD2<Int>> = []
        guard let buffer = mask.buffer else { return pixels }
        for y in 0..<Int(mask.height) {
            for x in 0..<Int(mask.width) where buffer[x + y * Int(mask.width)] != 0 {
                pixels.insert(SIMD2(x + Int(mask.upLeftX), y + Int(mask.upLeftY)))
            }
        }
        return pixels
    }

    /// The pixels nearer than `radius` to one of the line from `a` to `b`:
    /// what a stroke of the brush covers.
    private func covered(from a: CGPoint, to b: CGPoint, radius: Int) -> Set<SIMD2<Int>> {
        var pixels: Set<SIMD2<Int>> = []
        for (x, y) in ROIBrushMask.line(from: (Int32(a.x), Int32(a.y)), to: (Int32(b.x), Int32(b.y))) {
            for dy in -radius...radius {
                for dx in -radius...radius where dx * dx + dy * dy < radius * radius { pixels.insert(SIMD2(x + dx, y + dy)) }
            }
        }
        return pixels
    }

    /// Paints and erases a stroke over the same mask: painting adds what the
    /// brush covers to what was there and erasing takes it away, and nothing
    /// else changes. Answers the mask after painting, its bytes freed.
    @discardableResult
    private func checkStroke(over x: Int32, _ y: Int32, _ width: Int32, _ height: Int32, from a: CGPoint, to b: CGPoint, radius: Int,
                             _ location: SourceLocation = #_sourceLocation) -> ROIBrushMask {
        var painting = block(x, y, width, height), erasing = block(x, y, width, height)
        let before = painted(painting), brush = covered(from: a, to: b, radius: radius)
        painting.paint(from: a, to: b, thickness: Float(radius), value: 0xFF) {}
        #expect(painted(painting) == before.union(brush), sourceLocation: location)
        erasing.paint(from: a, to: b, thickness: Float(radius), value: 0) {}
        #expect(painted(erasing) == before.subtracting(brush), sourceLocation: location)
        for mask in [painting, erasing] {
            #expect(mask.downRightX == mask.upLeftX + mask.width - 1 && mask.downRightY == mask.upLeftY + mask.height - 1, sourceLocation: location)
            free(mask.buffer)
        }
        painting.buffer = nil
        return painting
    }

    @Test func brushLargerThanTheMaskLeavesItsPixelsInPlace() {
        // The mask grows on both sides of both axes.
        let centre = CGPoint(x: 105, y: 105)
        checkStroke(over: 100, 100, 10, 10, from: centre, to: centre, radius: 20)
        checkStroke(over: 100, 100, 10, 10, from: centre, to: centre, radius: 8)
        #expect(covered(from: centre, to: centre, radius: 20).count == 1245)

        // A thin strip erased by a wider brush: only its first row, out of the
        // brush's reach, is left, and where it was.
        var strip = block(100, 100, 4, 40)
        strip.paint(from: CGPoint(x: 102, y: 120), to: CGPoint(x: 102, y: 120), thickness: 20, value: 0) {}
        #expect(painted(strip) == Set((100...103).map { SIMD2($0, 100) }))
        free(strip.buffer)

        // Both sides of one axis: across alone, down alone, and down with the left.
        checkStroke(over: 100, 80, 4, 60, from: CGPoint(x: 102, y: 110), to: CGPoint(x: 102, y: 110), radius: 20)
        checkStroke(over: 80, 100, 60, 4, from: CGPoint(x: 110, y: 102), to: CGPoint(x: 110, y: 102), radius: 20)
        checkStroke(over: 100, 100, 30, 30, from: CGPoint(x: 100, y: 115), to: CGPoint(x: 100, y: 115), radius: 20)
        // And during a stroke.
        checkStroke(over: 100, 100, 10, 10, from: centre, to: CGPoint(x: 111, y: 102), radius: 12)
    }

    @Test func brushGrowsTheMaskOnOneSide() {
        // The brush, of 5, passes one edge of a mask from 100 to 159, or a
        // corner; the mask holds it with four pixels to spare.
        let edges: [(CGPoint, [Int32])] = [
            (CGPoint(x: 130, y: 130), [100, 100, 159, 159]),
            (CGPoint(x: 101, y: 130), [92, 100, 159, 159]), (CGPoint(x: 158, y: 130), [100, 100, 167, 159]),
            (CGPoint(x: 130, y: 101), [100, 92, 159, 159]), (CGPoint(x: 130, y: 158), [100, 100, 159, 167]),
            (CGPoint(x: 101, y: 101), [92, 92, 159, 159]), (CGPoint(x: 158, y: 158), [100, 100, 167, 167]),
            (CGPoint(x: 101, y: 158), [92, 100, 159, 167]), (CGPoint(x: 158, y: 101), [100, 92, 167, 159]),
        ]
        for (point, frame) in edges {
            let mask = checkStroke(over: 100, 100, 60, 60, from: point, to: point, radius: 5)
            #expect([mask.upLeftX, mask.upLeftY, mask.downRightX, mask.downRightY] == frame)
        }
    }

    @Test func brushIsHeldWhereTheStrokeStarts() {
        // A new brush ROI is an empty mask of 2 × 2 under the click, and the
        // pointer may already be far when the first drag comes.
        let start = CGPoint(x: 100, y: 100)
        for end in [CGPoint(x: 130, y: 100), CGPoint(x: 70, y: 100), CGPoint(x: 100, y: 130), CGPoint(x: 100, y: 70), CGPoint(x: 126, y: 83)] {
            var mask = block(100, 100, 2, 2)
            if let buffer = mask.buffer { memset(buffer, 0, 4) }
            mask.paint(from: start, to: end, thickness: 10, value: 0xFF) {}
            #expect(painted(mask) == covered(from: start, to: end, radius: 10))
            free(mask.buffer)
        }
    }

    @Test func brushKeepsTheBytesACornerLeavesOut() {
        // An archived mask may tell a lower right corner short of its bytes.
        var mask = block(100, 100, 10, 10)
        mask.downRightX = 99
        mask.downRightY = 99
        let before = painted(mask), point = CGPoint(x: 90, y: 90)
        mask.paint(from: point, to: point, thickness: 3, value: 0xFF) {}
        #expect(painted(mask) == before.union(covered(from: point, to: point, radius: 3)))
        #expect(mask.downRightX == 109 && mask.downRightY == 109 && mask.width == 27 && mask.height == 27)
        free(mask.buffer)
    }

    @Test func brushMovesEachPixelOfALargeMaskExactly() throws {
        // More pixels than a Float counts one by one.
        let width = 6000, height = 3000
        var mask = block(100, 100, Int32(width), Int32(height))
        let last = try #require(mask.buffer) + (height - 1) * width
        for x in 0..<width { last[x] = x % 3 == 0 ? 0xFF : 0 }
        mask.paint(from: CGPoint(x: 101, y: 200), to: CGPoint(x: 101, y: 200), thickness: 5, value: 0xFF) {}
        let row = try #require(mask.buffer) + (height - 1) * Int(mask.width)
        #expect(mask.upLeftX == 92 && mask.width == 6008)
        #expect((0..<Int(mask.width)).allSatisfy { (row[$0] != 0) == ($0 >= 8 && ($0 - 8) % 3 == 0) })
        free(mask.buffer)
    }

    /// Merges two masks and frees their bytes: the union's painted pixels, and
    /// its rectangle (the upper left corner, the size and the lower right one).
    private func merged(_ a: ROIBrushMask, _ b: ROIBrushMask) -> (pixels: Set<SIMD2<Int>>, frame: [Int32]) {
        var union = a
        union.merge(with: b)
        defer {
            free(union.buffer)
            free(b.buffer)
        }
        return (painted(union), [union.upLeftX, union.upLeftY, union.width, union.height, union.downRightX, union.downRightY])
    }

    @Test func mergeKeepsTheLastColumnAndRow() {
        // Tight masks side by side, one above the other, and apart on both axes.
        for (x, y, frame) in [(10, 0, [0, 0, 20, 10, 19, 9]), (0, 10, [0, 0, 10, 20, 9, 19]), (12, 13, [0, 0, 22, 23, 21, 22])] as [(Int32, Int32, [Int32])] {
            let expected = painted(block(0, 0, 10, 10)).union(painted(block(x, y, 10, 10)))
            #expect(expected.count == 200)
            for union in [merged(block(0, 0, 10, 10), block(x, y, 10, 10)), merged(block(x, y, 10, 10), block(0, 0, 10, 10))] {
                #expect(union.pixels == expected && union.frame == frame)
            }
        }
        // One held by the other changes nothing, whichever takes the other.
        let whole = painted(block(4, 6, 10, 10))
        for (x, y) in [(6, 8), (4, 6), (9, 11)] as [(Int32, Int32)] {
            for union in [merged(block(4, 6, 10, 10), block(x, y, 5, 5)), merged(block(x, y, 5, 5), block(4, 6, 10, 10))] {
                #expect(union.pixels == whole && union.frame == [4, 6, 10, 10, 13, 15])
            }
        }
    }

    @Test func mergeOfMasksWithAMarginOrAFarCorner() {
        // Empty borders around both, as a stroke leaves them: every painted
        // pixel stays, and so does the border.
        func bordered(_ x: Int32, _ y: Int32) -> ROIBrushMask {
            var mask = block(x, y, 6, 6)
            mask.addMargin(3)
            return mask
        }
        let expected = painted(block(10, 10, 6, 6)).union(painted(block(14, 13, 6, 6)))
        let union = merged(bordered(10, 10), bordered(14, 13))
        #expect(union.pixels == expected && union.frame == [7, 7, 16, 15, 22, 21])

        // A corner told one pixel past the mask adds no empty column or row.
        var far = block(10, 0, 10, 10)
        far.downRightX += 1
        far.downRightY += 1
        #expect(merged(block(0, 0, 10, 10), far).frame == [0, 0, 20, 10, 19, 9])
    }

    @Test func everyPaintedPixelAnswersAClick() {
        // The clicks that hit a mask, at the corner and the middle of each
        // pixel from three before it to three after.
        func hits(_ mask: ROIBrushMask) -> Set<SIMD2<Int>> {
            var pixels: Set<SIMD2<Int>> = []
            for y in Int(mask.upLeftY) - 3..<Int(mask.upLeftY + mask.height) + 3 {
                for x in Int(mask.upLeftX) - 3..<Int(mask.upLeftX + mask.width) + 3 {
                    let corner = mask.isPainted(at: CGPoint(x: x, y: y)), middle = mask.isPainted(at: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                    #expect(corner == middle)
                    if middle { pixels.insert(SIMD2(x, y)) }
                }
            }
            return pixels
        }
        // Tight masks, one of them left and above the image's first pixel.
        for (x, y, width, height) in [(20, 30, 1, 4), (20, 30, 4, 1), (20, 30, 3, 3), (20, 30, 10, 10), (-3, -2, 3, 2)] as [(Int32, Int32, Int32, Int32)] {
            let mask = block(x, y, width, height)
            #expect(hits(mask) == painted(mask) && painted(mask).count == Int(width * height))
            free(mask.buffer)
        }
        // The pixels that are not painted answer none, nor does a corner past the mask.
        var mask = block(20, 30, 3, 3)
        mask.buffer?[4] = 0
        mask.buffer?[8] = 0
        mask.downRightX += 1
        mask.downRightY += 1
        #expect(hits(mask) == painted(mask) && painted(mask).count == 7)
        free(mask.buffer)
        mask.buffer = nil
        #expect(!mask.isPainted(at: CGPoint(x: 21, y: 31)))
        #expect(!mask.isPainted(at: CGPoint(x: CGFloat.nan, y: 31)))
    }

    @Test func dragConstraintsHoldInMillimetres() {
        let shift = UInt32(1 << 17), option = UInt32(1 << 19), command = UInt32(1 << 20)
        #expect(ROIDragConstraint.isConstrained(modifierFlags: shift | option))
        #expect(!ROIDragConstraint.isConstrained(modifierFlags: shift) && !ROIDragConstraint.isConstrained(modifierFlags: shift | option | command))
        #expect(ROIDragConstraint.pixelRatio(spacingX: 0.5, spacingY: 0.625) == 1.25)
        #expect(ROIDragConstraint.constrainedWidth(-10, height: 40, ratio: 1.25) == -50)
        let end = ROIDragConstraint.constrainedLengthEnd(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 160, y: 145), ratio: 1.25)
        #expect(end == CGPoint(x: 160, y: 148))
    }

    @Test func rectangleTurnsOverTheSideItsCornerIsDraggedPast() {
        let start = CGRect(x: 100, y: 200, width: 50, height: 30)
        func told(_ rect: CGRect, _ corner: Int) -> [CGFloat] { [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, CGFloat(corner)] }
        func dragged(_ corner: Int, _ points: [CGPoint]) -> [CGFloat] {
            var (rect, held) = (start, corner)
            for point in points { (rect, held) = ROIDragConstraint.resized(rect, corner: held, to: point) }
            return told(rect, held)
        }
        // The lower right corner from 150 to 60 in steps of 10, and back, through the opposite side itself.
        let left = stride(from: 140, through: 60, by: -10).map { CGPoint(x: $0, y: 230) }
        let right = stride(from: 70, through: 150, by: 10).map { CGPoint(x: $0, y: 230) }
        #expect(dragged(3, left) == told(CGRect(x: 60, y: 200, width: 40, height: 30), 2))
        #expect(dragged(3, left + right) == told(start, 3))

        // Every corner past the side across, past the one above or below, past both, and back.
        let corners = [1: CGPoint(x: 100, y: 200), 2: CGPoint(x: 100, y: 230), 3: CGPoint(x: 150, y: 230), 4: CGPoint(x: 150, y: 200)]
        let across = [1: 4, 4: 1, 2: 3, 3: 2], along = [1: 2, 2: 1, 3: 4, 4: 3]
        for (corner, at) in corners {
            let fixed = CGPoint(x: 250 - at.x, y: 430 - at.y), past = CGPoint(x: 2 * fixed.x - at.x, y: 2 * fixed.y - at.y)
            let turnedX = CGRect(x: min(fixed.x, past.x), y: 200, width: 50, height: 30)
            let turnedY = CGRect(x: 100, y: min(fixed.y, past.y), width: 50, height: 30)
            func steps(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
                (1...10).map { CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 10, y: a.y + (b.y - a.y) * CGFloat($0) / 10) }
            }
            let x = steps(at, CGPoint(x: past.x, y: at.y)), y = steps(at, CGPoint(x: at.x, y: past.y)), both = steps(at, past)
            #expect(dragged(corner, x) == told(turnedX, across[corner]!))
            #expect(dragged(corner, y) == told(turnedY, along[corner]!))
            #expect(dragged(corner, both) == told(CGRect(x: turnedX.minX, y: turnedY.minY, width: 50, height: 30), across[along[corner]!]!))
            for out in [x, y, both] { #expect(dragged(corner, out + out.reversed() + [at]) == told(start, corner)) }
        }
        // No handle held.
        let none = ROIDragConstraint.resized(start, corner: -1, to: .zero)
        #expect(told(none.rect, none.corner) == told(start, -1))
    }

    @Test func ultrasoundUnitsByCode() {
        #expect(ROIUltrasoundUnits.names.count == 13)
        #expect(ROIUltrasoundUnits.name(of: 3) == "cm" && ROIUltrasoundUnits.name(of: 12) == "\u{00B0}")
        #expect(ROIUltrasoundUnits.name(of: 13) == "unknown" && ROIUltrasoundUnits.name(of: -1) == "unknown")
    }
}
