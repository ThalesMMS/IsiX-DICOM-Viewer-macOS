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
import Testing
@testable import IsiXDatabase

@Suite struct ImportedFileOriginTests {
    /// A folder of the test's own, and a file in it.
    private func folder(_ body: (String) throws -> Void) throws {
        let folder = NSTemporaryDirectory() + "imported-file-origin-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try body(folder)
    }

    private func make(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: URL(fileURLWithPath: path))
    }

    @Test func theFolderAndTheImportTellTheFilesApart() {
        let one = ImportedFileOrigin(path: "/a/1.jpg", importedBy: "x")
        #expect(one.name == "1.jpg")
        #expect(one.folderKey == ImportedFileOrigin(path: "/a/2.jpg", importedBy: "x").folderKey)
        #expect(one.folderKey != ImportedFileOrigin(path: "/b/1.jpg", importedBy: "x").folderKey)
        #expect(one.folderKey != ImportedFileOrigin(path: "/a/1.jpg", importedBy: "y").folderKey, "the folder of a scanner, another day")
        #expect(ImportedFileOrigin(inPlace: "/a/1.jpg") == ImportedFileOrigin(inPlace: "/a/1.jpg"))
        #expect(ImportedFileOrigin(inPlace: "/a/1.jpg").folderKey != ImportedFileOrigin(inPlace: "/b/1.jpg").folderKey)
    }

    @Test func theFilesOfAFolderOfTheIncomingFolderStayTogether() throws {
        try folder { incoming in
            func origin(_ name: String, _ scan: String, written: ImportedFileOrigin? = nil) -> ImportedFileOrigin {
                ImportedFileOrigin(incomingFile: incoming + "/" + name, in: incoming, importedBy: scan, written: written)
            }
            for name in ["zip/A/1.jpg", "zip/A/2.jpg", "zip/B/1.jpg", "1.jpg"] { try make(incoming + "/" + name) }
            let first = origin("zip/A/1.jpg", "x")
            #expect(first.folderKey == origin("zip/A/2.jpg", "y").folderKey, "taken by scans far apart")
            #expect(first.folderKey != origin("zip/B/1.jpg", "x").folderKey)
            // Another archive of the same name, once the first was emptied.
            try FileManager.default.removeItem(atPath: incoming + "/zip")
            try make(incoming + "/zip/A/1.jpg")
            #expect(first.folderKey != origin("zip/A/1.jpg", "x").folderKey)

            let loose = origin("1.jpg", "x")
            #expect(loose.folderKey == origin("2.jpg", "x").folderKey && loose.folderKey != origin("1.jpg", "y").folderKey)
            // Given back by an import that was cancelled, or moved from the data folder.
            #expect(origin("1.jpg", "y", written: first) == first)
            #expect(origin("2173.jpg", "y", written: ImportedFileOrigin(name: "scan.jpg", folderKey: "k")).name == "scan.jpg")
            #expect(origin("renamed.jpg", "y", written: first).name == "renamed.jpg")
        }
    }

    @Test func theOriginIsWrittenInTheCopyAndGoesWithIt() throws {
        try folder { folder in
            let path = folder + "/2173.jpg", copy = folder + "/9.jpg", moved = folder + "/10.jpg"
            try make(path)
            #expect(ImportedFileOrigin.written(at: path) == nil)
            #expect(ImportedFileOrigin.written(at: folder + "/none.jpg") == nil)
            let origin = ImportedFileOrigin(path: "/exam/ação 001.jpg", importedBy: "x")
            #expect(origin.write(at: path))
            #expect(ImportedFileOrigin.written(at: path) == origin)
            try DatabaseFileCopy.copy(path, to: copy, readOnly: false)
            #expect(ImportedFileOrigin.written(at: copy) == origin)
            try DatabaseFileCopy.copy(path, to: moved, readOnly: true)
            #expect(ImportedFileOrigin.written(at: moved) == origin, "copied with cp, as from a database that is not written")
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy)
            let other = ImportedFileOrigin(path: "/exam/2.jpg", importedBy: "x")
            #expect(other.write(at: copy) && ImportedFileOrigin.written(at: copy) == other, "a copy of a file of a disc")
            #expect((try FileManager.default.attributesOfItem(atPath: copy)[.posixPermissions] as? NSNumber)?.intValue == 0o444)
        }
    }
}
