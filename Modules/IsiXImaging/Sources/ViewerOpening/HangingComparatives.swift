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

/// Which studies of the patient a hanging protocol opens beside the study
/// opened, and in which order.
///
/// A study is compared with what came before it: the exam just before the one
/// opened comes first, then the older ones. A later exam is offered only once
/// the earlier ones are, so that the first exam of a sequence still opens beside
/// another, and never as a prior study.
public enum HangingComparatives {

    /// When a study was made, beside the one opened.
    public enum Moment: Equatable, Sendable {
        case earlier
        case later
        /// One of the two has no date, or both have the same date and time:
        /// nothing says that it is not a prior study.
        case undetermined
    }

    public static func moment(of study: Date?, beside opened: Date?) -> Moment {
        guard let study, let opened, study != opened else { return .undetermined }
        return study < opened ? .earlier : .later
    }

    /// The places in `dates` of the studies to open, at most `limit` of them
    /// and at least one: the earlier ones, the nearest first, those of the same
    /// date and time, the later ones, the nearest first, and those without a
    /// date. Studies that nothing tells apart, as all of them beside a study
    /// without a date, keep the order they are given in.
    public static func choose(from dates: [Date?], beside opened: Date?, limit: UInt) -> [Int] {
        func rank(_ date: Date?) -> (group: Int, distance: TimeInterval) {
            guard let opened, let date else { return (opened == nil ? 0 : 3, 0) }
            switch moment(of: date, beside: opened) {
            case .earlier: return (0, opened.timeIntervalSince(date))
            case .undetermined: return (1, 0)
            case .later: return (2, date.timeIntervalSince(opened))
            }
        }
        let ranks = dates.map(rank)
        let order = dates.indices.sorted { first, second in
            let one = ranks[first], other = ranks[second]
            return (one.group, one.distance, first) < (other.group, other.distance, second)
        }
        return Array(order.prefix(max(1, Int(clamping: limit))))
    }
}
