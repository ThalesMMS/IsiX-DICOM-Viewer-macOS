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
import IsiXDICOMFile

extension DCMAttribute {
    /// The values as a report reads them, all of them, separated by commas:
    /// dates in the user's short style, as the report's own fields, times to
    /// the second, numbers in full. Nil for what is no text, binary data and
    /// tags, and for an attribute without values.
    @objc public func reportText() -> String? { reportText(locale: .current) }

    func reportText(locale: Locale) -> String? {
        guard let vr, vr != "AT", let values else { return nil }
        let texts = values.compactMap { value -> String? in
            switch value {
            case let text as String: text
            case let date as DICOMCalendarDate: Self.reportText(date, vr: vr, locale: locale)
            case let number as NSNumber: number.stringValue
            default: nil
            }
        }
        guard !texts.isEmpty else { return nil }
        // The backslash is a character of these, not a separator, but the
        // reader parts them at it all the same.
        return texts.joined(separator: ["LT", "ST", "UT"].contains(vr) ? "\\" : ", ")
    }

    private static func reportText(_ date: DICOMCalendarDate, vr: String, locale: Locale) -> String {
        if date.isQuery() { return date.description }
        let time = date.description(withCalendarFormat: "%H:%M:%S")
        if vr == "TM" { return time }
        // A month or a year alone is not given a day.
        let precision = date.calendarFormat()
        guard precision.contains("%d") else { return date.description(withCalendarFormat: precision.contains("%m") ? "%Y-%m" : "%Y") }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        // The day and the hour are those the file has, in the zone it states.
        formatter.timeZone = date.timeZone()
        let day = formatter.string(from: date as Date)
        return vr == "DT" && precision.contains("%H") ? day + " " + time : day
    }
}
