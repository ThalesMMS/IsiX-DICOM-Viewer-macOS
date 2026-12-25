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
@testable import IsiXPluginLoading

/// A plugins folder the user cannot write, as the one of all users under
/// /Library, with a stand-in for the administrator: it runs the real `mv` with
/// the folder unlocked for the length of the command.
@Suite struct PluginFolderChangeTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PluginFolderChangeTests-" + UUID().uuidString, isDirectory: true)
        let folder: URL
        let source: URL
        let trash: URL
        var password = true
        var trashRefuses = false
        /// The numbers of the `mv` commands, counted from 1, that do nothing.
        var failingMoves: Set<Int> = []
        var asked: [[String]] = []
        var commands: [[String]] = []
        private var moves = 0

        init(locked: Bool = true) throws {
            folder = root.appendingPathComponent("Plugins")
            source = root.appendingPathComponent("Downloads/New.isixplugin")
            trash = root.appendingPathComponent("Trash")
            for url in [folder, source, trash] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            try Data("new".utf8).write(to: source.appendingPathComponent("payload"))
            try write("installed", to: "QA.isixplugin")
            try write("other", to: "Other.horosplugin")
            if locked { setLocked(true) }
        }

        deinit {
            setLocked(false)
            try? FileManager.default.removeItem(at: root)
        }

        func write(_ payload: String, to name: String) throws {
            let bundle = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data(payload.utf8).write(to: bundle.appendingPathComponent("payload"))
        }

        func setLocked(_ locked: Bool) {
            try? FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: folder.path)
        }

        func change(user: uid_t = getuid()) -> PluginFolderChange {
            PluginFolderChange(
                authorize: { self.asked.append($0); return self.password },
                run: { command, arguments in
                    self.commands.append([(command as NSString).lastPathComponent] + arguments)
                    guard command == "/bin/mv" else { return }
                    self.moves += 1
                    guard !self.failingMoves.contains(self.moves) else { return }
                    self.setLocked(false)
                    defer { self.setLocked(true) }
                    let mv = Process()
                    mv.executableURL = URL(fileURLWithPath: command)
                    mv.arguments = arguments
                    try? mv.run()
                    mv.waitUntilExit()
                },
                publishing: { source, destination in
                    // Never in the locked folder: the copy fails there, as the installer's does.
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                    try FileManager.default.copyItem(at: source, to: destination)
                },
                trashing: { item in
                    if self.trashRefuses { throw CocoaError(.fileWriteNoPermission) }
                    var name = item.lastPathComponent
                    while FileManager.default.fileExists(atPath: self.trash.appendingPathComponent(name).path) { name = "another " + name }
                    try FileManager.default.moveItem(at: item, to: self.trash.appendingPathComponent(name))
                },
                user: user)
        }

        func contents(_ folder: URL) throws -> [String: String] {
            try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map {
                ($0, try String(contentsOf: folder.appendingPathComponent($0 + "/payload"), encoding: .utf8))
            })
        }
    }

    private let untouched = ["QA.isixplugin": "installed", "Other.horosplugin": "other"]

    @Test func deletingAsksOnceAndNeverOverwritesInTheTrash() throws {
        let fixture = try Fixture()
        // A plugin of that name deleted before.
        let earlier = fixture.trash.appendingPathComponent("QA.isixplugin")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        try Data("earlier".utf8).write(to: earlier.appendingPathComponent("payload"))
        // The former way: the system's Trash alone.
        #expect(throws: (any Error).self) { try FileManager.default.moveItem(at: fixture.folder.appendingPathComponent("QA.isixplugin"), to: fixture.root.appendingPathComponent("moved")) }

        try fixture.change().moveToTrash(fixture.folder.appendingPathComponent("QA.isixplugin"))
        #expect(fixture.asked == [["/bin/mv"]])
        #expect(fixture.commands.allSatisfy { $0[1] == "-n" })
        #expect(try fixture.contents(fixture.folder) == ["Other.horosplugin": "other"])
        #expect(try fixture.contents(fixture.trash) == ["QA.isixplugin": "earlier", "another QA.isixplugin": "installed"])
    }

    @Test func updatingAsksOnceAndKeepsTheReplacedCopyInTheTrash() throws {
        let fixture = try Fixture()
        try fixture.change().publish(fixture.source, at: fixture.folder.appendingPathComponent("QA.isixplugin"))
        #expect(fixture.asked == [["/bin/mv"]])
        #expect(try fixture.contents(fixture.folder) == ["QA.isixplugin": "new", "Other.horosplugin": "other"])
        #expect(try fixture.contents(fixture.trash) == ["QA.isixplugin": "installed"])
        #expect(try String(contentsOf: fixture.source.appendingPathComponent("payload"), encoding: .utf8) == "new")
        // A name the folder does not have yet.
        try fixture.change().publish(fixture.source, at: fixture.folder.appendingPathComponent("Fresh.isixplugin"))
        #expect(try fixture.contents(fixture.folder)["Fresh.isixplugin"] == "new")
        #expect(try fixture.contents(fixture.trash) == ["QA.isixplugin": "installed"])
    }

    @Test func withoutThePasswordNothingChanges() throws {
        let fixture = try Fixture()
        fixture.password = false
        let installed = fixture.folder.appendingPathComponent("QA.isixplugin")
        #expect(throws: PluginFolderChange.Failure.authorizationRefused) { try fixture.change().moveToTrash(installed) }
        #expect(throws: PluginFolderChange.Failure.authorizationRefused) { try fixture.change().publish(fixture.source, at: installed) }
        #expect(fixture.asked.count == 2 && fixture.commands.isEmpty)
        #expect(try fixture.contents(fixture.folder) == untouched)
        #expect(try fixture.contents(fixture.trash).isEmpty)
    }

    @Test func aBundleThatIsNotValidIsRefusedBeforeThePassword() throws {
        let fixture = try Fixture()
        #expect(throws: (any Error).self) {
            try fixture.change().publish(fixture.root.appendingPathComponent("Missing.isixplugin"), at: fixture.folder.appendingPathComponent("QA.isixplugin"))
        }
        #expect(fixture.asked.isEmpty)
        #expect(try fixture.contents(fixture.folder) == untouched)
    }

    @Test func aFailureHalfwayPutsTheInstalledPluginBack() throws {
        // The installed one does not come out; the new one does not go in.
        for failing in [1, 2] {
            let fixture = try Fixture()
            fixture.failingMoves = [failing]
            #expect(throws: PluginFolderChange.Failure.notMoved("QA.isixplugin")) {
                try fixture.change().publish(fixture.source, at: fixture.folder.appendingPathComponent("QA.isixplugin"))
            }
            #expect(try fixture.contents(fixture.folder) == untouched, "command \(failing)")
            #expect(try fixture.contents(fixture.trash).isEmpty)
        }
        let fixture = try Fixture()
        fixture.trashRefuses = true
        #expect(throws: CocoaError.self) { try fixture.change().moveToTrash(fixture.folder.appendingPathComponent("QA.isixplugin")) }
        #expect(try fixture.contents(fixture.folder) == untouched)
        // It does not go back either: it is kept, and the error says where.
        let lost = try Fixture()
        lost.failingMoves = [2, 3]
        do {
            try lost.change().publish(lost.source, at: lost.folder.appendingPathComponent("QA.isixplugin"))
            Issue.record("the update cannot have succeeded")
        } catch PluginFolderChange.Failure.notPutBack(let name, let path) {
            #expect(name == "QA.isixplugin")
            #expect(try String(contentsOfFile: path + "/payload", encoding: .utf8) == "installed")
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent())
        }
    }

    /// Another administrator's bundle is made this user's for the Trash, under
    /// the same password, and given back when the Trash refuses it.
    @Test func anotherUsersPluginIsTakenOverOnlyForTheTrash() throws {
        let fixture = try Fixture()
        let installed = fixture.folder.appendingPathComponent("QA.isixplugin")
        try fixture.change(user: 4_000_000).moveToTrash(installed)
        #expect(fixture.asked == [["/bin/mv", "/usr/sbin/chown"]])
        #expect(fixture.commands.map { $0[0] } == ["mv", "chown"])
        #expect(fixture.commands.last?[2] == "4000000:\(getgid())")

        let refused = try Fixture()
        refused.trashRefuses = true
        #expect(throws: CocoaError.self) { try refused.change(user: 4_000_000).moveToTrash(refused.folder.appendingPathComponent("QA.isixplugin")) }
        #expect(refused.commands.map { $0[0] } == ["mv", "chown", "chown", "mv"])
        #expect(refused.commands[2][2].hasPrefix("\(getuid()):"))
        #expect(try refused.contents(refused.folder) == untouched)
    }

    @Test func aFolderOfTheUserNeedsNoPassword() throws {
        let fixture = try Fixture(locked: false)
        fixture.password = false
        try fixture.change().publish(fixture.source, at: fixture.folder.appendingPathComponent("QA.isixplugin"))
        try fixture.change().moveToTrash(fixture.folder.appendingPathComponent("Other.horosplugin"))
        #expect(fixture.asked.isEmpty && fixture.commands.isEmpty)
        #expect(try fixture.contents(fixture.folder) == ["QA.isixplugin": "new"])
        #expect(try fixture.contents(fixture.trash) == ["Other.horosplugin": "other"])
    }
}
