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

/// What ties a ROI to the copies of it in the series propagated with its own.
///
/// The ROI that was drawn and each of its copies hold one identifier, which is
/// of the propagation alone: a ROI's persistent identifier names one ROI and
/// never goes to a copy. Archived, so that the ROI still leads its copies once
/// the study is opened again.
public enum ROISeriesLink: Hashable, Sendable {
    /// The ROI that was drawn, which its copies follow.
    case source(UUID)
    /// A copy of the ROI that holds the same identifier.
    case copy(of: UUID)

    public var id: UUID {
        switch self {
        case let .source(id), let .copy(id): return id
        }
    }

    private static let prefix = "isix-series-1"

    /// The archive's last value for a ROI with this link: the value it would
    /// have without it, `originalLink`, after the link. The archive is unkeyed
    /// and takes no value more; a reader that does not know the prefix still
    /// reads the ROI, as one without a tie.
    public func archived(originalLink: String?) -> String {
        let role: String
        switch self {
        case .source: role = "source"
        case .copy: role = "copy"
        }
        return [Self.prefix, role, id.uuidString, originalLink ?? ""].joined(separator: "|")
    }

    /// The link of an archive that ends with `text`, and the value it holds besides; nil without one.
    public static func read(_ text: String?) -> (link: Self, originalLink: String?)? {
        guard let text, text.hasPrefix(prefix + "|"), text.utf8.count <= 512 else { return nil }
        let fields = text.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, let id = UUID(uuidString: fields[2]) else { return nil }
        let original = fields[3].isEmpty ? nil : fields[3]
        switch fields[1] {
        case "source": return (.source(id), original)
        case "copy": return (.copy(of: id), original)
        default: return nil
        }
    }
}

/// The link of one ROI, shared with the states an undo puts back in its place:
/// one recorded before the ROI was propagated is still of that ROI.
public final class ROISeriesTie {
    public var link: ROISeriesLink?

    public init(_ link: ROISeriesLink? = nil) {
        self.link = link
    }
}
