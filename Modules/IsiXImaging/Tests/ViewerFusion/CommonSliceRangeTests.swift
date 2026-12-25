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
import simd
@testable import IsiXImaging

/// Two fused stacks of transverse slices, cut to what they share and shown
/// reformatted, the highest slice at the top, one over the other.
struct CommonSliceRangeTests {
    private func stack(_ first: Float, _ interval: Float, _ count: Int) -> CommonSliceRange.Stack {
        .init(first: first, last: first + Float(count - 1) * interval, interval: Double(interval), count: count)
    }

    private func reversed(_ s: CommonSliceRange.Stack) -> CommonSliceRange.Stack {
        .init(first: s.last, last: s.first, interval: -s.interval, count: s.count)
    }

    @Test func eachStackIsCutToTheLocationsBothCover() {
        let cut = CommonSliceRange(stack(-1000, 5, 200), stack(-998, 3, 331))
        #expect((cut.firstStart, cut.firstCount) == (0, 199))
        #expect((cut.secondStart, cut.secondCount) == (0, 331))
        let inside = CommonSliceRange(stack(-100, 1, 300), stack(-50, 4, 26))
        #expect((inside.firstStart, inside.firstCount) == (50, 101))
        #expect((inside.secondStart, inside.secondCount) == (0, 26))
    }

    @Test func theLastSliceInCommonIsKept() {
        var truncated = 0
        for step in 0..<400 {
            let first = -987.3 + Float(step) * 0.37, interval: Float = 3.27
            let whole = CommonSliceRange.Stack(first: first, last: first + 98 * interval, interval: Double(interval), count: 99)
            if Int(Double(whole.last - whole.first) / whole.interval) != 98 { truncated += 1 }
            for s in [whole, reversed(whole)] {
                let cut = CommonSliceRange(s, s)
                #expect((cut.firstStart, cut.firstCount) == (0, 99) && (cut.secondStart, cut.secondCount) == (0, 99), "from \(first) mm")
            }
        }
        #expect(truncated > 0, "no location of the test loses its slice to the division")
        // A location between two slices is still not the next one.
        #expect(stack(0, 5, 10).index(at: 24.9) == 4)
        #expect(stack(0, 0, 1).index(at: 0) == 0)
    }

    /// The reformatted coronal of a cut stack: rows of 1 mm pixels along x, the highest slice at the top.
    private struct Coronal {
        let top: Double, spacing: Double, rows: Int, columns: Int, columnSpacing: Double
        var pixelRatio: Double { spacing / columnSpacing }

        init(_ s: CommonSliceRange.Stack, start: Int, count: Int, columnSpacing: Double) {
            let ends = [start, start + count - 1].map { Double(s.first) + Double($0) * s.interval }
            top = max(ends[0], ends[1])
            spacing = abs(s.interval)
            rows = count
            columns = Int((400 / columnSpacing).rounded())
            self.columnSpacing = columnSpacing
        }

        func plane(_ o: UnsafePointer<Double>) -> ImagePlaneCoordinates.Plane {
            .init(originX: -200 + columnSpacing / 2, originY: 0, originZ: top, spacingX: columnSpacing, spacingY: spacing,
                  width: columns, height: rows, orientation: o)
        }

        /// The location under a point of the view, in mm: a pixel's centre is half a pixel from its corner.
        func location(_ backing: CGPoint, scale: Float, origin: CGPoint, rotation: Float, flips: (Bool, Bool)) -> Double {
            let pixel = PlanarPresentation.fusedImagePixel(backing: backing, frame: CGSize(width: 900, height: 700), xFlipped: flips.0, yFlipped: flips.1,
                                                           scale: scale, rotation: rotation, origin: origin,
                                                           image: (width: columns, height: rows, pixelRatio: pixelRatio))
            return top - (Double(pixel.y) - 0.5) * spacing
        }
    }

    @Test func oneLocationIsUnderOnePointOfBothReformattedImages() {
        let coronal: [Double] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        let ct = stack(-1000, 5, 200), pet = stack(-998, 3, 331)
        for (a, b) in [(ct, pet), (reversed(ct), pet), (ct, reversed(pet)), (reversed(ct), reversed(pet))] {
            let cut = CommonSliceRange(a, b)
            let host = Coronal(a, start: cut.firstStart, count: cut.firstCount, columnSpacing: 1)
            let fused = Coronal(b, start: cut.secondStart, count: cut.secondCount, columnSpacing: 4)
            let delta = coronal.withUnsafeBufferPointer { o in
                ImagePlaneCoordinates.originDelta(destination: fused.plane(o.baseAddress!), sender: host.plane(o.baseAddress!), senderRatio: host.pixelRatio)
            }
            #expect(abs(delta.y) > 0.5, "the centres of the two cuts are one: nothing is tested")
            for (pan, scale, rotation, flips) in [(CGPoint.zero, Float(1), Float(0), (false, false)), (CGPoint(x: 40, y: -75), 2.5, 0, (false, true)),
                                                  (CGPoint(x: -12, y: 30), 0.6, 90, (true, false)), (CGPoint(x: 5, y: 9), 1.7, 25, (true, true))] {
                let placed = SettingsPropagation.pan(pan, delta: delta, scale: scale)
                for point in [CGPoint(x: 450, y: 350), CGPoint(x: 300, y: 120), CGPoint(x: 700, y: 610)] {
                    let under = host.location(point, scale: scale, origin: pan, rotation: rotation, flips: flips)
                    let over = fused.location(point, scale: scale * 4, origin: placed, rotation: rotation, flips: flips)
                    #expect(abs(under - over) < 0.01, "\(under) mm under \(over) mm at \(point)")
                }
            }
        }
    }

    @Test func imagesOfOneGridAreNotMoved() {
        let coronal: [Double] = [1, 0, 0, 0, 0, -1, 0, 1, 0]
        let s = stack(-1000.3, 3.27, 200), cut = CommonSliceRange(s, s)
        let host = Coronal(s, start: cut.firstStart, count: cut.firstCount, columnSpacing: 1)
        let fused = Coronal(s, start: cut.secondStart, count: cut.secondCount, columnSpacing: 4)
        let delta = coronal.withUnsafeBufferPointer { o in
            ImagePlaneCoordinates.originDelta(destination: fused.plane(o.baseAddress!), sender: host.plane(o.baseAddress!), senderRatio: host.pixelRatio)
        }
        #expect(delta.y == 0)
    }
}
