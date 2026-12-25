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

/// How many decimals the values measured in an image are written with, in the
/// label of a ROI, its description, the value under the mouse and the CSV
/// export.
///
/// Each of them has a usual number of decimals, two or three, that suits CT,
/// MR and PET. A map of small values, as an ADC in mm²/s around 0.001, would
/// be rounded to one or two digits with it, and two tissues would read the
/// same. The decimals follow the scale of what is measured, not each value: a
/// mean of 0.02 HU in water keeps the usual ones, because the pixels around it
/// are of several HU.
public enum MeasuredValueFormat {
    /// From this magnitude on, the usual decimals serve.
    static let smallestUsual = 0.1

    /// The decimals for values between `minimum` and `maximum`: those that
    /// give the largest magnitude of the two four significant digits, when it
    /// is under 0.1, or nil when the usual ones serve.
    public static func decimals(minimum: Double, maximum: Double) -> Int? {
        let largest = max(abs(minimum), abs(maximum))
        guard largest.isFinite, largest > 0, largest < smallestUsual else { return nil }
        return 3 - Int(log10(largest).rounded(.down))
    }

    /// `usual`, a localized format, with `decimals` in its conversions of a
    /// floating point value; as it is when they are nil. A translation may
    /// give the positions of the values: "%1$.3f" as well as "%0.3f".
    public static func format(_ usual: String, decimals: Int?) -> String {
        guard let decimals else { return usual }
        return usual.replacingOccurrences(of: "\\.[0-9]+f", with: ".\(decimals)f", options: .regularExpression)
    }
}
