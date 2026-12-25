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

/// Scalar inputs in image tools never use grouping. Parsing a prefix of an
/// incomplete edit can change the selected voxels or the timescale.
public enum ImageValueInput {
    public static func decimal(_ text: String, locale: Locale = .current) -> Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = FloatingPointFormatStyle<Double>.number.grouping(.never).locale(locale)
        guard let number = input.wholeMatch(of: style)?.output, number.isFinite else { return nil }
        if number == 0 {
            let mantissa = input.prefix { $0 != "e" && $0 != "E" }
            guard !mantissa.contains(where: { ($0.wholeNumberValue ?? 0) > 0 }) else { return nil }
        }
        return number
    }

    /// The time interval field also accepts a decimal comma or point pasted
    /// from another locale. Reject mixed separators and incomplete numbers.
    public static func interval(_ text: String, locale: Locale = .current) -> Double? {
        if let number = decimal(text, locale: locale) { return number }
        return decimal(text.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
    }
}
