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
@testable import IsiXStorage

@Suite struct TemporaryFolderUseTests {
    /// The temporary directory of a user, with the folder the copies share.
    private final class Directory {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var shared: String { path + "/IsiX_user" }
        var file: String { shared + "/index" }
        init() throws {
            try FileManager.default.createDirectory(atPath: shared, withIntermediateDirectories: true)
            try Data("index".utf8).write(to: URL(fileURLWithPath: file))
        }
        deinit { try? FileManager.default.removeItem(atPath: path) }
        var isIntact: Bool { FileManager.default.fileExists(atPath: file) }
        func empty() { try? FileManager.default.removeItem(atPath: shared) }
    }

    @Test func theSecondCopyLeavesTheFilesOfTheFirst() throws {
        let directory = try Directory()
        var first: TemporaryFolderUse? = TemporaryFolderUse(in: directory.path)
        let second = TemporaryFolderUse(in: directory.path)
        // As it opens, and as it quits.
        #expect(!second.whileAlone(directory.empty))
        #expect(!second.whileAlone(directory.empty))
        #expect(directory.isIntact)
        // The one that stays empties it. A tool another test starts meanwhile has
        // the descriptor of the first until it runs its own program.
        #expect(first != nil)
        first = nil
        let limit = Date(timeIntervalSinceNow: 5)
        var emptied = second.whileAlone(directory.empty)
        while !emptied, Date() < limit {
            usleep(10_000)
            emptied = second.whileAlone(directory.empty)
        }
        #expect(emptied)
        #expect(!directory.isIntact)
    }

    /// The hold is on what stays: emptying the folder does not end it.
    @Test func aCopyThatEmptiedTheFolderStillHoldsIt() throws {
        let directory = try Directory()
        let first = TemporaryFolderUse(in: directory.path)
        #expect(first.whileAlone(directory.empty))
        try FileManager.default.createDirectory(atPath: directory.shared, withIntermediateDirectories: true)
        try Data("another".utf8).write(to: URL(fileURLWithPath: directory.file))
        #expect(!TemporaryFolderUse(in: directory.path).whileAlone(directory.empty))
        #expect(directory.isIntact)
        withExtendedLifetime(first) {}
    }

    @Test func whatCannotBeKnownDeletesNothing() throws {
        let directory = try Directory()
        #expect(!TemporaryFolderUse(in: directory.path + "/none").whileAlone(directory.empty))
        #expect(directory.isIntact)
    }
}
