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
import IsiXROI

/// The brush filters, the merge of brushes and the polygon a brush becomes.
struct BrushROIOperationsTests {

    @Test func theMenuTagsNameTheFourFilters() {
        #expect(BrushROIOperations.Morphology(tag: 0) == .erode)
        #expect(BrushROIOperations.Morphology(tag: 1) == .dilate)
        #expect(BrushROIOperations.Morphology(tag: 2) == .close)
        #expect(BrushROIOperations.Morphology(tag: 3) == .open)
        #expect(BrushROIOperations.Morphology(tag: 4) == nil)
        #expect(BrushROIOperations.Morphology(rawValue: "dilate") == .dilate)
    }

    @Test func theLastBrushReceivesTheOthersAndTheOtherROIsAreLeftAlone() {
        let plan = BrushROIOperations.mergePlan(isBrush: [true, false, true, true])
        #expect(plan?.target == 3)
        #expect(plan?.merged == [0, 2])
        #expect(BrushROIOperations.mergePlan(isBrush: [true])?.merged == [])
        #expect(BrushROIOperations.mergePlan(isBrush: [false, false]) == nil)
        #expect(BrushROIOperations.mergePlan(isBrush: []) == nil)
    }

    /// The bytes of a mask drawn with characters: a dot is empty.
    private func mask(_ rows: String...) -> (bytes: [UInt8], width: Int, height: Int) {
        (rows.joined().map { $0 == "." ? 0 : 255 }, rows[0].count, rows.count)
    }

    @Test func theRegionsOfAMaskComeLargestFirst() {
        let m = mask("##...#",
                     "#...##",
                     "...###",
                     "##....")
        let regions = BrushROIOperations.regions(of: m.bytes, width: m.width, height: m.height)
        #expect(regions.map { $0.sorted() } == [[5, 10, 11, 15, 16, 17], [0, 1, 6], [18, 19]])
        #expect(BrushROIOperations.regions(of: mask("###", "#.#", "###").bytes, width: 3, height: 3).map(\.count) == [8])
        #expect(BrushROIOperations.regions(of: mask("...").bytes, width: 3, height: 1).isEmpty)
        #expect(BrushROIOperations.regions(of: nil, width: 3, height: 3).isEmpty)
    }

    @Test func pixelsThatTouchAtACornerAreTwoRegions() {
        let m = mask("##..",
                     "##..",
                     "..#.")
        #expect(BrushROIOperations.regions(of: m.bytes, width: m.width, height: m.height).map(\.count) == [4, 1])
    }

    @Test func aHoleIsEmptyPixelsTheMaskSurrounds() {
        func hasHole(_ m: (bytes: [UInt8], width: Int, height: Int)) -> Bool {
            BrushROIOperations.hasHole(in: m.bytes, width: m.width, height: m.height)
        }
        #expect(hasHole(mask("###", "#.#", "###")))
        #expect(!hasHole(mask("###", "#.#", "#.#")))
        // The corner left open by two pixels that only touch there.
        #expect(!hasHole(mask("##.", "#.#", "###")))
        #expect(!hasHole(mask("#.#", "...", "#.#")))
        #expect(!BrushROIOperations.hasHole(in: nil, width: 3, height: 3))
    }

    @Test func thePolygonIsSpreadAlongTheContourMovedByTheMaskCorner() {
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 0), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 2)]
        let points = BrushROIOperations.polygonPoints(contour: square, maskCorner: (10, 20), numPoints: 8)
        #expect(points.count == 8)
        #expect(points[0] == CGPoint(x: 10, y: 20))
        #expect(points[1] == CGPoint(x: 11, y: 20))
        #expect(points[2] == CGPoint(x: 12, y: 20))
        // The last one is between the last contour point and the first.
        #expect(points[7] == CGPoint(x: 10, y: 21))
        #expect(BrushROIOperations.polygonPoints(contour: [], maskCorner: (0, 0), numPoints: 8).isEmpty)
    }
}
