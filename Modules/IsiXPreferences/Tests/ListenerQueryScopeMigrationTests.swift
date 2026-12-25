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

// What the first launch that has the choice of whose queries the DICOM
// listener answers stores, from the user's own preferences.

@Suite struct ListenerQueryScopeMigrationTests {
    @Test func aNewInstallationAnswersTheNodesOfLocations() {
        #expect(ListenerQueryScopeMigration.scope(toStoreIn: [:]) == .registeredNodes)
        // What an administrator, or macOS, may store before the first launch.
        #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["AETITLE": "READING1", "AEPORT": "104", "NSWindow Frame Main": "0 0 1 1"])
                == .registeredNodes)
    }

    @Test func anInstallationFromBeforeKeepsAnsweringAnyAddress() {
        // Each launch of an earlier version, and of Horos, whose preferences come over, stored these two.
        #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["UndoQueueSize": 20, "STARTCOUNT": 7]) == .anyAddress)
        #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["UndoQueueSize": 20]) == .anyAddress)
        #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["STARTCOUNT": "7"]) == .anyAddress)
    }

    @Test func aLaunchLeavesTheMarkTheNextOneReads() {
        let store = MemoryPreferences()
        LaunchPreferenceMigrations.applyFixedValues(in: store)
        #expect(store.object(forKey: "UndoQueueSize") != nil)
        _ = LaunchPreferenceMigrations.countLaunch(in: store)
        #expect(store.object(forKey: "STARTCOUNT") != nil)
    }

    @Test func nothingIsStoredOnceAChoiceIs() {
        // Neither the choice of the user, nor the one the first launch stored for a new installation.
        for choice: Any in [0, 1, 2, "0"] {
            #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["ListenerQueryScope": choice, "UndoQueueSize": 20, "STARTCOUNT": 7]) == nil)
            #expect(ListenerQueryScopeMigration.scope(toStoreIn: ["ListenerQueryScope": choice]) == nil)
        }
    }

    @Test func theRegisteredChoiceIsTheNodesOfLocations() {
        let factory = DefaultPreferences.defaults(in: testEnvironment) as? [String: Any] ?? [:]
        #expect(factory["ListenerQueryScope"].map { "\($0)" } == "0")
        #expect(ListenerQueryScope(stored: 0) == .registeredNodes && ListenerQueryScope(stored: 1) == .localNetwork
                && ListenerQueryScope(stored: 2) == .anyAddress)
        // A number no choice has opens nothing.
        #expect(ListenerQueryScope(stored: 3) == .registeredNodes && ListenerQueryScope(stored: -1) == .registeredNodes)
    }
}
