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

/// The annotations of a study made on two computers. An SR has all that its
/// computer knew, so the later one takes the place of the earlier ones of the
/// same computer; one that comes from another can say what no other does.
extension AnnotationsSRContents {
    /// `current`, what a study has now, with what `former`, its latest SR, has
    /// and the study no longer does: an image no longer marked is listed with 0,
    /// and a comment taken out is there, empty. Where the SR arrives they are
    /// taken out too, and an earlier SR that comes here does not bring them back.
    /// A comment that is empty and was never written is not said.
    public static func keepingRemovals(of former: Contents?, in current: Contents) -> Contents {
        let former = former ?? [:], currentMarks = marks(in: current)
        var kept = comments(of: current, removedFrom: former)
        var all = series(of: current).map { one in
            comments(of: one, removedFrom: series(of: former).first { isSame($0, one) } ?? [:])
        }
        for before in series(of: former) {
            let place = all.firstIndex { isSame($0, before) }
            var one = place.map { all[$0] } ?? identified(comments(of: [:], removedFrom: before), as: before)
            // An image that is listed with 0 already stays so.
            let removed = unlisted(images(of: before), in: currentMarks)
            if !removed.isEmpty { one[imagesKey] = images(of: one) + removed }
            if let place { all[place] = one } else { all.append(one) }
        }
        all.removeAll { $0.keys.allSatisfy(seriesKeys.contains) }
        kept[seriesKey] = all.isEmpty ? nil : all
        return kept
    }

    /// What `received`, an SR earlier than the study's latest one, says and
    /// `current`, what the study has with its removals, does not speak of: the
    /// comments it has none for and the marks of images it does not list. Nil
    /// when there is nothing. The state is not taken: a study always has one.
    public static func missing(from received: Contents, in current: Contents) -> Contents? {
        var missing = comments(of: received, notIn: current)
        let currentMarks = marks(in: current)
        let all: [Contents] = series(of: received).compactMap { one in
            var fields = comments(of: one, notIn: series(of: current).first { isSame($0, one) } ?? [:])
            let marked = unlisted(images(of: one).filter(isMarked), in: currentMarks, as: true)
            if !marked.isEmpty { fields[imagesKey] = marked }
            return fields.isEmpty ? nil : identified(fields, as: one)
        }
        if !all.isEmpty { missing[seriesKey] = all }
        guard !missing.isEmpty else { return nil }
        missing[studyKey] = received[studyKey]
        return missing
    }

    private static func comments(of current: Contents, removedFrom former: Contents) -> Contents {
        var current = current
        for key in commentKeys where text(current[key]).isEmpty { current[key] = former[key] == nil ? nil : "" }
        return current
    }

    private static func comments(of received: Contents, notIn current: Contents) -> Contents {
        received.filter { commentKeys.contains($0.key) && !text($0.value).isEmpty && current[$0.key] == nil }
    }
}
