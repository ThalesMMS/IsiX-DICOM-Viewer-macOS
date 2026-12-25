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

/// A study or a series being retrieved, and where to: the same one can be on
/// its way to this computer and to another node at once, and only what is
/// asked for again to the same place is a repeat.
public struct StudyTransfer: Hashable, Sendable {
    /// What the Query window knows the study or the series by.
    public let item: String
    /// The AE title of the node it is sent to, which is all a C-MOVE says of
    /// it; nil for this computer.
    public let destination: String?

    /// `thisComputer` is the AE title of this computer, which may be among the
    /// nodes too: what is sent to it comes here.
    public init(item: String, destination: String? = nil, thisComputer: String? = nil) {
        self.item = item
        self.destination = destination == thisComputer ? nil : destination
    }

    /// The number of images each item in transfer was recorded with, wherever
    /// it goes; the largest when it goes to several places.
    public static func countsByItem(_ transfers: [StudyTransfer: Int32]) -> [String: Int32] {
        Dictionary(transfers.map { ($0.key.item, $0.value) }, uniquingKeysWith: max)
    }
}
