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

/// The videos a C-GET asks for again, on an association that proposes a
/// presentation context for each video transfer syntax.
///
/// A context carries one transfer syntax, which the node takes when it answers
/// the association, before it knows which files it is asked for. The storage
/// classes leave a C-GET identifiers for one more context of each class videos
/// are stored in, with all their syntaxes: a node takes H.264 of it, and has
/// nothing to send an HEVC or MPEG-2 video on. It counts it as failed and
/// names it, and those named are asked for on their own.
public enum GetVideoPass {
    /// What a node answered to a C-GET: its final status, its counters and the
    /// instances it named as failed.
    public struct Answer: Sendable, Equatable {
        public var status, completed, failed, warnings, remaining: UInt
        public var failedUIDs: [String]

        public init(status: UInt, completed: UInt, failed: UInt, warnings: UInt, remaining: UInt, failedUIDs: [String]) {
            (self.status, self.completed, self.failed, self.warnings, self.remaining) = (status, completed, failed, warnings, remaining)
            self.failedUIDs = failedUIDs
        }

        /// `failedList` is the Failed SOP Instance UID List as the node gave it.
        public init(status: UInt, completed: UInt, failed: UInt, warnings: UInt, remaining: UInt, failedList: String?) {
            self.init(status: status, completed: completed, failed: failed, warnings: warnings, remaining: remaining,
                      failedUIDs: (failedList ?? "").components(separatedBy: "\\").filter { !$0.isEmpty })
        }
    }

    /// One IMAGE level request of the pass: instances of one series, nil when
    /// theirs is not known.
    public struct Request: Sendable, Equatable {
        public let series: String?
        public let instances: [String]

        public init(series: String?, instances: [String]) { (self.series, self.instances) = (series, instances) }
    }

    /// 0xB000, sub-operations complete with failures, and 0xA702, none could be made.
    private static let warning: UInt = 0xB000, refused: UInt = 0xA702

    /// What is asked for again after `answer`: what the node tried and named as
    /// failed, by series, for the nodes that refuse a request across series.
    /// Nothing of a node that takes no video. The classes are not known here: an
    /// instance that is no video fails again, at the cost of the association.
    public static func requests(after answer: Answer, nodeTakesVideos: Bool, series: (String) -> String?) -> [Request] {
        guard nodeTakesVideos, answer.failed > 0, answer.remaining == 0, [warning, refused].contains(answer.status) else { return [] }
        var order: [String?] = [], instances: [String?: [String]] = [:], seen = Set<String>()
        for uid in answer.failedUIDs where seen.insert(uid).inserted {
            let owner = series(uid)
            if instances[owner] == nil { order.append(owner) }
            instances[owner, default: []].append(uid)
        }
        return order.flatMap { series in
            QueryIdentifiers.requestLists(of: instances[series] ?? []).map { Request(series: series, instances: $0) }
        }
    }

    /// `first` as the node would have answered it, had it sent then what
    /// `second` says it sent of `request`. An answer whose counters do not
    /// account for every instance asked for changes nothing: which of them came is
    /// not known, and they stay among the failed.
    public static func merged(_ first: Answer, with second: Answer, to request: Request) -> Answer {
        let asked = Set(request.instances), stillFailed = asked.intersection(second.failedUIDs)
        guard second.completed + second.warnings == UInt(asked.count - stillFailed.count),
              second.failed == UInt(stillFailed.count), second.remaining == 0,
              first.failed >= second.completed + second.warnings else { return first }
        var whole = first
        whole.completed += second.completed
        whole.warnings += second.warnings
        whole.failed -= second.completed + second.warnings
        whole.failedUIDs.removeAll { asked.contains($0) && !stillFailed.contains($0) }
        if whole.failed == 0 && whole.warnings == 0 {
            whole.status = 0
        } else if whole.completed + whole.warnings > 0 {
            whole.status = warning
        }
        return whole
    }
}
