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

/// What the text of a number, a date or a time has to be in a DICOM file.
///
/// They are written as text, and a person types them as in their country: 72,5
/// or 31/12/1985. Written so, the number is read up to its comma and the date
/// not at all, by this application and by others.
public enum EditedValueFormat: Equatable, Sendable, CaseIterable {
    /// DS: a decimal number, of up to 16 characters.
    case decimal
    /// IS: an integer of 32 bits, of up to 12 characters.
    case integer
    /// DA: YYYYMMDD.
    case date
    /// TM: HHMMSS.FFFFFF, or its beginning.
    case time
    /// DT: YYYYMMDDHHMMSS.FFFFFF, or its beginning from the year on, and the
    /// offset from UTC, which can be left out.
    case dateTime

    /// Nil for a value representation of any other text, or of none.
    public init?(valueRepresentation: String?) {
        switch valueRepresentation {
        case "DS": self = .decimal
        case "IS": self = .integer
        case "DA": self = .date
        case "TM": self = .time
        case "DT": self = .dateTime
        default: return nil
        }
    }

    /// Whether `text` can be written: nothing, or one or more values with a
    /// backslash between them, each empty or of the format.
    public func accepts(_ text: String) -> Bool {
        text.components(separatedBy: "\\").allSatisfy { $0.isEmpty || acceptsValue($0) }
    }

    /// `text` with points for its commas, when that is what it lacks: to be
    /// suggested, as the comma may have been meant to group thousands.
    public func withPoints(_ text: String) -> String? {
        guard text.contains(",") else { return nil }
        let other = text.replacingOccurrences(of: ",", with: ".")
        return accepts(other) ? other : nil
    }

    private func acceptsValue(_ value: String) -> Bool {
        switch self {
        case .decimal:
            // Spaces around a number are padding, and count in its length.
            return value.utf8.count <= 16
                && value.trimmingCharacters(in: Self.space).wholeMatch(of: #/[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([Ee][+-]?[0-9]+)?/#) != nil
        case .integer:
            let number = value.trimmingCharacters(in: Self.space)
            return value.utf8.count <= 12 && number.wholeMatch(of: #/[+-]?[0-9]+/#) != nil && Int32(number) != nil
        case .date:
            return value.wholeMatch(of: #/[0-9]{8}/#) != nil && Self.isDay(value)
        case .time:
            return Self.isTime(Self.withoutPadding(value))
        case .dateTime:
            let value = Self.withoutPadding(value)
            guard let match = value.wholeMatch(of: #/([0-9]{4,8})([0-9.]*)([+-][0-9]{4})?/#) else { return false }
            let day = String(match.1), time = String(match.2)
            guard day.count.isMultiple(of: 2), Self.isDay(day), time.isEmpty || (day.count == 8 && Self.isTime(time)) else { return false }
            // Hours and minutes, from 12 hours behind UTC to 14 ahead.
            guard let offset = match.3.flatMap({ Int($0) }) else { return true }
            return (-1200 ... 1400).contains(offset) && abs(offset) % 100 < 60
        }
    }

    private static let space = CharacterSet(charactersIn: " ")

    private static func withoutPadding(_ value: String) -> String {
        String(value.reversed().drop { $0 == " " }.reversed())
    }

    /// The digits of a year, of a year and a month, or of a day there is.
    private static func isDay(_ digits: String) -> Bool {
        let number = Array(digits.utf8).map { Int($0) - 48 }
        let year = number.prefix(4).reduce(0) { $0 * 10 + $1 }
        guard year > 0 else { return false }
        guard number.count >= 6 else { return true }
        let month = number[4] * 10 + number[5]
        guard (1 ... 12).contains(month) else { return false }
        guard number.count >= 8 else { return true }
        let isLeap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let days = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        return (1 ... days).contains(number[6] * 10 + number[7])
    }

    /// Hours, with minutes, with seconds (60 is a leap one) and with a fraction.
    private static func isTime(_ text: String) -> Bool {
        text.wholeMatch(of: #/([01][0-9]|2[0-3])([0-5][0-9](([0-5][0-9]|60)(\.[0-9]{1,6})?)?)?/#) != nil
    }
}
