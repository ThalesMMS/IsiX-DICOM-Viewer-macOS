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

@Suite struct DatabaseUseLockTests {
    /// A database folder.
    private final class Folder {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        var file: String { path + "/" + DatabaseUseLock.fileName }
        init() throws { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Another process that asks for the same lock, says whether it got it, and
    /// keeps it, signed as a copy of the application does, until it is ended.
    private final class OtherCopy {
        private let process = Process()
        let answer: String
        var identifier: pid_t { process.processIdentifier }

        init(on folder: Folder, signs: Bool = true) throws {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = ["-e", """
                use Fcntl ':flock'; $| = 1;
                open(my $file, '+>>', $ARGV[0]) or die;
                unless (flock($file, LOCK_EX | LOCK_NB)) { print "refused\\n"; exit }
                chomp(my $start = `/usr/sbin/sysctl -n kern.bootsessionuuid`);
                if ($ARGV[1]) { truncate($file, 0); syswrite($file, "$$ $start\\n"); }
                print "taken\\n"; sleep 60;
                """, folder.file, signs ? "1" : "0"]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            answer = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// As a process that crashed ends.
        func kill() {
            Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        deinit { if process.isRunning { kill() } }
    }

    private func isTaken(_ outcome: DatabaseUseLock.Outcome) -> Bool {
        if case .taken = outcome { return true }
        return false
    }

    @Test func theSecondProcessIsRefusedUntilTheFirstEnds() throws {
        let folder = try Folder()
        let first = try OtherCopy(on: folder)
        #expect(first.answer == "taken")
        let file = try Data(contentsOf: URL(fileURLWithPath: folder.file))
        guard case .inUse(let holder) = DatabaseUseLock.take(inFolder: folder.path) else {
            Issue.record("a database another process holds was taken")
            return
        }
        // Who has it is known to whoever is refused, who changes nothing.
        #expect(holder == first.identifier)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [DatabaseUseLock.fileName])
        #expect(try Data(contentsOf: URL(fileURLWithPath: folder.file)) == file)
        first.kill()
        #expect(isTaken(DatabaseUseLock.take(inFolder: folder.path)))
    }

    @Test func itIsHeldWhileTheObjectLives() throws {
        let folder = try Folder()
        guard case .taken(let lock) = DatabaseUseLock.take(inFolder: folder.path) else {
            Issue.record("a free database was refused")
            return
        }
        try withExtendedLifetime(lock) {
            #expect(try OtherCopy(on: folder).answer == "refused")
            // Another database is another matter.
            let other = try Folder()
            #expect(isTaken(DatabaseUseLock.take(inFolder: other.path)))
        }
    }

    @Test func itIsLetGoWithTheObject() throws {
        let folder = try Folder()
        #expect(isTaken(DatabaseUseLock.take(inFolder: folder.path)))
        #expect(isTaken(DatabaseUseLock.take(inFolder: folder.path)))
    }

    /// The launch has a database and the same process opens it, by a link too: the
    /// first to let go does not let another copy in, and the last one does.
    @Test func oneProcessSharesIt() throws {
        let folder = try Folder(), link = folder.path + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder.path)
        defer { try? FileManager.default.removeItem(atPath: link) }
        var held: [DatabaseUseLock.Outcome] = [DatabaseUseLock.take(inFolder: folder.path), DatabaseUseLock.take(inFolder: link)]
        #expect(held.allSatisfy(isTaken))
        held.removeFirst()
        #expect(try OtherCopy(on: folder).answer == "refused")
        held.removeAll()
        #expect(try OtherCopy(on: folder).answer == "taken")
    }

    /// Another database shown, and the first again: free for another copy only between the two.
    @Test func goingToAnotherDatabaseAndBack() throws {
        let first = try Folder(), second = try Folder()
        var shown = DatabaseUseLock.take(inFolder: first.path)
        shown = DatabaseUseLock.take(inFolder: second.path)
        #expect(isTaken(shown))
        let copy = try OtherCopy(on: first)
        #expect(copy.answer == "taken")
        #expect(!isTaken(DatabaseUseLock.take(inFolder: first.path)))
        copy.kill()
        shown = DatabaseUseLock.take(inFolder: first.path)
        #expect(isTaken(shown))
        #expect(try OtherCopy(on: first).answer == "refused")
        #expect(try OtherCopy(on: second).answer == "taken")
    }

    @Test func aFileOfAnotherUserStillTells() throws {
        let folder = try Folder()
        try Data("1 another-start\n".utf8).write(to: URL(fileURLWithPath: folder.file))
        let first = try OtherCopy(on: folder, signs: false)
        #expect(first.answer == "taken")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: folder.file)
        guard case .inUse(let holder) = DatabaseUseLock.take(inFolder: folder.path) else {
            Issue.record("a file that can only be read hid the process that holds it")
            return
        }
        #expect(holder == nil, "a process of another start, or another Mac, was named")
    }

    @Test func aFolderThatCannotBeWrittenInRefusesNobody() {
        guard case .unavailable(let error) = DatabaseUseLock.take(inFolder: "/nonexistent-\(UUID().uuidString)") else {
            Issue.record("a folder that is not there gave an answer")
            return
        }
        #expect(error.code == .ENOENT)
    }
}
