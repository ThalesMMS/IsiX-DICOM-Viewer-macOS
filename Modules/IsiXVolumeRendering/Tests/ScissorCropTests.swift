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
@testable import IsiXVolumeRendering

@Suite struct ScissorCropTests {
    private let square = [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10), CGPoint(x: 30, y: 30), CGPoint(x: 10, y: 30)]

    private func crop(_ planes: [Float], flipped: Bool = false) -> ScissorCrop {
        ScissorCrop(planes: planes, size: [40, 40, 20], flipped: flipped)
    }

    /// The area of a polygon, whichever way it goes round.
    private func area(_ polygon: [CGPoint]) -> Double {
        abs(polygon.indices.reduce(0.0) { sum, i in
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            return sum + Double(a.x * b.y - b.x * a.y) / 2
        })
    }

    @Test func anOutlineTheCropDoesNotReachIsTheSame() {
        #expect(crop([]).parts(of: square, orientation: 2, index: 3) == [square])
        #expect(crop([1, 0, 0, -5]).parts(of: square, orientation: 2, index: 3) == [square])
        #expect(crop([]).parts(of: [], orientation: 2, index: 3).isEmpty)
    }

    @Test func aPlaneOutsideTheCropHasNoOutline() {
        // z ≥ 12, in the planes of the images and in one of their rows.
        let deep = crop([0, 0, 1, -12])
        #expect(deep.parts(of: square, orientation: 2, index: 11).isEmpty)
        #expect(deep.parts(of: square, orientation: 2, index: 12) == [square])
        #expect(crop([0, 0, 1, -12], flipped: true).parts(of: square, orientation: 2, index: 7) == [square])
        #expect(crop([0, 0, 1, -12], flipped: true).parts(of: square, orientation: 2, index: 8).isEmpty)
        let row = deep.parts(of: [CGPoint(x: 5, y: 2), CGPoint(x: 25, y: 2), CGPoint(x: 25, y: 18), CGPoint(x: 5, y: 18)], orientation: 1, index: 9)
        #expect(row.count == 1 && row[0].map(\.y).min() == 12 && row[0].map(\.y).max() == 18)
    }

    @Test func anObliqueFaceCrossesEachPlaneElsewhere() {
        // x + z ≥ 24: each image is cut one column before the last one.
        let oblique = crop([1, 0, 1, -24])
        for image in 0..<20 {
            let parts = oblique.parts(of: square, orientation: 2, index: image)
            #expect(parts.count == 1)
            #expect(parts.first?.map(\.x).min() == CGFloat(max(24 - image, 10)))
            #expect(parts.first?.map(\.x).max() == 30)
        }
        // Within an image, x ≥ y keeps the triangle under the diagonal.
        let half = crop([1, -1, 0, 0]).parts(of: square, orientation: 2, index: 0)
        #expect(half.count == 1 && half[0].allSatisfy { $0.x >= $0.y })
        #expect(abs(area(half[0]) - 200) < 1)
    }

    @Test func aConcaveOutlineIsCutInParts() {
        // A U open upwards, cut above its base: its two arms, and nothing between them.
        let u = [(0, 0), (30, 0), (30, 30), (20, 30), (20, 10), (10, 10), (10, 30), (0, 30)].map { CGPoint(x: $0.0, y: $0.1) }
        let arms = crop([0, 1, 0, -20]).parts(of: u, orientation: 2, index: 0)
        #expect(arms.count == 2)
        #expect(arms.map { $0.map(\.x).min() }.sorted { $0! < $1! } == [0, 20])
        #expect(arms.allSatisfy { $0.map(\.x).max()! - $0.map(\.x).min()! == 10 && $0.map(\.y).min()! == 20 })
        // Below, the base holds the arms together.
        #expect(crop([0, -1, 0, 20]).parts(of: u, orientation: 2, index: 0).count == 1)
        // Two faces, each through both arms.
        let slices = crop([0, 1, 0, -15, 0, -1, 0, 25]).parts(of: u, orientation: 2, index: 0)
        #expect(slices.count == 2 && slices.allSatisfy { area($0) == 100 })
    }

    @Test func theBoundsHoldWhatTheCropLeaves() throws {
        #expect(crop([]).bounds == [0, 39, 0, 39, 0, 19])
        let cut = try #require(crop([1, 0, 0, -7.5, 0, 0, -1, 12]).bounds)
        #expect(zip(cut, [7.5, 39, 0, 39, 0, 12]).allSatisfy { abs($0 - $1) < 1e-6 })
        let flipped = try #require(crop([0, 0, -1, 12], flipped: true).bounds)
        #expect(abs(flipped[4] - 7) < 1e-6 && abs(flipped[5] - 19) < 1e-6)
        // x + y ≤ 20 leaves a corner of the images.
        let corner = try #require(crop([-1, -1, 0, 20]).bounds)
        #expect(abs(corner[1] - 20) < 1e-5 && abs(corner[3] - 20) < 1e-5)
        #expect(crop([1, 0, 0, -50]).bounds == nil)
        #expect(ScissorCrop(planes: [], size: [40, 40, 1], flipped: false).bounds == [0, 39, 0, 39, 0, 0])
    }
}
