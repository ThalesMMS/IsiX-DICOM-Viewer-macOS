//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Window level and width as text, for the fields the user reads and types.
///
/// The values are floats everywhere else: `DCMPix` reads `WindowCenter` and
/// `WindowWidth` with `floatValue`, the presets are stored as `NSNumber`
/// floats, and the annotation already prints four decimals for a narrow window.
/// The two sheets in between did not: Add Current WL/WW showed the current
/// window with `%0.f` and read it back with `intValue`, so an image windowed at
/// WL 0.5 / WW 1 offered "0" and "1", stored 0 and 1, and applied 0 and 1 to the
/// view - the fractional window was gone from the screen as a side effect of
/// looking at it. Set WL/WW manually printed `%.3f`, which keeps the value but
/// writes "400.000" for an ordinary CT window.
///
/// So: as many decimals as the value actually needs, and none when it needs
/// none.
@objc(HorosWindowLevelText)
public final class WindowLevelText: NSObject {
    /// The most decimals a field will show. Matches the annotation's `%0.4f`.
    static let maximumDecimals = 4

    /// `value` as text: an integer when it is one, otherwise the shortest
    /// decimal form that still says what it is.
    @objc(stringForValue:)
    public static func string(for value: Double) -> String {
        guard value.isFinite else { return "0" }
        for decimals in 0...maximumDecimals {
            let text = String(format: "%.\(decimals)f", value)
            if let parsed = Double(text), abs(parsed - value) < tolerance(for: value) {
                return text
            }
        }
        return String(format: "%.\(maximumDecimals)f", value)
    }

    /// Half of the last digit the field would print, so a value is written with
    /// fewer decimals only when nothing is lost at this magnitude.
    static func tolerance(for value: Double) -> Double {
        return max(abs(value), 1) * 1e-7
    }

    /// The number in `text`, or `fallback` when there is no number in it. A
    /// sheet that must know whether there is one gives `.nan` as the fallback.
    ///
    /// The digits of every script are read, as `-floatValue` read them: an
    /// Arabic or a Hindi keyboard types its own, a Japanese one the full-width
    /// forms.
    ///
    /// A decimal comma is accepted: the fields are written with a period, and a
    /// user in a comma-decimal locale typing one back would otherwise have had
    /// `-floatValue` read everything before it and drop the rest.
    @objc(valueFromString:fallback:)
    public static func value(from text: String, fallback: Double) -> Double {
        var trimmed = asciiNumber(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("."), trimmed.contains(",") {
            trimmed = trimmed.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(trimmed), value.isFinite else { return fallback }
        return value
    }

    /// `text` with its decimal digits, signs and decimal separators in the
    /// ASCII forms `Double` reads, without the marks that set the direction of
    /// a sign in right-to-left text.
    private static func asciiNumber(_ text: String) -> String {
        var ascii = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\u{61C}", "\u{200E}", "\u{200F}": continue
            case "\u{2212}", "\u{FF0D}": ascii.append("-")
            case "\u{FF0B}": ascii.append("+")
            case "\u{66B}", "\u{FF0E}": ascii.append(".")
            case "\u{FF0C}": ascii.append(",")
            default:
                if scalar.properties.numericType == .decimal, let digit = scalar.properties.numericValue {
                    ascii.append(contentsOf: String(Int(digit)).unicodeScalars)
                } else {
                    ascii.append(scalar)
                }
            }
        }
        return String(ascii)
    }

    /// A window width, which may be fractional but may not be zero.
    ///
    /// The callers guarded this with `if (width == 0) width = 1`, which was
    /// reached for every width under 1 once `intValue` had truncated it.
    @objc(widthFromString:fallback:)
    public static func width(from text: String, fallback: Double) -> Double {
        let value = self.value(from: text, fallback: fallback)
        return value == 0 ? 1 : value
    }
}
