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

struct HangingProtocolPresetMenuTests {
    /// The factory presets, of which CT - Pulmonary is the last.
    private static let factory: [String: [Int]] = ["CT - Abdomen": [40, 350], "CT - Bone": [300, 1500], "CT - Brain": [50, 100],
                                                   "CT - Bone Lung": [-300, 700], "CT - Pulmonary": [-500, 1400]]

    private func menu(_ presets: [String: [Int]]) -> HangingProtocolPresetMenu {
        HangingProtocolPresetMenu(in: MemoryPreferences(["WLWW3": presets]))
    }

    private func menu(adding name: String, _ window: [Int]) -> HangingProtocolPresetMenu {
        var presets = Self.factory
        presets[name] = window
        return menu(presets)
    }

    @Test func aWindowIsShownByItsPreset() {
        let menu = menu(Self.factory)
        #expect(menu.names == ["CT - Abdomen", "CT - Bone", "CT - Bone Lung", "CT - Brain", "CT - Pulmonary"])
        #expect(menu.tag(level: 0, width: 0) == 100)
        #expect(menu.tag(level: 1, width: 1) == 101)
        #expect(menu.tag(level: -500, width: 1400) == 5)
        #expect(menu.tag(level: -600, width: 1600) == 0)
        #expect(menu.name(ofTag: 4) == "CT - Brain")
        for tag in [-1, 0, 6, 100, 101] { #expect(menu.name(ofTag: tag) == nil) }
    }

    @Test func aPresetAddedMovesNoProtocolToAnother() {
        let former = menu(Self.factory), added = menu(adding: "Angio", [300, 600])
        for (tag, name) in former.names.enumerated().map({ ($0 + 1, $1) }) {
            let carried = added.carry(tag, from: former, level: 0, width: 0)
            #expect(carried.tag == tag + 1)
            #expect(added.name(ofTag: carried.tag) == name)
            #expect(carried.preset?.level == Self.factory[name].map { Double($0[0]) })
            #expect(carried.preset?.width == Self.factory[name].map { Double($0[1]) })
        }
        for tag in [100, 101] {
            #expect(added.carry(tag, from: former, level: 0, width: 0).tag == tag)
            #expect(added.carry(tag, from: former, level: 0, width: 0).preset == nil)
        }
    }

    @Test func aPresetRemovedOrGivenAnotherWindowLeavesTheWindow() {
        let former = menu(Self.factory)
        var presets = Self.factory
        presets["CT - Brain"] = nil
        var carried = menu(presets).carry(4, from: former, level: 0, width: 0)
        #expect(carried.tag == 0)
        #expect(carried.preset?.level == 50 && carried.preset?.width == 100)
        carried = menu(adding: "CT - Brain", [35, 80]).carry(4, from: former, level: 0, width: 0)
        #expect(carried.tag == 0)
        #expect(carried.preset?.level == 50 && carried.preset?.width == 100)
        // Renamed, it is found by its window.
        presets["Head"] = [50, 100]
        carried = menu(presets).carry(4, from: former, level: 0, width: 0)
        #expect(carried.tag == 5)
    }

    @Test func aWindowOfNoPresetFindsTheOneMadeWithIt() {
        let former = menu(Self.factory)
        #expect(menu(adding: "Wide", [-600, 1600]).carry(0, from: former, level: -600, width: 1600).tag == 6)
        let kept = menu(adding: "Angio", [300, 600]).carry(0, from: former, level: -600, width: 1600)
        #expect(kept.tag == 0 && kept.preset == nil)
    }

    @Test func anEntryThatIsNoWindowIsKeptByItsName() {
        let store = MemoryPreferences(["WLWW3": ["Broken": "text", "CT": [40, 350]]])
        let former = HangingProtocolPresetMenu(in: store)
        store.set(["Angio": [300, 600], "Broken": "text", "CT": [40, 350]], forKey: "WLWW3")
        let carried = HangingProtocolPresetMenu(in: store).carry(1, from: former, level: 7, width: 9)
        #expect(carried.tag == 2 && carried.preset == nil)
    }
}
