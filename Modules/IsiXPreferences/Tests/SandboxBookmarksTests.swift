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
@testable import IsiXPreferences

@Suite struct SandboxBookmarksTests {
    private static let key = DatabasePreferences.sandboxFolderBookmarks

    /// A bookmark for each of a few files, the first of them deleted since.
    private func bookmarks() throws -> (folder: URL, deleted: String, present: String, stored: [String: Data]) {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("bookmarks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var stored: [String: Data] = [:]
        for name in ["deleted.dcm", "present.dcm"] {
            let file = folder.appendingPathComponent(name)
            try Data("synthetic".utf8).write(to: file)
            stored[file.path] = try file.bookmarkData()
        }
        let deleted = folder.appendingPathComponent("deleted.dcm")
        try FileManager.default.removeItem(at: deleted)
        return (folder, deleted.path, folder.appendingPathComponent("present.dcm").path, stored)
    }

    private func resolve(_ path: String, _ bookmark: Data) throws -> Data? {
        var stale = false
        _ = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        return nil
    }

    @Test func threeThousandBookmarksAreOneWriteAndKeepThoseThere() {
        let preferences = MemoryPreferences()
        let store = SandboxBookmarks(preferences: preferences)
        store.add(["/first": Data([1])])
        store.add(Dictionary(uniqueKeysWithValues: (0 ..< 3000).map { ("/drop/IM\($0)", Data([2])) }))
        #expect(preferences.writes == [Self.key.name, Self.key.name])
        let kept = preferences[Self.key] ?? [:]
        #expect(kept.count == 3001 && kept["/first"] == .data(Data([1])) && kept["/drop/IM2999"] == .data(Data([2])))
        store.add([:])
        #expect(preferences.writes.count == 2)
    }

    @Test func theBookmarkOfADeletedFileGoesAndTheOthersStay() throws {
        let (folder, deleted, present, stored) = try bookmarks()
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = MemoryPreferences()
        let store = SandboxBookmarks(preferences: preferences)
        store.add(stored)
        var asked: [String] = []
        store.restore { path, bookmark in
            asked.append(path)
            return try resolve(path, bookmark)
        }
        #expect(asked.sorted() == [deleted, present].sorted())
        #expect((preferences[Self.key] ?? [:]).keys.sorted() == [present])
        // Nothing to change is nothing to write.
        store.restore(resolve: resolve)
        #expect(preferences.writes.count == 2)
        // A bookmark made anew takes the place of the stale one.
        store.restore { _, _ in Data([7]) }
        #expect(preferences[Self.key] == [present: .data(Data([7]))])
    }

    @Test func theBookmarkOfAVolumeThatIsNotThereStays() throws {
        let (folder, deleted, _, stored) = try bookmarks()
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = MemoryPreferences()
        let store = SandboxBookmarks(preferences: preferences)
        store.add(stored)
        // Not mounted, and another volume mounted in the same place.
        let volumes = SandboxBookmarks.Volume.mounted()
        #expect(!volumes.isEmpty)
        for others in [[], volumes.map { SandboxBookmarks.Volume(path: $0.path, identifier: "another") }] {
            store.restore(mounted: { others }, resolve: resolve)
            #expect((preferences[Self.key] ?? [:]).count == 2)
        }
        // Nor does another failure of a bookmark take it out.
        store.restore { _, _ in throw CocoaError(.fileReadNoPermission) }
        #expect((preferences[Self.key] ?? [:]).count == 2)
        store.restore(mounted: { volumes }, resolve: resolve)
        #expect((preferences[Self.key] ?? [:])[deleted] == nil)
    }

    @Test func aVolumeThatIsMountedGivesBackOnlyWhatIsOnItAndNotYetActive() {
        let preferences = MemoryPreferences()
        let store = SandboxBookmarks(preferences: preferences)
        let paths = ["/Volumes/Exams", "/Volumes/Exams/IsiX", "/Volumes/Exams/linked/1.dcm", "/Volumes/Exams 2/IsiX", "/Volumes/Exam", "/Users/one/IsiX"]
        store.add(Dictionary(uniqueKeysWithValues: paths.map { ($0, Data([1])) }))
        func asked(_ volume: String?, except active: Set<String> = []) -> [String] {
            var asked: [String] = []
            store.restore(under: volume, except: active) { path, _ in
                asked.append(path)
                return nil
            }
            return asked.sorted()
        }
        #expect(asked("/Volumes/Exams") == Array(paths[0 ... 2]))
        #expect(asked("/Volumes/Exams", except: ["/Volumes/Exams/IsiX", "/Volumes/Exam"]) == ["/Volumes/Exams", "/Volumes/Exams/linked/1.dcm"])
        #expect(asked("/Volumes/USB").isEmpty)
        #expect(asked(nil, except: ["/Users/one/IsiX"]).count == 5)
        // The others stay kept, and nothing is written.
        #expect(preferences[Self.key]?.count == paths.count && preferences.writes.count == 1)
    }

    /// As a bookmark with a security scope does for a file of the user's home
    /// folder, and one of another signature for a file that is there.
    @Test func theBookmarkOfADeletedFileThatFailsAsDamagedGoesToo() throws {
        let (folder, _, present, stored) = try bookmarks()
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = MemoryPreferences()
        let store = SandboxBookmarks(preferences: preferences)
        store.add(stored)
        store.restore(mounted: { [] }) { _, _ in throw CocoaError(.fileReadCorruptFile) }
        #expect((preferences[Self.key] ?? [:]).count == 2)
        store.restore { _, _ in throw CocoaError(.fileReadCorruptFile) }
        #expect((preferences[Self.key] ?? [:]).keys.sorted() == [present])
        // One that is no bookmark at all says nothing about its file.
        store.add(["/gone.dcm": Data([1])])
        store.restore { _, _ in throw CocoaError(.fileReadCorruptFile) }
        #expect((preferences[Self.key] ?? [:]).count == 2)
    }

    @Test func onlyTheDatabaseInUseIsWorthMountingItsVolume() {
        let store = SandboxBookmarks(preferences: MemoryPreferences(["DEFAULT_DATABASELOCATION": 1, "DEFAULT_DATABASELOCATIONURL": "/Volumes/Exams/IsiX"]))
        #expect(store.leadsToDatabase("/Volumes/Exams") && store.leadsToDatabase("/Volumes/Exams/IsiX"))
        #expect(!store.leadsToDatabase("/Volumes/Exam") && !store.leadsToDatabase("/Volumes/Exams/IsiX/DATABASE.noindex/1.dcm") && !store.leadsToDatabase("/Volumes/USB"))
        #expect(!SandboxBookmarks(preferences: MemoryPreferences()).leadsToDatabase("/Volumes/Exams"))
    }
}
