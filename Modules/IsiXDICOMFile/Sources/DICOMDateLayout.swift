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

/// A `%` format of fixed fields, as those of the DA, TM and DT values: digits
/// of a known width (`%Y %m %d %H %M %S`), an offset (`%z`) and separators.
/// Its values are read and written with a `Calendar` alone, a thousandth of
/// what a `DateFormatter` made for each value costs.
///
/// A formatter that is not lenient also refuses a time the clock skipped: a
/// date is read as midnight, and where daylight saving time began at midnight
/// that day has none, so a birth date of that day was lost. Here a skipped
/// time is the instant the clock went on to: the day begins at 01:00, and
/// 02:30 of a day that skips from 02:00 to 03:00 is 03:30. A time the clock
/// showed twice is the second one, as the formatter reads it.
public struct DICOMDateLayout: Sendable {

    public enum Reading: Equatable, Sendable {
        case date(Date)
        /// Digits where the format has them, and no such day or time.
        case invalid
        /// Not the digits and separators of the format.
        case otherShape
    }

    private enum Part: Equatable {
        case year, month, day, hour, minute, second, offset
        case separator(UInt8)

        /// How many digits it has; nil for what is not a number.
        var width: Int? {
            switch self {
            case .year: 4
            case .month, .day, .hour, .minute, .second: 2
            case .offset, .separator: nil
            }
        }
    }

    private let parts: [Part]

    /// Nil for a format with anything else, which takes a formatter.
    public init?(_ format: String) {
        var parts: [Part] = []
        var bytes = format.utf8.makeIterator()
        while let byte = bytes.next() {
            guard byte == UInt8(ascii: "%") else {
                guard byte < 0x80, !Self.isDigit(byte) else { return nil }
                parts.append(.separator(byte))
                continue
            }
            switch bytes.next() {
            case UInt8(ascii: "Y"): parts.append(.year)
            case UInt8(ascii: "m"): parts.append(.month)
            case UInt8(ascii: "d"): parts.append(.day)
            case UInt8(ascii: "H"): parts.append(.hour)
            case UInt8(ascii: "M"): parts.append(.minute)
            case UInt8(ascii: "S"): parts.append(.second)
            case UInt8(ascii: "z"): parts.append(.offset)
            default: return nil
            }
        }
        guard !parts.isEmpty else { return nil }
        self.parts = parts
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    // MARK: Reading

    /// The instant `text` starts with; what follows the format is left. The
    /// day a time alone is on is January 1 of the current year, and a date
    /// alone is the start of its day. An offset is read in place of `zone`.
    public func read(_ text: String, in zone: TimeZone) -> Reading {
        let bytes = Array(text.utf8)
        var fields = DateComponents(month: 1, day: 1, hour: 0, minute: 0, second: 0)
        var zone = zone
        var seen: [Part] = []
        var at = 0
        for (index, part) in parts.enumerated() {
            if case .separator(let byte) = part {
                guard at < bytes.count, bytes[at] == byte else { return .otherShape }
                at += 1
                continue
            }
            guard !seen.contains(part) else { return .otherShape }
            seen.append(part)
            guard let width = part.width else {
                // An offset ends the text: "+0530".
                guard at + 5 == bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-"),
                      let hours = Self.number(bytes[(at + 1) ..< (at + 3)]), let minutes = Self.number(bytes[(at + 3) ..< (at + 5)]),
                      minutes < 60, let stated = TimeZone(secondsFromGMT: (bytes[at] == UInt8(ascii: "-") ? -1 : 1) * (hours * 3600 + minutes * 60))
                else { return .otherShape }
                zone = stated
                at += 5
                continue
            }
            guard at + width <= bytes.count, let number = Self.number(bytes[at ..< (at + width)]) else { return .otherShape }
            at += width
            // A number beside no other takes all the digits there are.
            let alone = (index == 0 || parts[index - 1].width == nil) && (index + 1 == parts.count || parts[index + 1].width == nil)
            if alone, at < bytes.count, Self.isDigit(bytes[at]) { return .otherShape }
            switch part {
            case .year: fields.year = number
            case .month: fields.month = number
            case .day: fields.day = number
            case .hour: fields.hour = number
            case .minute: fields.minute = number
            default: fields.second = number
            }
        }
        guard (fields.hour ?? 0) < 24, (fields.minute ?? 0) < 60, (fields.second ?? 0) < 60 else { return .invalid }
        let calendar = Self.calendar(in: zone)
        if fields.year == nil { fields.year = calendar.component(.year, from: Date()) }
        guard let instant = calendar.date(from: fields) else { return .invalid }
        // The calendar carries what is over into the next month or year.
        let day = calendar.dateComponents([.era, .year, .month, .day], from: instant)
        guard day.era == 1, day.year == fields.year, day.month == fields.month, day.day == fields.day else { return .invalid }
        return .date(Self.last(instant, in: zone))
    }

    private static func number(_ digits: ArraySlice<UInt8>) -> Int? {
        digits.allSatisfy(isDigit) ? digits.reduce(0) { $0 * 10 + Int($1 - 0x30) } : nil
    }

    /// The instant at which the clock of `zone` shows for the last time what
    /// it shows at `instant`: another one when it went back in between.
    private static func last(_ instant: Date, in zone: TimeZone) -> Date {
        let offset = zone.secondsFromGMT(for: instant)
        let later = zone.secondsFromGMT(for: instant.addingTimeInterval(3 * 3600))
        guard later < offset else { return instant }
        let again = instant.addingTimeInterval(TimeInterval(offset - later))
        return zone.secondsFromGMT(for: again) == later ? again : instant
    }

    // MARK: Writing

    /// `date` in `zone`, in the second that contains it.
    public func text(of date: Date, in zone: TimeZone) -> String {
        let fields = Self.calendar(in: zone).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var text: [UInt8] = []
        func append(_ number: Int?, _ width: Int) {
            let digits = Array(String(number ?? 0).utf8)
            text += repeatElement(UInt8(ascii: "0"), count: max(0, width - digits.count)) + digits
        }
        for part in parts {
            switch part {
            case .year: append(fields.year, 4)
            case .month: append(fields.month, 2)
            case .day: append(fields.day, 2)
            case .hour: append(fields.hour, 2)
            case .minute: append(fields.minute, 2)
            case .second: append(fields.second, 2)
            case .offset:
                let minutes = zone.secondsFromGMT(for: date) / 60
                text.append(UInt8(ascii: minutes < 0 ? "-" : "+"))
                append(abs(minutes) / 60, 2)
                append(abs(minutes) % 60, 2)
            case .separator(let byte): text.append(byte)
            }
        }
        return String(decoding: text, as: UTF8.self)
    }
}
