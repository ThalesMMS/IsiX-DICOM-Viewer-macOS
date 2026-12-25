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

/// How finely the 16-bit CLUT editor places the points of its curves over the
/// values of a series.
///
/// Two neighbours of a curve never meet: the curve is divided by its width
/// when it is windowed, and a point dragged past its neighbour would turn the
/// curve back. How far apart they stay follows the range of the series, for a
/// PET in SUV or an ADC map spans a few units, or one, where a CT spans 4,000.
public struct CLUTEditorScale: Sendable, Equatable {
    /// The least distance between two neighbouring points of a curve: 10 in a
    /// series that spans 4,000 or more, a 400th of the range in a smaller one.
    public let pointSpacing: Double

    /// The scale of a series whose values go from `minimum` to `maximum`.
    public init(minimum: Double, maximum: Double) {
        let range = maximum - minimum
        pointSpacing = range > 0 ? min(10, range / 400) : 10
    }

    /// Where a point given `value` goes between its neighbours: as given, or
    /// `pointSpacing` away from the one it would come too close to or pass.
    /// Without room for both distances, the one to the next point is kept.
    public func value(_ value: Double, after previous: Double?, before next: Double?) -> Double {
        var value = value
        if let previous { value = max(value, previous + pointSpacing) }
        if let next { value = min(value, next - pointSpacing) }
        return value
    }

    /// The values of a curve's points, in ascending order, once the curve spans
    /// the window of `level` and `width`: all keep their proportions between the
    /// first and the last, but for those that would come closer than
    /// `pointSpacing`. A window too narrow for them all is the narrowest that
    /// holds them, at the same level.
    public func windowed(_ values: [Double], level: Double, width: Double) -> [Double] {
        guard values.count > 1, let first = values.first, let last = values.last else { return values.map { _ in level } }
        let steps = Double(values.count - 1), width = max(width, steps * pointSpacing), start = level - width / 2
        var windowed = values.enumerated().map { index, value in
            start + width * (last > first ? (value - first) / (last - first) : Double(index) / steps)
        }
        windowed[values.count - 1] = level + width / 2
        for i in windowed.indices.dropFirst().dropLast() { windowed[i] = max(windowed[i], windowed[i - 1] + pointSpacing) }
        for i in windowed.indices.dropFirst().dropLast().reversed() { windowed[i] = min(windowed[i], windowed[i + 1] - pointSpacing) }
        return windowed
    }

    /// Whether two values are those of one point: closer than any two points
    /// of a curve, and no closer than single precision tells a windowed point
    /// from itself.
    public func isSameValue(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) < pointSpacing / 10
    }

    /// The format of a label with a whole value (`.0f`), with four decimals
    /// instead when the editor shows a range of less than 50, as the 3D window
    /// writes a window width of less than 50.
    public static func labelFormat(_ format: String, range: Double) -> String {
        range < 50 ? format.replacingOccurrences(of: ".0f", with: ".4f") : format
    }

    /// The label beside the cursor: the value under it, cut to a whole one
    /// except where `labelFormat` gives the points' labels decimals.
    public static func cursorLabel(at value: Double, range: Double) -> String {
        range < 50 ? String(format: "x: %.4f", value) : "x: \(Int(exactly: value.rounded(.towardZero)) ?? 0)"
    }
}
