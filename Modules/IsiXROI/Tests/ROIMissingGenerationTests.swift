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

/// What generating the missing ROIs of one name came to.
struct ROIMissingGenerationTests {

    /// The pairs of each gap between masks of squares, given by their left
    /// edges and sides: as «images: first>last ...», a whole mask by all its squares.
    private func gaps(_ images: [[[(x: CGFloat, side: CGFloat)]]]) -> [String] {
        typealias Mask = [(x: CGFloat, side: CGFloat)]
        func largest(_ mask: Mask) -> Mask { mask.sorted { $0.side > $1.side } }
        func name(_ mask: Mask) -> String { mask.map { "\(Int($0.x))" }.joined(separator: "+") }
        return ROIMissingGeneration.gaps(in: images, regions: { mask in mask.count == 1 ? [mask] : largest(mask).map { [$0] } }, points: { mask in
            let (x, side) = largest(mask)[0]
            return [CGPoint(x: x, y: 0), CGPoint(x: x + side, y: 0), CGPoint(x: x + side, y: side), CGPoint(x: x, y: side)]
        }).map { gap in "\(gap.from)-\(gap.to): " + gap.pairs.map { name($0.first) + ">" + name($0.last) }.joined(separator: " ") }
    }

    @Test func theRegionsOfTwoMasksArePairedIntoOneGap() {
        #expect(gaps([[[(0, 20), (100, 10)]], [], [], [[(2, 20), (102, 10)]]]) == ["0-3: 0>2 100>102"])
        // The largest is on the other side.
        #expect(gaps([[[(0, 20), (100, 10)]], [], [[(2, 10), (102, 20)]]]) == ["0-2: 0>2 100>102"])
        // Only one goes on.
        #expect(gaps([[[(0, 20), (100, 10)]], [], [[(102, 20)]]]) == ["0-2: 100>102"])
    }

    @Test func masksOfOneRegionArePairedAsBefore() {
        #expect(gaps([[[(0, 20)], [(100, 10)]], [], [[(2, 20)], [(102, 10)]]]) == ["0-2: 0>2", "0-2: 100>102"])
        #expect(gaps([[[(0, 20)]], [], [[(50, 20)]]]).isEmpty)
        #expect(gaps([[[(0, 20)], [(100, 10)]], [[(0, 20)]], [[(2, 20)], [(102, 10)]]]) == ["0-2: 100>102"])
    }

    @Test func anImageWithAMaskIsLeftAsItIsDrawn() {
        let both: [(x: CGFloat, side: CGFloat)] = [(0, 20), (100, 10)], one: [(x: CGFloat, side: CGFloat)] = [(0, 20)]
        #expect(gaps([[both], [one], [both]]).isEmpty)
        #expect(gaps([[both], [one], [], [both]]) == ["1-3: 0>0"])
    }

    @Test func theLargestRegionsArePairedWhereTheMaskSplits() {
        #expect(gaps([[[(0, 20)]], [], [[(0, 12), (15, 3)]]]) == ["0-2: 0>0+15"])
        // Beside a region that does not split.
        #expect(gaps([[[(0, 20), (100, 10)]], [], [[(0, 12), (15, 3), (100, 10)]]]) == ["0-2: 100>100 0+100>0+15+100"])
    }

    @Test func generatedROIsAreTheOutcomeWhateverTheImages() {
        #expect(ROIMissingGeneration.outcome(sourceImages: [2, 6], generatedCount: 3) == .generated)
        #expect(ROIMissingGeneration.outcome(sourceImages: [], generatedCount: 1) == .generated)
    }

    @Test func oneImageAloneHasNothingToMorphTowards() {
        #expect(ROIMissingGeneration.outcome(sourceImages: [4], generatedCount: 0) == .singleImage)
        // Two ROIs of the name on the same image are still one image.
        #expect(ROIMissingGeneration.outcome(sourceImages: [4, 4], generatedCount: 0) == .singleImage)
    }

    @Test func imagesWithoutAGapMissNothing() {
        #expect(ROIMissingGeneration.outcome(sourceImages: [3, 4, 5], generatedCount: 0) == .nothingMissing)
        #expect(ROIMissingGeneration.outcome(sourceImages: [5, 3, 4, 4], generatedCount: 0) == .nothingMissing)
    }

    @Test func aGapLeftEmptyOrNoROIWithAnAreaIsAFailure() {
        #expect(ROIMissingGeneration.outcome(sourceImages: [2, 6], generatedCount: 0) == .notGenerated)
        #expect(ROIMissingGeneration.outcome(sourceImages: [], generatedCount: 0) == .notGenerated)
    }
}
