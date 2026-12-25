//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData

extension DicomImage {
    /// The files of `images` a comment, a state or a key image is also written
    /// in, each once: those of the data folder. A linked file, or one of a disc or
    /// a disk opened as a source, belongs to the folder or the application it is
    /// in and stays as it is; the index and the annotations SR of the study, which
    /// is written in the data folder, have the change.
    @nonobjc static func databaseFiles(of images: [Any]?) -> [String] {
        var files: Set<String> = []
        for case let image as DicomImage in images ?? [] where image.inDatabaseFolder()?.boolValue == true {
            if let path = image.completePath() { files.insert(path) }
        }
        return Array(files)
    }

    /// The image, imported as a link, opens from now on the file `name` of the
    /// data folder, a copy of the one it was linked to. The indexer does this when
    /// the copy arrives, and the command that copies the linked files.
    func takeDatabaseFile(named name: String, in series: NSManagedObject?) {
        setPath(name)
        setInDatabaseFolder(true)
        mountedVolume = false
        (series as? DicomSeries)?.mountedVolume = false
    }
}
