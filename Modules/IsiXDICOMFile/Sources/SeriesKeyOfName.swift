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

extension DICOMImportRules {
    /// What the series key `key` of a file without a Series Instance UID becomes
    /// once the file has `uid`. Without one the import groups by the patient's
    /// name (`SeriesGrouping`), and a correction of the name makes another
    /// series. Nil for a key that is not made from the name: that of a file with
    /// a UID, or one that groups by neither, such as the localizers of a study.
    public static func seriesKey(_ key: String?, groupedByName name: String?, seriesNumber: Int, taking uid: String) -> String? {
        func start(_ identifier: String) -> String {
            var grouping = SeriesGrouping()
            grouping.seriesInstanceUID = identifier
            grouping.seriesNumber = String(seriesNumber)
            return grouping.identifier ?? identifier
        }
        guard let key, let name else { return nil }
        // By the bytes: a name written in another way is another key.
        let former = start(name).utf8
        guard key.utf8.starts(with: former) else { return nil }
        return start(uid) + String(decoding: key.utf8.dropFirst(former.count), as: UTF8.self)
    }
}
