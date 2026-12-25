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

/// A date and a time of day written as DICOM DA and TM values, in the
/// Gregorian calendar of the default time zone, as the exports and reports
/// have always written them: the second that contains the instant, and, for
/// a time, a fraction of six digits.
public enum DICOMDateTimeText {

    private static let dayLayout = DICOMDateLayout("%Y%m%d")!, timeLayout = DICOMDateLayout("%H%M%S")!

    /// The default time zone, which the app may set apart from the system's.
    public static var defaultTimeZone: TimeZone { NSTimeZone.default }

    /// YYYYMMDD.
    public static func date(_ date: Date, timeZone: TimeZone = defaultTimeZone) -> String {
        let second = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        return dayLayout.text(of: second, in: timeZone)
    }

    /// HHMMSS.FFFFFF. With `fraction` the microseconds of the instant;
    /// without, zeros, as a time read back from its whole seconds has.
    public static func time(_ date: Date, fraction: Bool, timeZone: TimeZone = defaultTimeZone) -> String {
        let interval = date.timeIntervalSinceReferenceDate
        let second = Date(timeIntervalSinceReferenceDate: interval.rounded(.down))
        // llround((interval - floor(interval)) * 1e6) % 1000000.
        let microseconds = fraction
            ? Int64(((interval - interval.rounded(.down)) * 1e6).rounded(.toNearestOrAwayFromZero)) % 1_000_000 : 0
        return timeLayout.text(of: second, in: timeZone) + String(format: ".%06lld", microseconds)
    }

    /// The date a DA value starts with (YYYYMMDD, anything after it left), at
    /// the start of its day (`DICOMDateLayout`). A text of another shape goes
    /// to a formatter, as the reports have always read it: one it reads
    /// nothing of is no date, but an empty one gives its default date, January
    /// 1 of the current year.
    public static func parseDate(_ text: String, timeZone: TimeZone = defaultTimeZone) -> Date? {
        switch dayLayout.read(text, in: timeZone) {
        case .date(let day): return day
        case .invalid: return nil
        case .otherShape: break
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.calendar = calendar
        reader.timeZone = timeZone
        reader.dateFormat = "yyyyMMdd"
        reader.isLenient = false
        reader.defaultDate = calendar.date(from: DateComponents(year: calendar.component(.year, from: Date()),
                                                                month: 1, day: 1))
        var value: AnyObject?
        var range = NSRange(location: 0, length: (text as NSString).length)
        do {
            try reader.getObjectValue(&value, for: text, range: &range)
        } catch {
            return nil
        }
        return range.location == 0 && (range.length > 0 || text.isEmpty) ? value as? Date : nil
    }
}
