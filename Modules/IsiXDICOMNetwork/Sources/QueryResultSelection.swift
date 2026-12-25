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

/// The rows of the results that stay selected when the list is replaced: the
/// same studies, wherever they are now. The table keeps the row numbers, and a
/// study that arrives above moves another patient's into the selected row.
public enum QueryResultSelection {
    /// Which study, or series of a study, a row is.
    public struct Row: Hashable, Sendable {
        public var studyInstanceUID: String
        /// Nil for the row of a study.
        public var seriesInstanceUID: String?

        public init(studyInstanceUID: String, seriesInstanceUID: String? = nil) {
            self.studyInstanceUID = studyInstanceUID
            self.seriesInstanceUID = seriesInstanceUID
        }
    }

    /// The rows of `list` that are those of `selected`; none for one that is
    /// no longer there. A row without a UID is nil, and never found again.
    public static func rows(of selected: [Row?], in list: [Row?]) -> IndexSet {
        IndexSet(Set(selected).compactMap { row in row.flatMap { list.firstIndex(of: $0) } })
    }
}
