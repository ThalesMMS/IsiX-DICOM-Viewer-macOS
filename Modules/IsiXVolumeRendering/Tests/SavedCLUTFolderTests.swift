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

/// The files the 16-bit CLUTs are saved in.
@Suite struct SavedCLUTFolderTests {
    /// Runs `body` on a folder of its own, which does not exist yet.
    private func withFolder(_ body: (SavedCLUTFolder) throws -> Void) rethrows {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("CLUTs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try body(SavedCLUTFolder(path: path))
    }

    private func clut(_ x: Float) -> [String: Any] {
        ["curves": [[["x": NSNumber(value: x), "y": NSNumber(value: Float(0.5))]]], "colors": [[["red": NSNumber(value: Float(1))]]]]
    }

    private func files(_ folder: SavedCLUTFolder) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func aNameThatIsNoFileNameIsRefused() throws {
        for name in ["Bone/Skin", "Bone:Skin", ".Bone", "", "/"] { #expect(!SavedCLUTFolder.accepts(name)) }
        for name in ["Bone", "Bone 1.5", "Osso – pele", "Bone.plist"] { #expect(SavedCLUTFolder.accepts(name)) }
        try withFolder { folder in
            #expect(throws: CocoaError.self) { try folder.save(clut(1), named: "Bone/Skin") }
            #expect(files(folder).isEmpty)
        }
    }

    @Test func aSavedCLUTIsTheFormerPropertyList() throws {
        try withFolder { folder in
            #expect(!folder.holds("Bone"))
            try folder.save(clut(40.5), named: "Bone")
            #expect(folder.holds("Bone"))
            #expect(files(folder) == ["Bone.plist"])
            let former = folder.path + "/former"
            #expect((clut(40.5) as NSDictionary).write(toFile: former, atomically: true))
            #expect(FileManager.default.contents(atPath: folder.path + "/Bone.plist") == FileManager.default.contents(atPath: former))
        }
    }

    @Test func aFailedSaveThrowsAndKeepsTheFormerCLUT() throws {
        try withFolder { folder in
            try folder.save(clut(1), named: "Bone")
            let before = FileManager.default.contents(atPath: folder.path + "/Bone.plist")
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            #expect(throws: (any Error).self) { try folder.save(clut(2), named: "Bone") }
            #expect(FileManager.default.contents(atPath: folder.path + "/Bone.plist") == before)
        }
    }

    @Test func anArchiveOfAnEarlierVersionIsReplaced() throws {
        try withFolder { folder in
            try FileManager.default.createDirectory(atPath: folder.path + "/Folder", withIntermediateDirectories: true)
            for name in ["Bone", "Skin"] { try Data([1]).write(to: URL(fileURLWithPath: folder.path + "/" + name)) }
            #expect(folder.holds("Bone") && !folder.holds("Folder"))
            try folder.save(clut(1), named: "Bone")
            try folder.save(clut(1), named: "Folder")
            // A CLUT called "Bone.plist" is not the one saved in Bone.plist.
            #expect(!folder.holds("Bone.plist"))
            #expect(files(folder) == ["Bone.plist", "Folder", "Folder.plist", "Skin"])
        }
    }

    @Test func aCLUTIsDeletedWithTheArchiveOfItsName() throws {
        try withFolder { folder in
            // The folder's files are its own: the menu lists what is in them.
            for name in ["Bone", "Bone 1.5", "Skin"] { try folder.save(clut(1), named: name) }
            for name in ["Skin", "Old"] { try Data([1]).write(to: URL(fileURLWithPath: folder.path + "/" + name)) }
            let beside = folder.path + "Bone.plist"
            try Data([1]).write(to: URL(fileURLWithPath: beside))
            defer { try? FileManager.default.removeItem(atPath: beside) }

            for name in ["Bone 1.5", "Skin", "Old"] {
                try folder.delete(name)
                #expect(!folder.holds(name))
            }
            #expect(files(folder) == ["Bone.plist"])
            try folder.delete("Bone")
            #expect(files(folder).isEmpty && FileManager.default.fileExists(atPath: beside))
            // One that is not there, as those that come with the application, changes nothing.
            #expect(!folder.holds("Jet"))
            try folder.delete("Jet")
        }
    }

    @Test func aFailedDeletionThrowsAndKeepsTheCLUT() throws {
        try withFolder { folder in
            try folder.save(clut(1), named: "Bone")
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            #expect(throws: (any Error).self) { try folder.delete("Bone") }
            #expect(folder.holds("Bone"))
        }
    }
}
