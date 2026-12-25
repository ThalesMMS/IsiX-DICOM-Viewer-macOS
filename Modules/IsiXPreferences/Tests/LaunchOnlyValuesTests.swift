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

// With the tests of TemporaryPreference, one at a time: the values of a launch
// are the argument domain of the process, which those exchange too.
extension TemporaryPreferenceTests {
    @Suite struct LaunchOnlyValuesTests {
        /// A location that cannot be reached gives way to Documents for this launch
        /// alone, whether it was stored or given at the launch: the next launch, with
        /// the disk back, opens it. A location chosen meanwhile holds at once.
        @Test func documentsStandInForALocationOutOfReach() throws {
            let suite = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("IsiXPreferencesTests.launch.\(UUID().uuidString)").path
            let defaults = try #require(UserDefaults(suiteName: suite))
            let launch = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            defer {
                defaults.setVolatileDomain(launch, forName: UserDefaults.argumentDomain)
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(atPath: suite + ".plist")
            }
            let kept: [String: Any] = ["DEFAULT_DATABASELOCATION": 1, "DEFAULT_DATABASELOCATIONURL": "/Volumes/Gone",
                                       "DATABASELOCATION": 1, "DATABASELOCATIONURL": "/Volumes/Gone",
                                       "eraseEntireDBAtStartup": true]
            func stored() -> NSDictionary { (defaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary }
            let names = ["DATABASELOCATION", "DEFAULT_DATABASELOCATION"]

            // The location is the user's own, or the launch was given one of the pairs or both.
            for given: Set<String> in [[], ["DATABASELOCATION", "DATABASELOCATIONURL"], ["DEFAULT_DATABASELOCATION", "DEFAULT_DATABASELOCATIONURL"],
                                       ["DEFAULT_DATABASELOCATION", "DEFAULT_DATABASELOCATIONURL", "DATABASELOCATION", "DATABASELOCATIONURL",
                                        "eraseEntireDBAtStartup"]] {
                defaults.setPersistentDomain(kept, forName: suite)
                defaults.setVolatileDomain(launch.merging(kept.filter { given.contains($0.key) }) { $1 }, forName: UserDefaults.argumentDomain)
                let values = LaunchOnlyValues(in: defaults)
                values.lend(LaunchPreferenceMigrations.fallBackToDocumentsDatabase())
                #expect(defaults[DatabasePreferences.location].mode == 0 && defaults[DatabasePreferences.defaultLocation].mode == 0, "given \(given.sorted())")
                #expect(stored() == kept as NSDictionary, "given \(given.sorted())")
                // The database in Documents is not the one whose erasing was accepted.
                #expect(!defaults[DatabasePreferences.erasesEntireDatabaseAtStartup], "given \(given.sorted())")
                // The database window copies the default location as it is made.
                values.give(LaunchPreferenceMigrations.copyDefaultDatabaseLocation(in: defaults))
                #expect(stored() == kept as NSDictionary, "given \(given.sorted())")

                // A choice in the settings: what the launch was given goes on hiding it, Documents does not.
                values.takeBack(names)
                defaults.set(.folder("/Users/me/Chosen"), for: DatabasePreferences.defaultLocation)
                values.give(LaunchPreferenceMigrations.copyDefaultDatabaseLocation(in: defaults))
                #expect(stored()["DEFAULT_DATABASELOCATIONURL"] as? String == "/Users/me/Chosen")
                #expect(!defaults[DatabasePreferences.erasesEntireDatabaseAtStartup] && stored()["eraseEntireDBAtStartup"] as? Bool == true)
                if given.isEmpty {
                    #expect(defaults[DatabasePreferences.location] == .folder("/Users/me/Chosen"))
                    #expect(stored()["DATABASELOCATION"] as? Int == 1 && stored()["DATABASELOCATIONURL"] as? String == "/Users/me/Chosen")
                } else {
                    #expect(names.filter(given.contains).allSatisfy { defaults.integer(forKey: $0) == 0 }, "given \(given.sorted())")
                }
            }
        }
    }
}
