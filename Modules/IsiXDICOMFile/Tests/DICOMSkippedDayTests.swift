//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import XCTest
import IsiXDICOMFile

/// DA, TM and DT values of the days and hours the clock skipped or showed
/// twice, by every reader of the module, and what they still refuse.
///
/// XCTest: `date(with:calendarFormat:)` and `dicomDate` read in the default
/// time zone, which these tests set, and XCTest runs apart from the suites of
/// Swift Testing, that share it with each other.
final class DICOMSkippedDayTests: XCTestCase {
    private let zone = NSTimeZone.default

    override func tearDown() {
        NSTimeZone.default = zone
        super.tearDown()
    }

    private func local(_ identifier: String) throws -> TimeZone {
        let zone = try XCTUnwrap(TimeZone(identifier: identifier))
        NSTimeZone.default = zone
        return zone
    }

    /// What the clock of the default time zone shows, by Foundation's own calendar.
    private func clock(_ date: Date?) -> [Int]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NSTimeZone.default
        return date.map {
            let fields = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0)
            return [fields.year!, fields.month!, fields.day!, fields.hour!, fields.minute!, fields.second!]
        }
    }

    func testADayWithoutMidnightIsReadByEveryReader() throws {
        for (identifier, day, expected) in [("America/Sao_Paulo", "19851102", [1985, 11, 2, 1, 0, 0]), ("Europe/Rome", "19790527", [1979, 5, 27, 1, 0, 0])] {
            let zone = try local(identifier)
            XCTAssertEqual(clock(DICOMCalendarDate.date(with: day, calendarFormat: "%Y%m%d") as Date?), expected)
            XCTAssertEqual(clock(DICOMCalendarDate.dicomDate(day) as Date?), expected)
            XCTAssertEqual(DICOMCalendarDate.dicomDate(day)?.dateString(), day)
            XCTAssertEqual(clock(DICOMDateTimeText.parseDate(day, timeZone: zone)), expected)
            XCTAssertEqual(clock(DICOMCalendarDate.dicomDate(day, time: "003000") as Date?), Array(expected[0..<3]) + [1, 30, 0])
            XCTAssertEqual(clock(DICOMCalendarDate.dicomDate(day, time: "093000") as Date?), Array(expected[0..<3]) + [9, 30, 0])
        }
    }

    /// A query for a day takes it whole and nothing of the next one, whose
    /// dates of birth are at its midnight.
    func testTheDayAfterOneWithoutMidnightBeginsAtItsOwn() throws {
        for (identifier, day) in [("America/Sao_Paulo", "19851102"), ("Europe/Rome", "19790527"), ("America/New_York", "20241231")] {
            _ = try local(identifier)
            let value = try XCTUnwrap(DICOMCalendarDate.dicomDate(day))
            XCTAssertEqual(value.startOfDay(), value as Date, day)
            let next = try XCTUnwrap(clock(value.startOfDay(after: 1)))
            XCTAssertEqual(Array(next[3...]), [0, 0, 0], day)
            XCTAssertEqual(value.startOfDay(after: 1), DICOMCalendarDate.dicomDate(String(format: "%04d%02d%02d", next[0], next[1], next[2])) as Date?, day)
            XCTAssertNotEqual(next[2], value.dayOfMonth(), day)
        }
    }

    func testAnHourTheClockSkippedIsTheHourItWentOnTo() throws {
        _ = try local("America/New_York")
        XCTAssertEqual(clock(DICOMCalendarDate.dicomDateTime("20240310023000") as Date?), [2024, 3, 10, 3, 30, 0])
        XCTAssertEqual(clock(DICOMCalendarDate.dicomDate("20240310", time: "0230") as Date?), [2024, 3, 10, 3, 30, 0])
    }

    /// As the formatter read it, and as the databases have it: the second time.
    func testAnHourTheClockShowedTwiceIsTheSecond() throws {
        for (identifier, text) in [("America/New_York", "20241103013000"), ("America/Havana", "20231105000000"), ("Australia/Lord_Howe", "20260405013000")] {
            let zone = try local(identifier)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = "yyyyMMddHHmmss"
            let read = try XCTUnwrap(DICOMCalendarDate.dicomDateTime(text) as Date?)
            XCTAssertEqual(read, formatter.date(from: text), identifier)
        }
    }

    func testWhatIsNotADayOrATimeIsStillRefused() throws {
        let zone = try local("America/Sao_Paulo")
        for text in ["20240230", "20230231", "20241302", "00000000", "invalid", "2024022"] {
            XCTAssertNil(DICOMCalendarDate.date(with: text, calendarFormat: "%Y%m%d"), text)
            XCTAssertNil(DICOMCalendarDate.dicomDate(text), text)
            XCTAssertNil(DICOMCalendarDate.dicomDate(text, time: "101010"), text)
        }
        for text in ["20240230", "20241302", "00000000", "invalid"] { XCTAssertNil(DICOMDateTimeText.parseDate(text, timeZone: zone), text) }
        for time in ["250000", "106000", "101060"] { XCTAssertNil(DICOMCalendarDate.dicomDate("20240229", time: time), time) }
    }

    /// The layout against the formatter of the same format, which plugins ask for.
    func testFixedFormatsAreWrittenAsTheFormatterWritesThem() throws {
        for identifier in ["America/Sao_Paulo", "Asia/Kolkata", "America/St_Johns", "UTC"] {
            _ = try local(identifier)
            for interval in [-3e9, -1e9 + 0.75, 0, 7.5e8 + 0.999_999] {
                let date = DICOMCalendarDate(timeIntervalSinceReferenceDate: interval)
                let second = Date(timeIntervalSinceReferenceDate: interval.rounded(.down))
                for format in ["%Y%m%d", "%Y.%m.%d", "%H%M%S", "%H:%M:%S", "%Y%m%d%H%M%S", "%z", "%Y%m%d-%Y%m%d", "%Y-%m-%d %H:%M:%S %z"] {
                    XCTAssertEqual(date.description(withCalendarFormat: format), date.formatter(for: format).string(from: second), "\(identifier) \(format)")
                }
            }
        }
    }

    /// A formatter costs a few hundred microseconds and a value read without
    /// one a few: ten values for each formatter leave room for a busy Mac.
    func testReadingAValueMakesNoFormatter() throws {
        _ = try local("America/Sao_Paulo")
        func seconds(_ count: Int, _ body: () -> Void) -> TimeInterval {
            let start = Date()
            for _ in 0..<count { body() }
            return Date().timeIntervalSince(start)
        }
        let date = DICOMCalendarDate()
        let formatters = seconds(200) { _ = date.formatter(for: "%Y%m%d").date(from: "20240229") }
        let values = seconds(2000) { _ = DICOMCalendarDate.dicomDate("20240229", time: "101112") }
        print("DA and TM value: \(values / 2000 * 1e6) µs; formatter: \(formatters / 200 * 1e6) µs")
        XCTAssertLessThan(values, formatters)
    }
}
