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

extension LesionFollowUp {
    /// A preview is a snapshot, never a second source of measurement data.
    /// Compare all fields before copying, even when rounding hides an edit.
    public struct SummaryRow: Equatable, Sendable {
        public let link: History.Link
        public let name: String
        public let previous: Observation
        public let current: Observation
        public let earlier: Date
        public let later: Date
        private let change: Double
        private let percent: Double?

        public init?(link: History.Link, name: String, previous: Observation, current: Observation,
                     earlier: Date, later: Date, registration: String) {
            guard link.pending != true, link.comparableMeasurements, link.registration == registration,
                  link.previous == [previous.key], link.current == [current.key],
                  let delta = Difference(from:previous,to:current,earlier:earlier,later:later) else { return nil }
            self.link = link
            self.name = name.components(separatedBy:.whitespacesAndNewlines.union(.controlCharacters))
                .filter { !$0.isEmpty }.joined(separator:" ")
            self.previous = previous
            self.current = current
            self.earlier = earlier
            self.later = later
            change = delta.change
            percent = delta.percent
        }

        public func text(locale: Locale, timeZone: TimeZone) -> String {
            let date = DateFormatter()
            date.locale = Locale(identifier:"en_US_POSIX")
            date.calendar = Calendar(identifier:.gregorian)
            date.timeZone = timeZone
            date.dateFormat = "yyyy-MM-dd"
            let format = FloatingPointFormatStyle<Double>.number
                .locale(locale).grouping(.never).precision(.fractionLength(0...3))
            func value(_ item: Observation, _ when: Date) -> String {
                "\(date.string(from:when))  \(item.value.formatted(format)) \(item.unit.rawValue)"
            }
            let signed = format.sign(strategy:.always())
            var line = name.isEmpty ? "" : name + " • "
            line += value(previous,earlier) + " → " + value(current,later)
            line += " • Δ \(change.formatted(signed)) \(current.unit.rawValue)"
            if let percent {
                line += " (\(percent.formatted(signed.precision(.fractionLength(0...2))))%)"
            }
            return line
        }
    }
}
