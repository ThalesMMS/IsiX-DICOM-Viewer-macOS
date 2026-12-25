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

/// The studies images are arriving for, and when each has stopped.
///
/// A study received from the network is indexed in several batches, one for
/// each scan of the incoming folder, and may come in several associations:
/// nothing says which batch is the last. A study has therefore stopped arriving
/// once no image of it came for longer than the scans are apart. One that comes
/// again after that is arriving again.
///
/// Times are seconds of a clock that only goes forward, given by the caller.
public struct StudyArrivals: Sendable {
    /// The shortest time without images, in seconds, however often the
    /// incoming folder is scanned.
    public static let shortestQuietPeriod: TimeInterval = 30

    /// How long no image of a study must come, with a scan each `checkInterval`
    /// seconds: two scans, so that one that found nothing of the study ends no
    /// reception that goes on.
    public static func quietPeriod(checkInterval: Int) -> TimeInterval {
        max(shortestQuietPeriod, 2 * TimeInterval(checkInterval))
    }

    /// When the last images of each study came, by its identifier.
    private var last: [String: TimeInterval] = [:]

    public init() {}

    /// Images of `studies` came.
    public mutating func arrived(_ studies: Set<String>, at now: TimeInterval) {
        for study in studies { last[study] = now }
    }

    /// When the first of the studies will have stopped arriving if nothing
    /// more comes; nil when none is arriving.
    public func nextEnd(quietPeriod: TimeInterval) -> TimeInterval? {
        last.values.min().map { $0 + quietPeriod }
    }

    /// The studies that have stopped arriving, each told once, the one that
    /// stopped first ahead. None while an import is under way: a long one adds
    /// its images only at its end, and may have some of theirs.
    public mutating func ended(at now: TimeInterval, quietPeriod: TimeInterval, importing: Bool) -> [String] {
        guard !importing else { return [] }
        let ended = last.filter { now - $0.value >= quietPeriod }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map(\.key)
        for study in ended { last[study] = nil }
        return ended
    }
}
