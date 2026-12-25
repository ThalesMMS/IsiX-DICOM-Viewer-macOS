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
@testable import IsiXVolumeRendering

@Suite struct RegularCTStackTests {
    private func slice(_ i: Int, offset: Double = 0, phase: String = "1", columns: Int = 64,
                       orientation: [Double] = [0,1,0,-1,0,0]) -> RegularCTStack.Slice? {
        .init(key: String(i), columns: columns, rows: 96, position: [42 + offset,13,Double(i)*2.5],
              orientation: orientation, pixelSpacing: [1.3,0.7], group: [phase], spacingBetweenSlices: 2.5)
    }

    @Test func sortsInPhysicalSpaceAndPreservesAxes() throws {
        let stack = try #require(RegularCTStack([slice(3)!, slice(2)!, slice(1)!]))
        #expect(stack.keys == ["1","2","3"])
        #expect(stack.first.spacing == SIMD2(0.7,1.3))
        let p = stack.first.origin + stack.first.x * 7 - stack.first.y * 13 + stack.normal * stack.step
        #expect(p == SIMD3(55,20,5))
    }

    @Test func rejectsGapsTiltPhasesInvalidAxesAndExcessMemory() {
        for last in [slice(2)!, slice(4)!, slice(3,offset: 1)!, slice(3,phase: "2")!, slice(3,columns: 65)!] {
            #expect(RegularCTStack([slice(1)!, slice(2)!, last]) == nil)
        }
        #expect(slice(1,orientation: [0,1,0,0,1,0]) == nil)
        #expect(RegularCTStack((0..<400).map { slice($0,columns: 2048)! }) == nil)
    }
}
