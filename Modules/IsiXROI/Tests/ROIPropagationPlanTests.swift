//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
import IsiXROI

/// Where a propagation of ROIs goes, and the fills of the Set Pixels sheet.
struct ROIPropagationPlanTests {

    func range(_ current: Int, _ imageNumber: Int, _ count: Int, flipped: Bool = false) -> Range<Int> {
        ROIPropagationPlan.imageRange(current: current, imageNumber: imageNumber, count: count, flipped: flipped)
    }

    @Test func theRangeReachesTheImageThePanelNamesInBothDirections() {
        // From index 5 of 10, "Im: 6/10", or "Im: 5/10" with flipped data.
        #expect(range(5, -3, 10) == 0..<6)
        #expect(range(5, 0, 10) == 0..<6)
        #expect(range(5, 3, 10) == 2..<6)
        #expect(range(5, 9, 10) == 5..<9)
        #expect(range(5, 40, 10) == 5..<10)
        #expect(range(5, 8, 10, flipped: true) == 2..<6)
        #expect(range(5, 2, 10, flipped: true) == 5..<9)
        #expect(range(5, 40, 10, flipped: true) == 0..<6)
        #expect(range(5, -3, 10, flipped: true) == 5..<10)
        #expect(range(0, 1, 0).isEmpty)
    }

    @Test func theTimePointStaysInsideTheListsAndTheirFirstSlot() {
        #expect(ROIPropagationPlan.movieIndex(2, movieCount: 0) == 0)
        #expect(ROIPropagationPlan.movieIndex(7, movieCount: 3) == 2)
        #expect(ROIPropagationPlan.movieIndex(-4, movieCount: 3) == 0)
        #expect(ROIPropagationPlan.movieIndex(1, movieCount: 3) == 1)
    }

    @Test func thePlansLeaveOutTheCurrentImage() {
        let series = ROIPropagationPlan.series(movie: 1, current: 3, range: 2..<6, copies: false)
        #expect(series.destinations.map(\.slice) == [2, 4, 5])
        #expect(series.destinations.allSatisfy { $0.movie == 1 })
        #expect(!series.copies && series.unaliasesCopies)
        let slab = ROIPropagationPlan.slab(movie: 0, current: 5, range: 5..<8)
        #expect(slab.destinations.map(\.slice) == [6, 7] && slab.copies && slab.unaliasesCopies)
        let times = ROIPropagationPlan.timePoints(movie: 1, movieCount: 4, slice: 9, copies: true)
        #expect(times.destinations == [.init(movie: 0, slice: 9), .init(movie: 2, slice: 9), .init(movie: 3, slice: 9)])
        #expect(times.copies && !times.unaliasesCopies)
    }
}

struct ROISetPixelsJobTests {
    typealias Fill = ROISetPixelsJob.Fill

    func job(_ scope: ROISetPixelsJob.Scope, in4D: Bool = false, outside: Bool = false) -> ROISetPixelsJob {
        ROISetPixelsJob(scope: scope, propagateIn4D: in4D, outside: outside, minValue: -1, maxValue: 1, newValue: 0, revert: false)
    }

    @Test func theSheetsTagsAreTheScopes() {
        #expect(ROISetPixelsJob.Scope(tag: 0) == .sameNameAsSelected)
        #expect(ROISetPixelsJob.Scope(tag: 1) == .everyROI)
        #expect(ROISetPixelsJob.Scope(tag: 2) == .everyPixel)
        #expect(ROISetPixelsJob.Scope(tag: 5) == .sameNameAsSelected)
    }

