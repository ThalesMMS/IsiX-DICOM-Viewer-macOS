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
@testable import IsiXVolumeRendering

/// How close the points of the 16-bit CLUT editor may stand.
@Suite struct CLUTEditorScaleTests {
    @Test func spacingFollowsTheRangeUpToTen() {
        #expect(CLUTEditorScale(minimum: -1024, maximum: 3071).pointSpacing == 10)
        #expect(CLUTEditorScale(minimum: -1000, maximum: 3000).pointSpacing == 10)
        #expect(CLUTEditorScale(minimum: -100_000, maximum: 100_000).pointSpacing == 10)
        #expect(CLUTEditorScale(minimum: 0, maximum: 20).pointSpacing == 0.05)
        #expect(CLUTEditorScale(minimum: 0, maximum: 1).pointSpacing == 0.0025)
        // Without a range, never 0: two points would meet.
        #expect(CLUTEditorScale(minimum: 5, maximum: 5).pointSpacing == 10)
        #expect(CLUTEditorScale(minimum: .nan, maximum: 1).pointSpacing == 10)
    }

    @Test func pointsStayBetweenTheirNeighbours() {
        let ct = CLUTEditorScale(minimum: -1024, maximum: 3071), suv = CLUTEditorScale(minimum: 0, maximum: 20)
        #expect(ct.value(195, after: 12, before: 202) == 192)
        #expect(ct.value(15, after: 12, before: 202) == 22)
        #expect(ct.value(100, after: 12, before: 202) == 100)
        #expect(ct.value(-3000, after: nil, before: 202) == -3000)
        #expect(suv.value(10, after: 9, before: 11) == 10)
        #expect(suv.value(12, after: 9, before: 11) == 10.95)
        #expect(suv.value(8, after: 9, before: nil) == 9.05)
    }

    @Test func aWindowTakesTheWholeCurveInItsProportions() {
        let ct = CLUTEditorScale(minimum: -1024, maximum: 3071), curve = [12.0, 202, 404, 549]
        // Up and wider, up, down, wider, narrower, and far from where the curve is.
        for (level, width) in [(1500.0, 2000.0), (2000, 537), (-500, 537), (280.5, 3000), (280.5, 100), (-900, 150), (2900, 60)] {
            let windowed = ct.windowed(curve, level: level, width: width)
            for (x, value) in zip(windowed, curve) {
                #expect(abs(x - (level - width / 2 + (value - 12) / 537 * width)) < 1e-9, "\(level)/\(width): \(windowed)")
            }
        }
        // A middle point nearer the end than the start keeps its side of the window.
        #expect(ct.windowed([0, 80, 100], level: 100, width: 200) == [0, 160, 200])
    }

    @Test func aNarrowWindowKeepsThePointsApart() {
        let ct = CLUTEditorScale(minimum: -1024, maximum: 3071)
        #expect(ct.windowed([0, 10, 20, 1000], level: 100, width: 200) == [0, 10, 20, 200])
        #expect(ct.windowed([0, 980, 990, 1000], level: 100, width: 200) == [0, 180, 190, 200])
        // Four points need 30.
        #expect(ct.windowed([12, 202, 404, 549], level: 100, width: 0.1) == [85, 95, 105, 115])
        // Points all at one value have no proportions to keep.
        #expect(ct.windowed([5, 5, 5], level: 100, width: 200) == [0, 100, 200])
    }

    @Test func aPointIsItselfAndNotItsNeighbour() {
        for scale in [CLUTEditorScale(minimum: 0, maximum: 1), CLUTEditorScale(minimum: -1024, maximum: 3071)] {
            #expect(scale.isSameValue(0.45, Double(Float(0.45))))
            #expect(!scale.isSameValue(0.45, 0.45 + scale.pointSpacing))
        }
    }

    @Test func labelsHaveDecimalsInASmallRange() {
        #expect(CLUTEditorScale.labelFormat("value : %1$.0f\nalpha : %2$.3f", range: 20) == "value : %1$.4f\nalpha : %2$.3f")
        #expect(CLUTEditorScale.labelFormat("value : %.0f", range: 50) == "value : %.0f")
        #expect(CLUTEditorScale.cursorLabel(at: 9.05, range: 20) == "x: 9.0500")
        #expect(CLUTEditorScale.cursorLabel(at: -0.7, range: 4095) == "x: 0")
        #expect(CLUTEditorScale.cursorLabel(at: 40.9, range: 4095) == "x: 40")
    }
}
