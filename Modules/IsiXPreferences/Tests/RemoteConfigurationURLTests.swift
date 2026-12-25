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

@Suite struct RemoteConfigurationURLTests {
    @Test func onlyAnEncryptedAddressOrALocalFileIsRead() {
        #expect(RemoteConfigurationURL.isAcceptable(URL(string: "https://example.org/preferences.plist")))
        #expect(RemoteConfigurationURL.isAcceptable(URL(string: "HTTPS://example.org/preferences.plist")))
        #expect(RemoteConfigurationURL.isAcceptable(URL(fileURLWithPath: "/tmp/preferences.plist")))
        #expect(!RemoteConfigurationURL.isAcceptable(URL(string: "http://example.org/preferences.plist")))
        #expect(!RemoteConfigurationURL.isAcceptable(URL(string: "ftp://example.org/preferences.plist")))
        #expect(!RemoteConfigurationURL.isAcceptable(URL(string: "example.org/preferences.plist")))
        #expect(!RemoteConfigurationURL.isAcceptable(nil))
        #expect(!RemoteConfigurationURL.isAcceptable(URL(string: "https:///missing-host")))
    }

    @Test func manualLocationsValidateEveryRowBeforeReplacingTheList() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = [["AETitle": "TEST"]]
        try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0).write(to: file)
        let loaded = try await RemoteConfigurationURL.locations(from: file)
        #expect(loaded == [["AETitle": .string("TEST")]])
        try PropertyListSerialization.data(fromPropertyList: [rows[0], "not a row"] as [Any], format: .xml, options: 0).write(to: file)
        await #expect(throws: CocoaError.self) { try await RemoteConfigurationURL.locations(from: file) }
        await #expect(throws: URLError.self) {
            try await RemoteConfigurationURL.locations(from: URL(string: "http://example.invalid/nodes")!)
        }
    }

    @Test func aChosenFileIsAListOfWholeRowsOrIsRefused() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func load(_ content: Any, _ keys: [String]) throws -> [[String: PropertyListValue]] {
            try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0).write(to: file)
            return try RemoteConfigurationURL.locations(fromFile: file, requiring: keys)
        }
        let nodeKeys = ["Address", "AETitle", "Port"]
        let node: [String: Any] = ["Address": "10.0.0.4", "AETitle": "PACS", "Port": 104, "Send": true, "Description": "Main"]
        let typed: [String: Any] = ["Address": "10.0.0.5", "AETitle": "OTHER", "Port": "11112"]
        #expect(try load([node, typed], nodeKeys) == [node, typed].map { try #require(PropertyListValue.dictionary($0)) })
        #expect(try load([["Address": "10.0.0.6"]], ["Address"]) == [["Address": .string("10.0.0.6")]])
        #expect(try load([Any](), nodeKeys).isEmpty)

        // The file of General, a list of texts, and lists of something else.
        for keys in [nodeKeys, ["Address"]] {
            for wrong in [["AETITLE": "PACS"], ["one", "two"], [node, "one"], [["Path": "/tmp"]], [node, ["Description": "x"]],
                          [["Address": ["a"], "AETitle": "A", "Port": 1]]] as [Any] {
                #expect(throws: CocoaError.self, "\(wrong)") { try load(wrong, keys) }
            }
        }
        #expect(throws: CocoaError.self) { try load([["Address": "10.0.0.6"]], nodeKeys) }
        try Data("not a property list".utf8).write(to: file)
        #expect(throws: (any Error).self) { try RemoteConfigurationURL.locations(fromFile: file, requiring: []) }
        try FileManager.default.removeItem(at: file)
        #expect(throws: (any Error).self) { try RemoteConfigurationURL.locations(fromFile: file, requiring: []) }
    }

    @Test func exportAndLegacyImportKeepSystemSettingsAndDatabaseLocal() throws {
        let domain = "test.transfer." + UUID().uuidString
        let suite = try #require(UserDefaults(suiteName: domain))
        defer { suite.removePersistentDomain(forName: domain) }
        suite.register(defaults: ["notStored": true])
        let local: [String: Any] = [
            "AppleLanguages": ["pt-BR"], "AppleLocale": "pt_BR", "NSMeasurementUnit": "Centimeters",
            "NSInitialToolTipDelay": 200, "NSWindowsSetFrameAnimate": true,
            "DATABASELOCATION": 1, "DATABASELOCATIONURL": "/tmp/db", "DEFAULT_DATABASELOCATION": 1,
            "DEFAULT_DATABASELOCATIONURL": "/tmp/db", "localDatabasePaths": ["/tmp/db"],
            "DefaultDatabasePath": "/tmp/db", "WebPortalDatabasePath": "/tmp/db/users.sql",
            "DatabasesWithFractionalTimeDatesRepaired": ["/tmp/db/Database.sql"],
            "SandboxFolderBookmarks": ["path": Data([1])], "eraseEntireDBAtStartup": false,
            // What this Mac did or measured.
            "lastNotificationsDate": "788918400.000000", "FRFeedbackReporter.lastCrashCheckDate": Date(timeIntervalSinceReferenceDate: 1),
            "studyListNotOpenedCountingStart": 788918400.0, "SkippedUpdateBuild": "100", "STARTCOUNT": 7, "timeZone": -10800,
            "VRAMAmount": 4096, "LinkSchemePreviousHandlers": ["horos": "/Applications/Viewer.app"],
            "is12bitPluginAvailable": false, "OSIEnvironmentActivated": false, "LP64bit": true,
            // The patients searched for on this Mac.
            "LastQueryPatientName": ["TEST^ONE", "TEST^TWO"], "LastQueryPatientID": ["ID1"], "LastQueryPatientAccessionNumber": ["A1"],
            "LastQueryPatientStudyDescription": ["CHEST"], "LastQueryReferingPhysician": ["TEST^PHYSICIAN"],
            "LastQueryPatientComments": ["comment"], "LastQueryInstitutionName": ["TEST"], "LastCustomField": ["value"],
            "xml meta data search": ["TEST^ONE"], "XMLSearchSaveName": ["TEST^ONE"],
            "savedDICOMQuerySettings": ["searchFieldName": "TEST^ONE", "searchFieldID": "ID1"]
        ]
        // The settings of the portal are carried, unlike its last check, and so are the queries the user saved.
        let carried: [String: Any] = [
            "QRPresets": ["Preset": ["searchFieldName": "TEST"]], "savedAutoDICOMQuerySettingsArray": [["instanceName": "Auto"]],
            "httpWebServerPort": 3333, "webPortalMailServerHost": "mail.example.org", "notificationsEmailsInterval": 5
        ]
        suite.setPersistentDomain(local.merging(carried) { _, new in new }.merging(["AETITLE": "TEST", "AEPORT": "11112"]) { _, new in new },
                                  forName: domain)
        let exported = PreferenceTransfer.export(from: suite, domain: domain, registered: ["AEPORT": "11112", "STARTCOUNT": "1"])
        #expect(carried.allSatisfy { ($0.value as AnyObject).isEqual(exported[$0.key]) })
        #expect(exported.count == 2 + carried.count && exported["AETITLE"] as? String == "TEST"
                && exported[PreferenceTransfer.atDefaultKey] as? [String] == ["AEPORT"])
        suite.removeObject(forKey: "AETITLE")
        PreferenceTransfer.apply(exported, to: suite)
        #expect(suite.string(forKey: "AETITLE") == "TEST")
        var legacy = local.mapValues { _ in "foreign" }
        legacy["AETITLE"] = "NEW"
        PreferenceTransfer.apply(legacy, to: suite)
        #expect(suite.string(forKey: "AETITLE") == "NEW")
        let current = try #require(suite.persistentDomain(forName: domain))
        for (key, original) in local {
            #expect((original as AnyObject).isEqual(current[key]))
        }
    }

    @Test func aSavedDefaultComesBackOnlyWhenTheUserReplacesTheSettings() throws {
        let domain = "test.transfer." + UUID().uuidString
        let suite = try #require(UserDefaults(suiteName: domain))
        defer { suite.removePersistentDomain(forName: domain) }
        let registered: [String: Any] = [
            "ROILengthUnit": "0", "ScaleToFitOnOpen": "1", "SERIESORDER": "0", "AETITLE": "SOURCE", "MAX3DTEXTURE": "512",
            "MAX3DTEXTURESHADING": "256", "MACAPPSTORE": "0", "DATABASELOCATION": "0", "ListenerQueryScope": "0", "LinkSchemeSupport": "0"
        ]
        // One setting never changed, one changed and put back, one changed.
        suite.setPersistentDomain(["ScaleToFitOnOpen": "1", "SERIESORDER": 1], forName: domain)
        let saved = PreferenceTransfer.export(from: suite, domain: domain, registered: registered)
        #expect(saved["SERIESORDER"] as? Int == 1 && saved.count == 2)
        #expect(saved[PreferenceTransfer.atDefaultKey] as? [String]
                == ["LinkSchemeSupport", "ListenerQueryScope", "ROILengthUnit", "ScaleToFitOnOpen"])

        // Another state of the settings, with what has no default and what belongs to this Mac.
        let changed: [String: Any] = [
            "ROILengthUnit": 2, "ScaleToFitOnOpen": false, "SERIESORDER": 0, "AETITLE": "HERE", "MAX3DTEXTURE": "128",
            "MAX3DTEXTURESHADING": "64", "MACAPPSTORE": "1", "DATABASELOCATION": 1, "ListenerQueryScope": 2, "LinkSchemeSupport": true,
            "aPluginSetting": "kept"
        ]
        func apply(_ file: [String: Any], restoring: Bool) throws -> [String: Any] {
            suite.setPersistentDomain(changed, forName: domain)
            PreferenceTransfer.apply(file, to: suite, restoringDefaults: restoring ? registered : nil)
            return try #require(suite.persistentDomain(forName: domain))
        }
        // The names a file lists are not trusted beyond the settings of the application.
        var forged = saved
        forged[PreferenceTransfer.atDefaultKey] = (saved[PreferenceTransfer.atDefaultKey] as? [String] ?? [])
            + ["AETITLE", "MAX3DTEXTURE", "MAX3DTEXTURESHADING", "MACAPPSTORE", "DATABASELOCATION", "aPluginSetting"]
        for file in [saved, forged] {
            var expected = changed.merging(["SERIESORDER": 1]) { _, new in new }
            // Stored, not removed: a launch that finds none opens them to any address.
            expected["ListenerQueryScope"] = "0"
            expected["LinkSchemeSupport"] = "0"
            expected["ROILengthUnit"] = nil
            expected["ScaleToFitOnOpen"] = nil
            #expect(try apply(file, restoring: true) as NSDictionary == expected as NSDictionary)
        }

        // The sync of each launch, and a file without the names, only add.
        let added = changed.merging(["SERIESORDER": 1]) { _, new in new } as NSDictionary
        #expect(try apply(saved, restoring: false) as NSDictionary == added)
        #expect(try apply(["SERIESORDER": 1], restoring: true) as NSDictionary == added)
    }

    @Test func followUpRecordsAreNotSettings() throws {
        let domain = "test.transfer." + UUID().uuidString
        let suite = try #require(UserDefaults(suiteName: domain))
        defer { suite.removePersistentDomain(forName: domain) }
        let records = ["IsiX.FollowUp.v1.a/b=", "IsiX.CTResponse.v1.c+d="]
        for key in records { suite.set(Data([1]), forKey: key) }
        suite.set("TEST", forKey: "AETITLE")
        #expect(PreferenceTransfer.export(from: suite, domain: domain, registered: [:]) as? [String: String] == ["AETITLE": "TEST"])
        var older = Dictionary(uniqueKeysWithValues: records.map { ($0, Data([2]) as Any) })
        older["IsiX.FollowUp.v1.another"] = Data([2])
        older["AETITLE"] = "NEW"
        PreferenceTransfer.apply(older, to: suite)
        #expect(suite.string(forKey: "AETITLE") == "NEW")
        PreferenceTransfer.reset(suite)
        let left = try #require(suite.persistentDomain(forName: domain))
        #expect(left as? [String: Data] == Dictionary(uniqueKeysWithValues: records.map { ($0, Data([1])) }))
    }
}
