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
import simd

/// A plane in patient space, before any display transform. The origin is the
/// centre of the first pixel. A repeated slice must keep its own orientation,
/// origin and sampling, even if the other slices in the stack are oblique.
public struct DCEFrame: Sendable, Equatable {
    public var width, height: Int
    public var rgb, slab: Bool
    public var spacing: SIMD2<Double>
    public var origin, row, column: SIMD3<Double>
    public var study, reference: String?

    public init(width: Int, height: Int, rgb: Bool, spacing: SIMD2<Double>,
                origin: SIMD3<Double>, row: SIMD3<Double>, column: SIMD3<Double>,
                study: String? = nil, reference: String? = nil, slab: Bool = false) {
        self.width = width
        self.height = height
        self.rgb = rgb
        self.slab = slab
        self.spacing = spacing
        self.origin = origin
        self.row = row
        self.column = column
        self.study = study
        self.reference = reference
    }

    public enum Problem: String, Sendable {
        case phaseCount, sliceCount, missing, rgb, slab, dimensions, spacing, orientation, position, identity
    }

    public struct Failure: Equatable, Sendable {
        public let problem: Problem
        public let phase, slice: Int
    }

    /// Read one plane at a time. Only the first stack needs to be retained.
    public static func validate(phaseCount: Int, slices: (Int) -> Int,
                                sameStudy: (Int, Int) -> Bool = { _, _ in true },
                                frame: (Int, Int) -> DCEFrame?) -> Failure? {
        guard (3...256).contains(phaseCount) else { return Failure(problem: .phaseCount, phase: 0, slice: 0) }
        let count = slices(0)
        var first = [DCEFrame]()
        for t in 0..<phaseCount {
            guard count > 0, slices(t) == count else { return Failure(problem: .sliceCount, phase: t, slice: 0) }
            for z in 0..<count {
                func failure(_ problem: Problem) -> Failure { Failure(problem: problem, phase: t, slice: z) }
                guard let current = frame(t, z) else { return failure(.missing) }
                guard !current.rgb else { return failure(.rgb) }
                guard !current.slab else { return failure(.slab) }
                if t == 0 { first.append(current) }
                let reference = first[z]
                guard sameStudy(t, z), current.study == first[0].study, current.reference == first[0].reference else {
                    return failure(.identity)
                }
                guard current.width > 0, current.height > 0,
                      current.width == first[0].width, current.height == first[0].height else {
                    return failure(.dimensions)
                }
                guard current.spacing.x > 0, current.spacing.y > 0,
                      abs(current.spacing.x - reference.spacing.x) <= 0.001,
                      abs(current.spacing.y - reference.spacing.y) <= 0.001 else { return failure(.spacing) }
                guard abs(simd_length(current.row) - 1) <= 0.001,
                      abs(simd_length(current.column) - 1) <= 0.001,
                      abs(simd_dot(current.row, current.column)) <= 0.001,
                      simd_abs(current.row - reference.row).max() <= 0.0001,
                      simd_abs(current.column - reference.column).max() <= 0.0001 else {
                    return failure(.orientation)
                }
                guard (0..<3).allSatisfy({ abs(current.origin[$0] - reference.origin[$0]) <= 0.01 }) else {
                    return failure(.position)
                }
            }
        }
        return nil
    }
}

/// A clock comes from one source for the entire acquisition. In particular,
/// dates from the database never fill individual holes in a DICOM clock.
public struct DCETimeline: Equatable, Sendable {
    public enum Source: String, Sendable {
        case viewer, frameAcquisitionDateTime, acquisitionDateTime, acquisitionTime, database, manual, index
    }
    public enum Problem: String, Sendable {
        case missing, repeated, invalid
    }

    public let source: Source
    public let seconds: [Double]?
    public let irregular: Bool
    public let problem: Problem?

    private init(source: Source, seconds: [Double]? = nil, problem: Problem? = nil) {
        self.source = source
        self.seconds = seconds
        self.problem = problem
        if let seconds, seconds.count > 2, let last = seconds.last {
            let mean = last / Double(seconds.count - 1)
            let tolerance = max(0.05, mean * 0.1)
            self.irregular = seconds.indices.dropFirst().contains { abs(seconds[$0] - seconds[$0 - 1] - mean) > tolerance }
        } else {
            self.irregular = false
        }
    }

    public func overriding(interval: Double?, phases: Int) -> Self {
        guard let interval else { return self }
        guard phases >= 2, interval > 0, (interval * Double(phases - 1)).isFinite else {
            return Self(source: .index, problem: .invalid)
        }
        return Self(source: .manual, seconds: (0..<phases).map { Double($0) * interval })
    }

