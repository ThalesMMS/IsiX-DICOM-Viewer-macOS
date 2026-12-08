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

/// The rows a rebuilt study list selects again, when a search across the
/// local databases lists the same study once for each database that has it.
///
/// A list finds its selected rows again by what they are: the identifier of
/// the study or of the series, which survives the rebuilding. The copies of
/// one study in two databases carry the same identifier, so both rows were
/// selected, and a window shows the first row of its selection: the
/// thumbnails and the preview became those of the copy listed first, not of
/// the row that was chosen. A row is therefore also told by the database it
/// comes from.
public enum FederatedSelectionRestore {
    /// Among `candidates`, the rows of `listed` found by the identifiers of
    /// `selected`, those to select: of the rows that carry one identifier,
    /// the ones of the database of a selected row with that identifier. When
    /// none is of such a database (the search no longer lists the database,
    /// or the study left it), every row with the identifier stays, as the
    /// identifier alone says.
    ///
    /// `origin` answers what tells a row's database from the others, and nil
    /// for a row of the database shown or of none. A candidate without an
    /// identifier, with one no selected row has, or outside `listed`, is not
    /// judged and stays.
    public static func rows<Row, Origin: Hashable>(among candidates: IndexSet, listed: [Row], selected: [Row],
                                                   identifier: (Row) -> String?, origin: (Row) -> Origin?) -> IndexSet {
        var wanted: [String: Set<Origin?>] = [:]
        for row in selected {
            if let key = identifier(row) {
                wanted[key, default: []].insert(origin(row))
            }
        }

        var kept = IndexSet()
        var ofDatabase: [String: IndexSet] = [:]
        var ofIdentifier: [String: IndexSet] = [:]
        for index in candidates {
            guard listed.indices.contains(index), let key = identifier(listed[index]), let origins = wanted[key] else {
                kept.insert(index)
                continue
            }
            ofIdentifier[key, default: IndexSet()].insert(index)
            if origins.contains(origin(listed[index])) {
                ofDatabase[key, default: IndexSet()].insert(index)
            }
        }
        for (key, rows) in ofIdentifier {
            kept.formUnion(ofDatabase[key] ?? rows)
        }
        return kept
    }
}
