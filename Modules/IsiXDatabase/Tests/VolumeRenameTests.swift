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

extension VolumeRename {
    /// As on exFAT and FAT, which have neither rename. `refuses` fails a plain
    /// rename, by its names.
    static func stepped(refuses: @escaping @Sendable (String, String) -> Bool = { _, _ in false }) -> VolumeRename {
        VolumeRename(flagged: { _, _, _ in ENOTSUP }, plain: { refuses($0, $1) ? EIO : system.plain($0, $1) })
    }
}

@Suite struct VolumeRenameTests {
    private func withFolder(_ body: (_ prepared: URL, _ original: URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = folder.appendingPathComponent("own")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try body(own.appendingPathComponent("new"), folder.appendingPathComponent("item"))
    }

    @Test(arguments: [false, true]) func aTakenNameIsNeverReplaced(stepped: Bool) throws {
        let volume = stepped ? VolumeRename.stepped() : .system
        try withFolder { prepared, original in
            try Data([1]).write(to: prepared)
            // A link to nothing takes the name as well.
            try FileManager.default.createSymbolicLink(atPath: original.path, withDestinationPath: "/nowhere")
            #expect(volume.withoutReplacing(prepared.path, original.path) == EEXIST)
            try FileManager.default.removeItem(at: original)
            #expect(volume.withoutReplacing(prepared.path, original.path) == 0)
            #expect(try Data(contentsOf: original) == Data([1]))
            #expect(volume.withoutReplacing(prepared.path, original.path + "2") == ENOENT)
        }
    }

    @Test(arguments: [false, true]) func aFolderAndAFileAreExchanged(stepped: Bool) throws {
        let volume = stepped ? VolumeRename.stepped() : .system
        try withFolder { prepared, original in
            try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: false)
            try Data([1]).write(to: prepared.appendingPathComponent("inside"))
            try Data([2]).write(to: original)
            #expect(volume.exchange(prepared.path, with: original.path) == .exchanged)
            #expect(try Data(contentsOf: prepared) == Data([2]))
            #expect(try Data(contentsOf: original.appendingPathComponent("inside")) == Data([1]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: prepared.deletingLastPathComponent().path) == ["new"])
        }
    }

    /// Each step refused in turn, by the end of the names it is asked for.
    @Test(arguments: [("item", "new.original"), ("new", "item"), ("new.original", "new")])
    func aStepThatFailsPutsTheOriginalBack(from: String, to: String) throws {
        try withFolder { prepared, original in
            try Data([1]).write(to: prepared)
            try Data([2]).write(to: original)
            let volume = VolumeRename.stepped { $0.hasSuffix("/" + from) && $1.hasSuffix("/" + to) }
            #expect(volume.exchange(prepared.path, with: original.path) == .unchanged(EIO))
            #expect(try Data(contentsOf: prepared) == Data([1]))
            #expect(try Data(contentsOf: original) == Data([2]))
        }
    }

    @Test func anOriginalThatCannotComeBackIsNamed() throws {
        try withFolder { prepared, original in
            try Data([1]).write(to: prepared)
            try Data([2]).write(to: original)
            let volume = VolumeRename.stepped { $1.hasSuffix("/item") }
            #expect(volume.exchange(prepared.path, with: original.path) == .displaced(original: prepared.path + ".original", EIO))
            #expect(try Data(contentsOf: URL(fileURLWithPath: prepared.path + ".original")) == Data([2]))
        }
    }
}
