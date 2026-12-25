//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Which database takes what is opened or brought while the database window
/// shows some database: that one, unless nothing brought into it would stay.
///
/// A disc being browsed is shown through an index made for it in a temporary
/// folder, which goes when the disc is ejected or the application quits, with
/// all that was put in it. That index is read-only, as is a database whose own
/// index takes no writes. A shared database is not: its server takes the files.
public enum ImportDestination: Equatable, Sendable {
    /// The database shown.
    case shown
    /// The active local database, which is never a read-only one.
    case activeLocal

    public init(shownIsLocal: Bool, shownIsReadOnly: Bool) {
        self = shownIsLocal && shownIsReadOnly ? .activeLocal : .shown
    }
}