    @Test func theROIsWithTheSelectedNameAreFilled() {
        let names: [[String?]] = [["Liver", "Kidney"], [], [nil, "Liver"]]
        #expect(job(.sameNameAsSelected).fills(movie: 1, sliceCounts: [3, 3], roiNames: names, selectedName: "Liver")
                == [Fill(movie: 1, slice: 0, rois: [0]), Fill(movie: 1, slice: 2, rois: [1])])
        #expect(job(.sameNameAsSelected).fills(movie: 0, sliceCounts: [3], roiNames: names, selectedName: nil).isEmpty)
        #expect(job(.everyROI).fills(movie: 0, sliceCounts: [3], roiNames: names, selectedName: nil)
                == [Fill(movie: 0, slice: 0, rois: [0, 1]), Fill(movie: 0, slice: 2, rois: [0, 1])])
    }

    @Test func namesAreComparedAsTheyAreWritten() {
        // A precomposed and a decomposed "é" are two names.
        #expect(job(.sameNameAsSelected).fills(movie: 0, sliceCounts: [1], roiNames: [["f\u{E9}mur"]], selectedName: "fe\u{301}mur").isEmpty)
    }

    @Test func anAbsentTargetCannotTurnOutsideIntoEveryPixel() {
        let outside = job(.sameNameAsSelected, in4D: true, outside: true)
        for name: String? in [nil, "missing"] {
            #expect(outside.fills(movie: 0, sliceCounts: [2, 2], roiNames: [["other"], []], selectedName: name).isEmpty)
        }
        #expect(job(.everyROI, outside: true).fills(movie: 0, sliceCounts: [2], roiNames: [[], []], selectedName: nil).isEmpty)
    }

    @Test func everyPixelIgnoresThePreviousSideAndUsesEachRequestedStackLength() {
        for outside in [false, true] {
            let single = job(.everyPixel, outside: outside)
            let all = job(.everyPixel, in4D: true, outside: outside)
            #expect(single.fillsOutside && all.fillsOutside)
            let current = [Fill(movie: 1, slice: 0, rois: []), Fill(movie: 1, slice: 1, rois: [])]
            let counts = [1, 2, 0, 3]
            #expect(single.fills(movie: 1, sliceCounts: counts, roiNames: [], selectedName: nil) == current)
            let expected = [Fill(movie: 0, slice: 0, rois: [])] + current + (0..<3).map { Fill(movie: 3, slice: $0, rois: []) }
            #expect(all.fills(movie: 1, sliceCounts: counts, roiNames: [["a"], []], selectedName: "a") == expected)
        }
        #expect(!job(.sameNameAsSelected).fillsOutside)
    }

    @Test func inFourDimensionsEachROIFillsTheSameImageOfEveryTimePoint() {
        #expect(job(.everyROI, in4D: true).fills(movie: 1, sliceCounts: [1, 2], roiNames: [["a"], ["a", "b"]], selectedName: nil)
                == [Fill(movie: 0, slice: 0, rois: [0]), Fill(movie: 1, slice: 0, rois: [0]), Fill(movie: 1, slice: 1, rois: [0, 1])])
    }

    @Test func outsideAnImageWithoutAROIIsFilledWhole() {
        let names: [[String?]] = [["a", "b", "a"], ["b"]]
        #expect(job(.sameNameAsSelected, outside: true).fills(movie: 0, sliceCounts: [2], roiNames: names, selectedName: "a")
                == [Fill(movie: 0, slice: 0, rois: [0, 2]), Fill(movie: 0, slice: 1, rois: [])])
        #expect(job(.sameNameAsSelected, in4D: true, outside: true).fills(movie: 0, sliceCounts: [2, 2], roiNames: names, selectedName: "a")
                == [Fill(movie: 0, slice: 0, rois: [0, 2]), Fill(movie: 1, slice: 0, rois: [0, 2]),
                    Fill(movie: 0, slice: 1, rois: []), Fill(movie: 1, slice: 1, rois: [])])
    }

    @Test func outsideProtectsDisjointAndOverlappingRegionsThroughTheirLastRow() {
        func square(_ x: Int) -> [ROIPixelPoint] {
            [.init(x: x, y: 8), .init(x: x + 12, y: 8), .init(x: x + 12, y: 20), .init(x: x, y: 20)]
        }
        for x in [40, 16, 8] {
            var union = ROIFillUnion(width: 64, height: 64)
            union.include(polygon: square(8))
            union.include(polygon: square(x))
            var pixels = [Float](repeating: 101, count: 4096)
            pixels.withUnsafeMutableBufferPointer { buffer in
                let plane = ROIPlane(pixels: buffer.baseAddress!, width: 64, height: 64, sliceCount: 3,
                                     orientation: 2, stackNo: 1, isRGB: false)
                union.fillOutside(on: plane, minimum: 101, maximum: 101, value: 777)
            }
            let expected: [Float] = pixels.indices.map { i in
                let inside = (8...20).contains(i / 64) && ((8...20).contains(i % 64) || (x...x + 12).contains(i % 64))
                return inside ? 101 : 777
            }
            #expect(pixels == expected)
        }
    }

    @Test func clippedBrushAndPolygonShareOneExteriorWithInclusiveIntensityLimits() {
        var union = ROIFillUnion(width: 6, height: 3)
        union.include(polygon: [.init(x: 3, y: -1), .init(x: 8, y: -1), .init(x: 8, y: 1), .init(x: 3, y: 1)])
        let bytes: [UInt8] = [0, 1, 0, 2, 255, 0, 0, 1, 0, 0]
        bytes.withUnsafeBufferPointer { data in
            union.include(brush: ROITexture(bytes: data.baseAddress, width: 5, height: 2, originX: -1, originY: 1))
        }
        var pixels: [Float] = [99, 100, 101, 102, 103, 104, 105, 100, 101, 102, 103, 104, 105, 100, 101, 102, 103, 104, 105, 99]
        pixels.withUnsafeMutableBufferPointer { buffer in
            let plane = ROIPlane(pixels: buffer.baseAddress! + 1, width: 6, height: 3, sliceCount: 1,
                                 orientation: 2, stackNo: 0, isRGB: false)
            union.fillOutside(on: plane, minimum: 101, maximum: 104, value: 777)
        }
        #expect(pixels == [99, 100, 777, 777, 103, 104, 105, 100, 777, 102, 103, 104, 105, 100, 101, 777, 777, 777, 105, 99])
    }
}
