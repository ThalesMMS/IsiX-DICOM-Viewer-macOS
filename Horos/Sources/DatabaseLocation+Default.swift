//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXPreferences
import IsiXStorage

extension DatabaseLocation {
    /// The configured default for comparisons, even when another database is
    /// open. Only the code opening a database should create its directories.
    static func defaultPath(in preferences: any PreferenceStore) -> String? {
        path(of: preferences[DatabasePreferences.defaultLocation])
    }

    /// The database at `location`, whether or not it was ever opened; nil when
    /// its disk is not there.
    static func path(of location: DatabaseLocationSetting) -> String? {
        let folder = StorageLocations.databaseFolder(for: .running, mode: Int32(truncatingIfNeeded: location.mode),
                                                     chosenFolder: location.folder)
        guard let path = baseDirectory(forPath: folder), DatabaseVolume.isMounted(for: path) else { return nil }
        return path
    }
}
