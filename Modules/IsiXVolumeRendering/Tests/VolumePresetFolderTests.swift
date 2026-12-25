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
@testable import IsiXVolumeRendering

/// The file each 3D preset is saved in.
@Suite struct VolumePresetFolderTests {
    /// Runs `body` on a folder of its own, which does not exist yet.
    private func withFolder(_ body: (VolumePresetFolder) throws -> Void) rethrows {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("3DPRESETS-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try body(VolumePresetFolder(path: path))
    }

    /// The presets of the folder as the panel reads them: "group/name: ww" of each file.
    private func presets(_ folder: VolumePresetFolder) -> [String] {
        (FileManager.default.subpaths(atPath: folder.path) ?? []).compactMap { file in
            preset(folder.path + "/" + file).map { "\($0["groupName"]!)|\($0["name"]!): \($0["ww"]!)" }
        }.sorted()
    }

    private func preset(_ file: String) -> [String: Any]? {
        FileManager.default.contents(atPath: file).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    @Test func sameNameInTwoGroupsAreTwoPresets() throws {
        try withFolder { folder in
            try folder.save(["ww": 400], named: "Vessels", group: "Chest")
            try folder.save(["ww": 700], named: "Vessels", group: "Abdomen")
            #expect(presets(folder) == ["Abdomen|Vessels: 700", "Chest|Vessels: 400"])
            // Saved again, each one replaces itself.
            try folder.save(["ww": 800], named: "Vessels", group: "Abdomen")
            try folder.save(["ww": 500], named: "Vessels", group: "Chest")
            #expect(presets(folder) == ["Abdomen|Vessels: 800", "Chest|Vessels: 500"])
            // On a disk that takes both for one file name too.
            try folder.save(["ww": 1], named: "vessels", group: "Chest")
            #expect(presets(folder) == ["Abdomen|Vessels: 800", "Chest|Vessels: 500", "Chest|vessels: 1"])
        }
    }

    @Test func namesThatAreNoFileNamesAreKept() throws {
        try withFolder { folder in
            for name in ["CT w/ contrast", "CT w: contrast", "CT w- contrast", "/", "..", ".hidden"] {
                try folder.save(["ww": 1], named: name, group: "a/b")
                #expect(folder.file(named: name, group: "a/b") != nil)
            }
            #expect(presets(folder) == ["a/b|..: 1", "a/b|.hidden: 1", "a/b|/: 1", "a/b|CT w- contrast: 1", "a/b|CT w/ contrast: 1",
                                        "a/b|CT w: contrast: 1"].sorted())
        }
    }

    /// Earlier versions named the file after the preset alone.
    @Test func presetsOfEarlierVersionsAreReplacedInTheirFile() throws {
        try withFolder { folder in
            try FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: true)
            let old = folder.path + "/Vessels.plist"
            let saved: [String: Any] = ["name": "Vessels", "groupName": "Chest", "ww": 400]
            try PropertyListSerialization.data(fromPropertyList: saved, format: .xml, options: 0).write(to: URL(fileURLWithPath: old))
            #expect(folder.file(named: "Vessels", group: "Chest").map { ($0 as NSString).lastPathComponent } == "Vessels.plist")
            #expect(folder.file(named: "Vessels", group: "Abdomen") == nil)
            try folder.save(["ww": 700], named: "Vessels", group: "Abdomen")
            try folder.save(["ww": 500], named: "Vessels", group: "Chest")
            #expect(preset(old)?["ww"] as? Int == 500)
            #expect(presets(folder) == ["Abdomen|Vessels: 700", "Chest|Vessels: 500"])
        }
    }

    @Test func aFailureIsReported() throws {
        try withFolder { folder in
            #expect(FileManager.default.createFile(atPath: folder.path, contents: nil))
            #expect(throws: (any Error).self) { try folder.save(["ww": 1], named: "Vessels", group: "Chest") }
        }
    }
}
