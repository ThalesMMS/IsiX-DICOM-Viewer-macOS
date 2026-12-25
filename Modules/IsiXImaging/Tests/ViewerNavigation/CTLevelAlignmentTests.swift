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
import IsiXImaging

struct CTLevelAlignmentTests {
    func stack(_ levels: [Int], shift: Float = 0, reversed: Bool = false, contrast: Float = 0) -> [CTLevelAlignment.Slice] {
        levels.map { z in
            var pixels = [Float](repeating: -1000, count: 1024)
            for i in 0..<(300 + z*2) { pixels[i] = 20 + contrast }
            for i in 0..<(60 + max(0,75-abs(z-36)*5)) { pixels[i] = -100 }
            for i in 0..<(25 + max(0,100-abs(z-72)*7)) { pixels[230+i] = 550 + contrast }
            return .init(center: [12,32,Float(z)+shift], normal: [0,0,reversed ? -1 : 1], hu: pixels)
        }
    }

    @Test func mapsInBothDirections() throws {
        let a = stack(Array(stride(from: 0, through: 120, by: 2)))
        let b = stack(Array(stride(from: 108, through: 12, by: -3)), shift: 65, reversed: true, contrast: 65)
        let estimate = CTLevelAlignment.estimate(a,b)
        let alignment = try #require(estimate)
        #expect(abs(alignment.offsetMM-65) <= 1)
        #expect(alignment.forward.first! == nil && alignment.forward.last! == nil)
        for (i, slice) in alignment.reverse.enumerated() {
            let j = try #require(slice)
            #expect(abs(108-i*3-j*2) <= 1)
        }
        for z in stride(from: 12, through: 108, by: 2) {
            let i = try #require(alignment.forward[z/2])
            #expect(abs(z-(108-i*3)) <= 1)
        }
    }

    @Test func refusesInsufficientEvidence() {
        let a = stack(Array(0...90))
        let b = stack(Array(95...196))
        let uniform = a.map { CTLevelAlignment.Slice(center: $0.center, normal: $0.normal, hu: [Float](repeating: 150, count: 480)) }
        let periodic = a.enumerated().map { i, s in CTLevelAlignment.Slice(center: s.center, normal: s.normal, hu: a[30+i%12].hu) }
        #expect(CTLevelAlignment.estimate(a,b) == nil)
        #expect(CTLevelAlignment.estimate(a,uniform) == nil)
        #expect(CTLevelAlignment.estimate(periodic,periodic) == nil)
        #expect(CTLevelAlignment.estimate(a,a+[a[10]]) == nil)
        #expect(CTLevelAlignment.estimate(a,Array(a.prefix(9))) == nil)
    }
}
