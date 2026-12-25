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

/// The median of a ROI's pixels is selected, not sorted out: it is the one
/// sorting gives, whatever the values and their order.
@Suite struct ROIMedianTests {
    private func median(_ values: [Float]) -> Double {
        values.withUnsafeBufferPointer { ROIPixelStatistics.median(of: ROIPixelSamples(values: $0.baseAddress, count: $0.count)) }
    }

    private func sorted(_ values: [Float]) -> Double {
        let finite = values.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return .nan }
        let middle = finite.count / 2
        return finite.count % 2 == 1 ? Double(finite[middle]) : (Double(finite[middle - 1]) + Double(finite[middle])) / 2
    }

    @Test func randomValues() {
        var random = SystemRandomNumberGenerator()
        for count in Array(1...64) + [999, 1000, 20_001, 20_000] {
            for levels in [Int32(1), 2, 5, 4096, .max] {
                var values = (0..<count).map { _ in Float(Int32.random(in: -levels...levels, using: &random)) / 4 }
                #expect(median(values) == sorted(values), "\(count) values of \(levels) levels: \(values.prefix(64))")
                for index in stride(from: 0, to: count, by: 7) { values[index] = [.nan, .infinity, -.infinity][index % 3] }
                #expect(median(values) == sorted(values) || count == 1, "\(count) values of \(levels) levels, some not finite")
            }
        }
    }

    /// The orders images have and the ones that split badly.
    @Test func orderedValues() {
        for count in [1, 2, 3, 4, 4096, 4097] {
            let ramp = (0..<count).map(Float.init)
            let orders: [[Float]] = [ramp, ramp.reversed(), ramp.map { min($0, Float(count) - $0) }, ramp.map { max($0, Float(count) - $0) },
                                     ramp.map { $0.truncatingRemainder(dividingBy: 16) }, Array(repeating: 7, count: count),
                                     ramp.map { Int($0) % 2 == 0 ? $0 : Float(count) - $0 }]
            for (index, values) in orders.enumerated() { #expect(median(values) == sorted(values), "order \(index) of \(count)") }
        }
    }

    @Test func oneOrNoValue() {
        #expect(median([42]) == 42)
        #expect(median([]).isNaN && median([.nan, .infinity]).isNaN)
        #expect(ROIPixelStatistics.median(of: ROIPixelSamples(values: nil, count: 3)).isNaN)
    }
}
