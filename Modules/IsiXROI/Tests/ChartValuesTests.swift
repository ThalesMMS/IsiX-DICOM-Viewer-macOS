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
import IsiXROI

@Suite struct ChartValuesTests {
    private let english = Locale(identifier: "en_US"), brazilian = Locale(identifier: "pt_BR")

    /// The least and the greatest of `values`, and the difference, as the profile of a line shows them.
    private func shown(_ values: [Float], _ locale: Locale) -> [String] {
        let format = ChartValueFormat(of: values), least = values.min()!, greatest = values.max()!
        return [least, greatest, greatest - least].map { format.text($0, locale: locale) }
    }

    @Test func aProfileIsWrittenWithTheDecimalsOfItsSpan() {
        #expect(shown([-52, 0, 131], english) == ["-52", "131", "183"])
        #expect(shown([-1024, 3071], english) == ["-1024", "3071", "4095"])
        #expect(shown([0.4, 1.25, 3.7], english) == ["0.4", "3.7", "3.3"])
        #expect(shown([0.4, 1.25, 3.7], brazilian) == ["0,4", "3,7", "3,3"])
        #expect(shown([0.0008, 0.0011, 0.0015], english) == ["0.0008", "0.0015", "0.0007"])
        #expect(ChartValueFormat(of: [0.0008, 0.0011, 0.0015]).text(0.0011, locale: brazilian) == "0,0011")
        #expect(ChartValueFormat(of: [0.4, 3.7]).text(1.23456, locale: english) == "1.23")
        #expect(ChartValueFormat(of: [-1, 1.5]).text(-0.0001, locale: english) == "0")
    }

    @Test func aFlatOrEmptyProfileHasAText() {
        #expect(shown([37, 37], english) == ["37", "37", "0"])
        #expect(shown([0.4, 0.4], english) == ["0.4", "0.4", "0"])
        #expect(shown([0.0012, 0.0012], english) == ["0.0012", "0.0012", "0"])
        #expect(shown([1234.5, 1234.5], english) == ["1234.5", "1234.5", "0"])
        #expect(shown([0, 0], english) == ["0", "0", "0"])
        #expect(ChartValueFormat(of: []).text(0, locale: english) == "0")
        #expect(ChartValueFormat(of: [.nan, 0.4, 3.7]) == ChartValueFormat(of: [0.4, 3.7]))
    }

    /// 1000 values from `lower` to `upper`, the range of the image too.
    private func evenly(_ lower: Float, _ upper: Float) -> (values: [Float], bins: HistogramBins) {
        let values = (0..<1000).map { lower + (upper - lower) * Float($0) / 999 }
        return (values, HistogramBins(level: (lower + upper) / 2, width: upper - lower, values: values, count: 512))
    }

    @Test(arguments: [(Float(0), Float(4.8)), (0, 0.003)])
    func smallValuesSpreadOverTheirRange(_ lower: Float, _ upper: Float) {
        let (values, bins) = evenly(lower, upper)
        #expect(bins.lower == lower && bins.upper == upper && !bins.isWhole)
        let counts = bins.counts(of: values)
        #expect(counts.reduce(0, +) == 1000 && counts.max()! <= 3 && counts.last! <= 3 && !counts.contains(0))
    }

    /// The arithmetic in whole numbers the histogram had, whose counts HU keep.
    @Test(arguments: [(Float(-1000), Float(1000)), (-1024, 1367), (-3, 32767)])
    func hounsfieldUnitsKeepTheirCounts(_ lower: Float, _ upper: Float) {
        let values = evenly(lower, upper).values.map { $0.rounded() }
        let level = (lower + upper) / 2, width = upper - lower
        let bins = HistogramBins(level: level, width: width, values: values, count: 512)
        let former = (Float(Int(level) - Int(width) / 2), Float(Int(level) + Int(width) / 2))
        #expect(bins.isWhole && bins.lower == former.0 && bins.upper == former.1)
        var counts = [Int](repeating: 0, count: 512)
        for value in values { counts[min(511, max(0, Int(((value - former.0) * 512) / (former.1 - former.0))))] += 1 }
        #expect(bins.counts(of: values) == counts)
    }

    @Test func aNarrowRangeOfWholeValuesIsNotCut() {
        let labels = HistogramBins(level: 1.5, width: 3, values: [0, 1, 2, 3], count: 512)
        #expect(labels.isWhole && labels.lower == 0 && labels.upper == 3)
        #expect(Set([0, 1, 2, 3].map(labels.index)).count == 4)
    }

    @Test(arguments: [Float(0), 37, 0.0012])
    func aConstantImageIsOneBar(_ value: Float) {
        for bins in [HistogramBins(level: value, width: 0, values: [value], count: 512), HistogramBins(from: value, to: value, count: 512)] {
            #expect(bins.counts(of: [value, value, value]) == [3] + [Int](repeating: 0, count: 511))
        }
    }
}
