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
import IsiXPreferences
@testable import IsiXDatabase

@Suite struct AutoCleanupScopeTests {
    /// The list as the Sources list stores it: a folder the user chose, a data
    /// folder, a renamed one with a slash at its end, and what is no source.
    private let list: [Any] = [
        ["Path": "/Volumes/Work", "Description": "Work", "AutomaticCleanup": true, "FederatedSearch": true] as [String: Any],
        ["Path": "/Volumes/Archive", "Description": "Archive", "FederatedSearch": true] as [String: Any],
        ["Path": "/Volumes/Backup/2019/", "AutomaticCleanup": false] as [String: Any],
        ["Path": "/Users/me/Documents/IsiX Data", "Description": "Documents"],
        ["Description": "No path", "AutomaticCleanup": true] as [String: Any],
        "not a source",
    ]

    private func stored(_ list: [Any]) throws -> LocalDatabaseSources {
        try #require(PropertyListValue(list).flatMap(LocalDatabaseSources.init(propertyList:)))
    }

    private func scope(_ list: [Any], defaultDatabase: String? = "/Users/me/Documents") throws -> AutoCleanupScope {
        AutoCleanupScope(defaultDatabase: defaultDatabase, sources: try stored(list), dataFolder: dataFolder)
    }

    /// The application's rule in short: a folder holds its data folder, unless it is one.
    private func dataFolder(_ path: String) -> String? {
        if path.hasPrefix("/Volumes/Broken link") { return nil }
        if path.hasSuffix("/IsiX Data") || path.contains("/2019") { return path }
        return (path as NSString).appendingPathComponent("IsiX Data")
    }

    @Test func theDefaultDatabaseIsCleaned() throws {
        #expect(try scope(list).includes("/Users/me/Documents/IsiX Data"))
        #expect(try scope([]).includes("/Users/me/Documents/IsiX Data"))
        #expect(AutoCleanupScope(defaultDatabase: "/Users/me/Documents/", sources: nil, dataFolder: dataFolder).includes("/Users/me/Documents/IsiX Data/"))
    }

    @Test func anotherDatabaseIsCleanedOnlyOnceChosen() throws {
        let scope = try scope(list)
        #expect(scope.includes("/Volumes/Work/IsiX Data"))
        #expect(!scope.includes("/Volumes/Archive/IsiX Data"))
        #expect(!scope.includes("/Volumes/Backup/2019"))
        // Open, but in no list: a plugin or a link may open one.
        #expect(!scope.includes("/Volumes/Elsewhere/IsiX Data"))
        // On a volume where case matters it is another database.
        #expect(!scope.includes("/Volumes/work/IsiX Data"))
        #expect(!scope.includes(nil))
        #expect(!scope.includes(""))
    }

    @Test func aSlashAtTheEndChangesNothing() throws {
        let scope = try scope([["Path": "/Volumes/Work/", "AutomaticCleanup": true], ["Path": "/Volumes/Backup/2019/", "AutomaticCleanup": true]])
        for database in ["/Volumes/Work/IsiX Data", "/Volumes/Work/IsiX Data/", "/Volumes/Backup/2019", "/Volumes/Backup/2019/"] {
            #expect(scope.includes(database), "\(database)")
        }
        #expect(try !self.scope(list).includes("/Volumes/Archive/IsiX Data/"))
    }

    /// The volume of the default database is not mounted, or a link leads nowhere.
    @Test func whatCannotBeFoundIncludesNothing() throws {
        #expect(try !scope(list, defaultDatabase: nil).includes("/Volumes/Archive/IsiX Data"))
        #expect(try scope(list, defaultDatabase: nil).includes("/Volumes/Work/IsiX Data"))
        let broken = try scope([["Path": "/Volumes/Broken link", "AutomaticCleanup": true]], defaultDatabase: "/Volumes/Broken link")
        #expect(!broken.includes("/Volumes/Archive/IsiX Data"))
        #expect(!broken.includes(nil))
        #expect(broken.otherDatabases.isEmpty)
    }

    /// An import asks before each batch: only what may include the database is looked for.
    @Test func onlyTheDatabasesChosenAreLookedFor() throws {
        var lookedFor: [String] = []
        let scope = AutoCleanupScope(defaultDatabase: "/Users/me/Documents", sources: try stored(list)) { path in
            lookedFor.append(path)
            return dataFolder(path)
        }
        #expect(!scope.includes("/Volumes/Archive/IsiX Data"))
        #expect(lookedFor == ["/Users/me/Documents", "/Volumes/Work"])
    }

    @Test func theOtherDatabasesAreOfferedOnceEach() throws {
        typealias Other = AutoCleanupScope.OtherDatabase
        let twice: [Any] = list + [["Path": "/Volumes/Archive/IsiX Data", "Description": "Again", "AutomaticCleanup": true] as [String: Any]]
        #expect(try scope(list).otherDatabases == [Other(path: "/Volumes/Work", name: "Work", isCleaned: true),
                                                   Other(path: "/Volumes/Archive", name: "Archive", isCleaned: false),
                                                   Other(path: "/Volumes/Backup/2019/", name: nil, isCleaned: false)])
        // Two entries of one database: chosen in either, it is cleaned, and it says so.
        let scope = try scope(twice)
        #expect(scope.otherDatabases.map(\.isCleaned) == [true, true, false])
        #expect(scope.includes("/Volumes/Archive/IsiX Data"))
        #expect(AutoCleanupScope(defaultDatabase: nil, sources: nil, dataFolder: dataFolder).otherDatabases.isEmpty)
    }

    @Test func choosingADatabaseChangesItsEntriesOnly() throws {
        let twice: [Any] = list + [["Path": "/Volumes/Archive/IsiX Data"]]
        let chosen = try #require(try scope(twice).sources(cleaning: "/Volumes/Archive", true))
        var expected = twice
        expected[1] = ["Path": "/Volumes/Archive", "Description": "Archive", "FederatedSearch": true, "AutomaticCleanup": true] as [String: Any]
        expected[6] = ["Path": "/Volumes/Archive/IsiX Data", "AutomaticCleanup": true] as [String: Any]
        #expect(try chosen == stored(expected))

        let after = AutoCleanupScope(defaultDatabase: "/Users/me/Documents", sources: chosen, dataFolder: dataFolder)
        #expect(after.includes("/Volumes/Archive/IsiX Data"))
        #expect(!after.includes("/Volumes/Backup/2019"))
        let left = AutoCleanupScope(defaultDatabase: "/Users/me/Documents", sources: after.sources(cleaning: "/Volumes/Archive", false), dataFolder: dataFolder)
        #expect(!left.includes("/Volumes/Archive/IsiX Data"))
        #expect(left.includes("/Volumes/Work/IsiX Data"))
    }
}
