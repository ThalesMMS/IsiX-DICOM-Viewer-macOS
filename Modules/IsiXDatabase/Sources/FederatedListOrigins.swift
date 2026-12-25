//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The databases a study list keeps open for the rows a search across the
/// local databases added to it.
///
/// Such a search opens each database it asks, and a database opened for a
/// path belongs to who opened it: nothing else keeps it. Once it is closed,
/// its studies are left without a context: they have no database to name,
/// their attributes cannot be read, and a row drawn again is blank. So the
/// list holds the databases of its rows for as long as it shows them, and
/// lets go of the others each time it is rebuilt.
public enum FederatedListOrigins {
    /// The databases to hold for `rows`: the origin of each row that has one,
    /// each database once, in the order of the rows. `origin` answers nil for
    /// a row of the database shown, which the window keeps, and for a row
    /// that is not of a database. Databases are told apart by identity: two
    /// objects open on one path are two.
    public static func kept<Row, Database: AnyObject>(rows: [Row], origin: (Row) -> Database?) -> [Database] {
        var seen = Set<ObjectIdentifier>()
        var kept: [Database] = []
        for row in rows {
            if let database = origin(row), seen.insert(ObjectIdentifier(database)).inserted {
                kept.append(database)
            }
        }
        return kept
    }

    /// The rows of a selection by the database each is of, for a command that
    /// has to act in each: the databases in the order of their first row, the
    /// rows of each in the order of the selection. A row of no database is
    /// left out.
    public static func grouped<Row, Database: AnyObject>(_ rows: [Row], database: (Row) -> Database?) -> [(database: Database, rows: [Row])] {
        var places: [ObjectIdentifier: Int] = [:]
        var groups: [(database: Database, rows: [Row])] = []
        for row in rows {
            guard let database = database(row) else { continue }
            if let place = places[ObjectIdentifier(database)] {
                groups[place].rows.append(row)
            } else {
                places[ObjectIdentifier(database)] = groups.count
                groups.append((database, [row]))
            }
        }
        return groups
    }
}
