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

/// The files an index names by their whole path: those of the studies imported
/// as links, which stay where they are, out of the database folder.
public struct LinkedFiles: Equatable, Sendable {
    /// In the order of the index, each once, however many images it has.
    public var paths: [String]
    /// Whether that is all there was: a damaged index gives what comes before
    /// the page that does not read.
    public var isWhole: Bool

    public init(paths: [String] = [], isWhole: Bool = true) {
        self.paths = paths
        self.isWhole = isWhole
    }
}

/// The linked files of a complete rebuild. Where they are is only in the index
/// it sets aside, so it reads them from there: from the verified copy, or from
/// the index itself when it is damaged, both in the recovery folder. That way a
/// rebuild that goes on after the process ended finds them too.
extension RebuildScan {
    /// The files linked by the indexes in the recovery `folders`, where the copy
    /// of an index is called `indexName`. What the scan of the data and ROIs
    /// folders finds by itself is not among them, nor an SR of the ROIs folder,
    /// named by its whole path, of a database that was somewhere else then.
    public static func linkedFiles(inRecoveryFolders folders: [String], indexName: String, dataFolder: String, roisFolder: String?) -> LinkedFiles {
        let exists = FileManager.default.fileExists(atPath:)
        var linked = LinkedFiles()
        var seen = Set<String>()
        for folder in folders {
            let index = [indexName, IndexRepairRules.retiredName].map { (folder as NSString).appendingPathComponent($0) }.first(where: exists)
            guard let index else { continue }
            let named = IndexFileProbe.linkedFiles(ofIndexAtPath: index)
            linked.isWhole = linked.isWhole && named.isWhole
            linked.paths += named.paths.filter { path in
                !isScanned(path, dataFolder: dataFolder, roisFolder: roisFolder, exists: exists) && seen.insert(path).inserted
            }
        }
        return linked
    }

    private static func isScanned(_ path: String, dataFolder: String, roisFolder: String?, exists: (String) -> Bool) -> Bool {
        if path.hasPrefix(dataFolder + "/") { return true }
        guard let roisFolder else { return false }
        if path.hasPrefix(roisFolder + "/") { return true }
        let folder = (path as NSString).deletingLastPathComponent as NSString
        return folder.lastPathComponent == (roisFolder as NSString).lastPathComponent
            && exists((roisFolder as NSString).appendingPathComponent((path as NSString).lastPathComponent))
    }

    /// How many of the linked `files` are not in the new index, which names
    /// `indexed`: they could not be read, on a disk that is not there, moved or
    /// damaged. When the new index does not say, those that do not read now.
    public static func leftOut(of files: [String], indexed: LinkedFiles, isReadable: (String) -> Bool) -> Int {
        let known = Set(indexed.paths)
        return files.count { !known.contains($0) && (indexed.isWhole || !isReadable($0)) }
    }
}