    /// DICOM times use a decimal point irrespective of the user's locale.
    /// Preserve fractions and reject truncated or otherwise malformed times.
    private static func time(_ value: String?) -> Double? {
        guard let value else { return nil }
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts[0].count == 6,
              parts.allSatisfy({ (1...6).contains($0.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let clock = Int(parts[0]), let fraction = Double("0." + (parts.count == 2 ? parts[1] : "0")) else { return nil }
        let h = clock / 10_000, m = clock / 100 % 100, s = clock % 100
        guard h < 24, m < 60, s < 60 else { return nil }
        return Double(h * 3600 + m * 60 + s) + fraction
    }

    /// A DT carries a date and optionally an explicit UTC offset. A clock
    /// cannot mix local times of unknown offset with absolute timestamps.
    private static func dateTime(_ value: String?, zone: String?) -> (seconds: Double, zoned: Bool)? {
        guard var value = value?.trimmingCharacters(in: .whitespaces), value.count >= 14 else { return nil }
        let offset: String?
        if let sign = value.firstIndex(where: { $0 == "+" || $0 == "-" }) {
            offset = String(value[sign...])
            value = String(value[..<sign])
        } else { offset = zone }
        guard let date = Int(value.prefix(8)), date >= 10000,
              let seconds = time(String(value.dropFirst(8))), let shift = ParsedValue.utcOffset(offset) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: date / 10000, month: date / 100 % 100, day: date % 100)
        guard components.isValidDate(in: calendar), let midnight = calendar.date(from: components) else { return nil }
        return (midnight.timeIntervalSinceReferenceDate + seconds - Double(shift),
                offset?.trimmingCharacters(in: .whitespaces).isEmpty == false)
    }

    /// The file reader is lazy: a complete viewer clock costs no file I/O.
    /// One unusable recorded time disables rates until the user supplies an
    /// explicit interval. Database dates are a fallback for older viewers.
    public static func resolve(acquisition: [Date?], filed: [Date?],
                               dicom: () -> [[String: String]] = { [] }) -> Self {
        let count = acquisition.count
        guard count > 1 else { return Self(source: .index, problem: .missing) }
        var reason = Problem.missing
        func tryClock(_ values: [Double?], _ source: Source, wrapping: Bool = false) -> Self? {
            guard values.count == count, let start = values[0], start.isFinite else { return nil }
            var result = [0.0]
            var day = 0.0
            for index in 1..<count {
                guard let next = values[index], next.isFinite else { return nil }
                var dt = next - start + day - result[index - 1]
                if wrapping && dt < -43200 { day += 86400; dt += 86400 }
                guard dt > 0.05, dt <= 3600 else {
                    reason = dt == 0 ? .repeated : .invalid
                    return nil
                }
                result.append(next - start + day)
            }
            return Self(source: source, seconds: result)
        }
        if let viewer = tryClock(acquisition.map { $0?.timeIntervalSinceReferenceDate }, .viewer, wrapping: true) {
            return viewer
        }
        let records = dicom()
        func dicomClock(_ key: String, _ source: Source, timesOnly: Bool = false) -> Self? {
            guard records.count == count, records.allSatisfy({ $0[key]?.isEmpty == false }) else { return nil }
            let dates = timesOnly ? records.compactMap { $0["AcquisitionDate"] }.filter { !$0.isEmpty } : []
            // Do not discard a recorded day merely because another phase
            // lacks its date. That could compress a day-long gap to seconds.
            guard dates.isEmpty || dates.count == count else { return nil }
            let values = records.compactMap { fields -> (seconds: Double, zoned: Bool)? in
                guard let text = fields[key] else { return nil }
                // A date-free TM still needs the UTC adjustment. Use one
                // common day for the arithmetic only.
                if timesOnly, text.contains("+") || text.contains("-") { return nil }
                let date = timesOnly ? (dates.isEmpty ? "20010101" : (fields["AcquisitionDate"] ?? "")) : ""
                return dateTime(date + text, zone: fields["TimezoneOffsetFromUTC"])
            }
            guard values.count == count, values.allSatisfy({ $0.zoned == values[0].zoned }) else {
                reason = .invalid
                return nil
            }
            // Some scanners repeat the first date across the acquisition.
            let singleZone = Set(records.map { $0["TimezoneOffsetFromUTC"] ?? "" }).count == 1
            return tryClock(values.map { $0.seconds }, source, wrapping: timesOnly && singleZone && Set(dates).count <= 1)
        }
        if let timed = dicomClock("FrameAcquisitionDateTime", .frameAcquisitionDateTime) { return timed }
        if let timed = dicomClock("AcquisitionDateTime", .acquisitionDateTime) { return timed }
        if let timed = dicomClock("AcquisitionTime", .acquisitionTime, timesOnly: true) { return timed }
        if reason == .missing,
           records.allSatisfy(\.isEmpty),
           let database = tryClock(filed.map { $0?.timeIntervalSinceReferenceDate }, .database, wrapping: true) {
            return database
        }
        return Self(source: .index, problem: reason)
    }
}
