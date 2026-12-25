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

public struct BackupSchedule: Codable, Equatable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily, weekly, monthly, cron
    }

    public var isEnabled: Bool
    public var hour: Int
    public var minute: Int
    public var frequency: Frequency
    /// Calendar weekday (Sunday = 1) or day of month.
    public var day: Int
    public var expression: String

    public init(isEnabled: Bool = false, hour: Int = 2, minute: Int = 0,
                frequency: Frequency = .daily, day: Int = 1, expression: String = "0 2 * * *") {
        self.isEnabled = isEnabled
        self.hour = hour.clamped(to: 0...23)
        self.minute = minute.clamped(to: 0...59)
        self.frequency = frequency
        self.day = day.clamped(to: 1...(frequency == .weekly ? 7 : 31))
        self.expression = expression
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
                  hour: try c.decodeIfPresent(Int.self, forKey: .hour) ?? 2,
                  minute: try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0,
                  frequency: try c.decodeIfPresent(Frequency.self, forKey: .frequency) ?? .daily,
                  day: try c.decodeIfPresent(Int.self, forKey: .day) ?? 1,
                  expression: try c.decodeIfPresent(String.self, forKey: .expression) ?? "0 2 * * *")
    }

    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        guard isEnabled else { return nil }
        if frequency == .cron { return Cron(expression)?.next(after: date, calendar: calendar) }
        var components = DateComponents(hour: hour, minute: minute, second: 0)
        if frequency == .weekly { components.weekday = day }
        if frequency == .monthly { components.day = day }
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .first)
    }

    /// The latest time planned after `start` and not after `end`. It walks the
    /// times `nextRun` gives, back from `end` in growing stretches, so that a
    /// year without a run of every hour takes a few steps.
    public func lastRun(after start: Date, upTo end: Date, calendar: Calendar = .current) -> Date? {
        let day: TimeInterval = 86_400
        for stretch in [3_600, day, 8 * day, 32 * day, 366 * day, .infinity] {
            var time = stretch.isFinite ? max(start, end.addingTimeInterval(-stretch)) : start
            let isWhole = time == start
            var latest: Date?
            while let next = nextRun(after: time, calendar: calendar), next <= end { (latest, time) = (next, next) }
            if latest != nil || isWhole { return latest }
        }
        return nil
    }
}

/// The time until which nothing of the schedule is missing: the last automatic
/// backup started then, or the schedule was set.
public struct ScheduleCover: Codable, Equatable, Sendable {
    private var until: Date
    /// Of the time zone it was in, from GMT, in seconds.
    private var offset: Int

    init(until date: Date, in timeZone: TimeZone) {
        until = date
        offset = timeZone.secondsFromGMT(for: date)
    }

    /// The cover in `timeZone`. The backup of two o'clock is that of two
    /// o'clock of that day also where the clock reaches it later.
    func date(in timeZone: TimeZone) -> Date {
        max(until, until.addingTimeInterval(TimeInterval(offset - timeZone.secondsFromGMT(for: until))))
    }
}

/// Numeric, five-field cron. Skip whole days rather than iterating minutes for sparse rules.
struct Cron {
    let fields: [Set<Int>]
    let eitherDay: Bool

    init?(_ expression: String) {
        guard expression.utf8.count <= 256 else { return nil }
        let parts = expression.split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 5 else { return nil }
        let bounds = [0...59, 0...23, 1...31, 1...12, 0...7]
        var parsed: [Set<Int>] = []
        for (part, range) in zip(parts, bounds) {
            var values = Set<Int>()
            for term in part.split(separator: ",", omittingEmptySubsequences: false) {
                let pair = term.split(separator: "/", omittingEmptySubsequences: false)
                guard (1...2).contains(pair.count) else { return nil }
                let step = pair.count == 2 ? Int(pair[1]) : 1
                guard let step, (1...range.count).contains(step) else { return nil }
                let limits = pair[0].split(separator: "-", omittingEmptySubsequences: false)
                let lo: Int, hi: Int
                if pair[0] == "*" {
                    lo = range.lowerBound
                    hi = range.upperBound
                } else {
                    guard (1...2).contains(limits.count), let start = Int(limits[0]), range.contains(start) else { return nil }
                    lo = start
                    if limits.count == 2 {
                        guard let end = Int(limits[1]), range.contains(end), end >= start else { return nil }
                        hi = end
                    } else {
                        hi = pair.count == 2 ? range.upperBound : start
                    }
                }
                values.formUnion(stride(from: lo, through: hi, by: step))
            }
            guard !values.isEmpty else { return nil }
            parsed.append(values)
        }
        if parsed[4].contains(7) { parsed[4].insert(0) }
        fields = parsed
        eitherDay = !parts[2].hasPrefix("*") && !parts[4].hasPrefix("*")
    }

    func next(after date: Date, calendar: Calendar) -> Date? {
        var day = calendar.startOfDay(for: date)
        let now = calendar.dateComponents([.hour, .minute], from: date)
        let hours = fields[1].sorted(), minutes = fields[0].sorted()
        // Eight years covers the longest gap between leap days.
        for offset in 0...2922 {
            let c = calendar.dateComponents([.month, .day, .weekday], from: day)
            let dom = fields[2].contains(c.day!), dow = fields[4].contains(c.weekday! - 1)
            if fields[3].contains(c.month!), eitherDay ? dom || dow : dom && dow {
                for hour in hours {
                    for minute in minutes {
                        if offset == 0, (hour, minute) <= (now.hour!, now.minute!) { continue }
                        if let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0,
                                                         of: day, matchingPolicy: .strict, repeatedTimePolicy: .first),
                           calendar.isDate(candidate, inSameDayAs: day), candidate > date { return candidate }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return nil
    }
}
