//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// How much of a remote study or series is already here.
///
/// The query window worked this out in four places, each the same two lines:
/// divide the local file count by the remote one and clamp to 1. That reads a
/// remote total of zero - which is what a node that does not send
/// `NumberOfStudyRelatedInstances` gives you - as **0%**, indistinguishable from
/// a study of which nothing has arrived, and it reads more files locally than the
/// node reports as **100%**, which is the one case where the counts agreeing
/// proves least.
///
/// The three states are kept apart here so that every place that shows this
/// shows the same thing, and so that a column can sort on it.
@objc(HorosLocalCompleteness)
public final class LocalCompleteness: NSObject {
    /// Files of this study or series already in the local database.
    @objc public var inventoryDetail: String?
    /// Missing instances the node declared it cannot send, so a retrieve does not
    /// ask for them again. The column says so while anything else is missing;
    /// when nothing else is, they are expected absences and it shows complete.
    @objc public var unsendableCount = 0
    /// Everything the node lists and can send is here: the rest of its count is instances it
    /// counts without listing, or declared it cannot send. The column shows it complete.
    @objc public var completeButExpectedAbsences = false
    @objc public let localCount: Int
    /// What the node said it holds. Meaningless unless `remoteCountIsKnown`.
    @objc public let remoteCount: Int
    /// Whether the node said at all. `NumberOfStudyRelatedInstances` and
    /// `NumberOfSeriesRelatedInstances` are optional, and some nodes omit them.
    @objc public let remoteCountIsKnown: Bool

    @objc(initWithLocalCount:remoteCount:)
    public init(localCount: Int, remoteCount: NSNumber?) {
        self.localCount = max(localCount, 0)
        let remote = remoteCount?.intValue ?? 0
        self.remoteCountIsKnown = remoteCount != nil && remote > 0
        self.remoteCount = max(remote, 0)
        super.init()
    }

    /// The proportion, for a pie chart. Only meaningful when the total is known;
    /// callers should draw nothing at all when it is not, because there is no
    /// proportion to draw.
    @objc public var fraction: Double {
        guard remoteCountIsKnown, remoteCount > 0 else { return 0 }
        if completeButExpectedAbsences { return 1 }
        return min(Double(localCount) / Double(remoteCount), 1)
    }

    /// Everything the node reports is here - and not more than that.
    ///
    /// This is a statement about counts. Counts can agree while the instances do
    /// not, which is why the retrieval keeps its own manifest; see
    /// `HorosRetrieveManifest`.
    @objc public var isComplete: Bool {
        return remoteCountIsKnown && (localCount == remoteCount || (completeButExpectedAbsences && !exceedsRemote))
    }

    /// More here than the node says it has. Duplicates, a node that undercounts,
    /// or a study that grew - whichever it is, it is not proof of completeness.
    @objc public var exceedsRemote: Bool {
        return remoteCountIsKnown && localCount > remoteCount
    }

    /// What the column shows.
    @objc public var text: String {
        guard remoteCountIsKnown else {
            return localCount > 0 ? "? (\(localCount) local)" : "?"
        }
        if exceedsRemote {
            return ">100% (\(localCount)/\(remoteCount))"
        }
        // Rounded, but 100 only when nothing is missing and 0 only when nothing is here.
        let percent = isComplete ? 100 : min(max(Int((fraction * 100).rounded()), localCount > 0 ? 1 : 0), 99)
        let text = "\(percent)% (\(localCount)/\(remoteCount))"
        return unsendableCount > 0 && !completeButExpectedAbsences ? text + " · \(unsendableCount) not sendable" : text
    }

    /// What the column sorts on. An unknown total is not a low percentage, so it
    /// sorts apart from one rather than among the empty studies.
    @objc public var sortValue: Double {
        guard remoteCountIsKnown else { return -1 }
        if exceedsRemote { return 1 + Double(localCount - remoteCount) / Double(max(remoteCount, 1)) }
        if completeButExpectedAbsences { return 1 }
        return fraction
    }

    @objc(compare:)
    public func compare(_ other: LocalCompleteness) -> ComparisonResult {
        if sortValue < other.sortValue { return .orderedAscending }
        if sortValue > other.sortValue { return .orderedDescending }
        return .orderedSame
    }

    /// The sentence under the pointer.
    @objc public var explanation: String {
        if let inventoryDetail { return inventoryDetail }
        guard remoteCountIsKnown else {
            return String(format: NSLocalizedString("%ld here; the node did not say how many it holds.", comment: "Query results, completeness"),
                          localCount)
        }
        if exceedsRemote {
            return String(format: NSLocalizedString("%ld here, more than the %ld the node reports.", comment: "Query results, completeness"),
                          localCount, remoteCount)
        }
        if isComplete {
            return String(format: NSLocalizedString("%ld of %ld here.", comment: "Query results, completeness"), localCount, remoteCount)
        }
        return String(format: NSLocalizedString("%ld of %ld here; %ld still to retrieve.", comment: "Query results, completeness"),
                      localCount, remoteCount, remoteCount - localCount)
    }
}
