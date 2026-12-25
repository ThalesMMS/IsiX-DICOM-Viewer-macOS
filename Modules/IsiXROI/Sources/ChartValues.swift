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

/// How the histogram and the profile of a ROI write the values they span: in
/// the user's language, with no decimals for whole values, as HU, and for the
/// others with those that give the span about three significant digits, so
/// that an SUV and an ADC in mm²/s are both told apart.
public struct ChartValueFormat: Equatable, Sendable {
    public let decimals: Int

    /// For values between `lower` and `upper`, all of them whole or not.
    public init(from lower: Float, to upper: Float, whole: Bool) {
        let largest = Double(max(abs(lower), abs(upper)))
        guard !whole, largest.isFinite, largest > 0 else { decimals = 0; return }
        func magnitude(_ value: Double) -> Int { Int(log10(value).rounded(.down)) }
        // Six digits of the largest are those a Float surely has: of values
        // that are all equal, or nearly so, they are all shown.
        let known = max(0, 5 - magnitude(largest)), span = Double(upper) - Double(lower)
        decimals = span > 0 ? min(known, max(0, 2 - magnitude(span))) : known
    }

    /// For `values`; a NaN is a pixel without a value.
    public init(of values: [Float]) {
        var lower = Float.infinity, upper = -Float.infinity, whole = true
        for value in values where !value.isNaN {
            lower = min(lower, value)
            upper = max(upper, value)
            whole = whole && value.rounded() == value
        }
        self.init(from: lower, to: upper, whole: whole)
    }

    public func text(_ value: Float, locale: Locale = .current) -> String {
        var value = Double(value)
        // Not "-0" for what rounds to zero.
        if abs(value) * pow(10, Double(decimals)) < 0.5 { value = 0 }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...decimals)).locale(locale))
    }
}

/// The intervals of equal width a histogram counts values in.
public struct HistogramBins: Equatable, Sendable {
    public let lower: Float
    public let upper: Float
    public let count: Int
    /// The limits are told as whole numbers, as those of HU.
    public let isWhole: Bool

    /// Between two values.
    public init(from lower: Float, to upper: Float, count: Int) {
        (self.lower, self.upper, self.count, isWhole) = (lower, upper, count, false)
    }

    /// Over the range of the pixels of an image, given as its window level and
    /// width, for `values`, those of the ROI. From one unit an interval on, as
    /// in CT, the limits are whole numbers; a narrower range is taken as it is:
    /// cut to whole numbers, 0 to 4.8 would end in 4, and 0 to 0.003 in 0.
    public init(level: Float, width: Float, values: [Float], count: Int) {
        if width >= Float(count) {
            let middle = Double(level).rounded(.towardZero), half = (Double(width).rounded(.towardZero) / 2).rounded(.towardZero)
            (lower, upper, isWhole) = (Float(middle - half), Float(middle + half), true)
        } else {
            let limits = (level - width / 2, level + width / 2)
            (lower, upper) = limits
            isWhole = limits.0.rounded() == limits.0 && limits.1.rounded() == limits.1 && values.allSatisfy { $0.rounded() == $0 }
        }
        self.count = count
    }

    /// The interval of `value`: the first or the last for one out of the
    /// range, and the first for every value when the range is empty.
    public func index(of value: Float) -> Int {
        guard upper > lower else { return 0 }
        let place = ((value - lower) * Float(count)) / (upper - lower)
        guard place > 0 else { return 0 }    // NaN too.
        return place < Float(count) ? Int(place) : count - 1
    }

    /// How many of `values` each interval has.
    public func counts(of values: [Float]) -> [Int] {
        var counts = [Int](repeating: 0, count: count)
        for value in values { counts[index(of: value)] += 1 }
        return counts
    }
}
