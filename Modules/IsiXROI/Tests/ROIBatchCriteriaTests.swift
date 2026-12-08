//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXROI

/// Which ROIs of a series a criterion names, and what a ROI made from a
/// description must have.
@Suite struct ROIBatchCriteriaTests {

    typealias Facts = ROIBatchCriteria.Facts

    static let liver = Facts(group: 7, name: "Liver", tool: 20, isLocked: true, isHidden: false)
    static let spleen = Facts(group: 7, name: "Spleen", tool: 20, isLocked: false, isHidden: true)
    static let length = Facts(group: 0, name: "Liver span", tool: 5, isLocked: false, isHidden: false)

    @Test func noCriterionNamesEveryROI() {
        let all = ROIBatchCriteria()
        for facts in [Self.liver, Self.spleen, Self.length] { #expect(all.matches(facts)) }
        #expect(all.includes(phase: 3, slice: 250))
        #expect(all.phases(among: 4) == 0..<4 && all.slices(among: 300) == 0..<300)
    }

    @Test func everyCriterionGivenMustHold() {
        #expect(ROIBatchCriteria(group: 7).matches(Self.liver) && !ROIBatchCriteria(group: 7).matches(Self.length))
        #expect(ROIBatchCriteria(group: ROIGroups.ungrouped).matches(Self.length) && !ROIBatchCriteria(group: ROIGroups.ungrouped).matches(Self.liver))
        #expect(ROIBatchCriteria(name: "Liver").matches(Self.liver) && !ROIBatchCriteria(name: "Liver").matches(Self.length))
        #expect(ROIBatchCriteria(namePrefix: "Liver").matches(Self.length) && !ROIBatchCriteria(namePrefix: "Liver").matches(Self.spleen))
        #expect(ROIBatchCriteria(tools: [5, 6]).matches(Self.length) && !ROIBatchCriteria(tools: [5, 6]).matches(Self.liver))
        #expect(!ROIBatchCriteria(tools: []).matches(Self.length))
        #expect(ROIBatchCriteria(isLocked: true).matches(Self.liver) && !ROIBatchCriteria(isLocked: true).matches(Self.spleen))
        #expect(ROIBatchCriteria(isHidden: true).matches(Self.spleen) && !ROIBatchCriteria(isHidden: false).matches(Self.spleen))
        let both = ROIBatchCriteria(group: 7, isLocked: false)
        #expect(both.matches(Self.spleen) && !both.matches(Self.liver) && !both.matches(Self.length))
    }

    @Test func theImagesAndTimePointsAskedAreTheOnesLookedAt() {
        let some = ROIBatchCriteria(slices: 10...20, phase: 1)
        #expect(some.includes(phase: 1, slice: 10) && some.includes(phase: 1, slice: 20))
        #expect(!some.includes(phase: 0, slice: 15) && !some.includes(phase: 1, slice: 21))
        #expect(some.phases(among: 3) == 1..<2 && some.phases(among: 1) == 0..<0)
        #expect(some.slices(among: 100) == 10..<21 && some.slices(among: 15) == 10..<15)
        #expect(some.slices(among: 5) == 0..<0 && some.slices(among: 0) == 0..<0)
        #expect(ROIBatchCriteria(slices: -3...2).slices(among: 10) == 0..<3)
        #expect(ROIBatchCriteria(phase: -1).phases(among: 3) == 0..<0)
        #expect(ROIBatchCriteria().slices(among: 0) == 0..<0 && ROIBatchCriteria().phases(among: 0) == 0..<0)
    }

    @Test func eachShapeTakesItsPoints() {
        typealias Rules = ROIDraftRules
        #expect(Rules.pointCount(of: .point) == 1...1 && Rules.pointCount(of: .text) == 1...1)
        #expect(Rules.pointCount(of: .line) == 2...2 && Rules.pointCount(of: .rectangle) == 2...2 && Rules.pointCount(of: .oval) == 2...2)
        #expect(Rules.pointCount(of: .angle) == 3...3)
        #expect(Rules.pointCount(of: .polygon).contains(3) && !Rules.pointCount(of: .polygon).contains(2) && Rules.pointCount(of: .polygon).contains(5000))
        #expect(Rules.pointCount(of: .polyline).contains(2) && !Rules.pointCount(of: .polyline).contains(1))
        #expect(Rules.pointCountText(of: .angle) == "3" && Rules.pointCountText(of: .polygon) == "at least 3")
    }

    @Test func aGroupIsANumberOtherThanNoGroup() {
        #expect(ROIDraftRules.isGroup(786_000_000.25) && ROIDraftRules.isGroup(-1))
        #expect(!ROIDraftRules.isGroup(0) && !ROIDraftRules.isGroup(.nan) && !ROIDraftRules.isGroup(.infinity))
    }
}
