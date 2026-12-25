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

struct MenuShortcutRulesTests {
    private let command = MenuShortcut.command, shift = MenuShortcut.shift, option = MenuShortcut.option

    private func keys(_ key: String, _ flags: UInt) -> MenuShortcut { MenuShortcut(keyEquivalent: key, modifierFlags: flags) }

    private func conflict(_ shortcut: MenuShortcut, to id: String = "plugin.new", assignments: [String: MenuShortcut] = [:],
                          existing: Set<String>? = nil, occupied: [OccupiedMenuShortcut] = [], hotKeys: [String] = []) -> MenuShortcutConflict? {
        MenuShortcutRules.conflict(assigning: shortcut, toCommand: id, assignments: assignments,
                                   existing: existing ?? Set(assignments.keys), occupied: occupied, viewerHotKeys: hotKeys)
    }

    /// Every assigned command exists unless `existing` says which do.
    private func decision(_ suggested: MenuShortcut, for id: String = "isixplugin.org.example.run", offered: [String: String] = [:],
                          assignments: [String: MenuShortcut] = [:], existing: Set<String>? = nil,
                          occupied: [OccupiedMenuShortcut] = [], hotKeys: [String] = []) -> SuggestedShortcutDecision {
        MenuShortcutRules.decision(suggesting: suggested, forCommand: id, offered: offered, assignments: assignments,
                                   existing: existing ?? Set(assignments.keys), occupied: occupied, viewerHotKeys: hotKeys)
    }

    @Test func theKeyboardTellsShortcutsApartByCharacterAndTheFourModifiers() {
        // A capital letter is the letter with Shift, as a menu item reads it.
        #expect(keys("K", command).signature == keys("k", command | shift).signature)
        #expect(keys("k", command).signature != keys("k", command | shift).signature)
        // Caps lock, the function key and the keypad are not part of a shortcut.
        #expect(keys("k", command | (1 << 16) | (1 << 23)).signature == keys("k", command).signature)
        #expect(keys("", command).signature == nil)
        #expect(keys("kz", command).signature == keys("k", command).signature)
    }

    @Test func aKeyAnotherCommandWasGivenIsTaken() {
        let assignments = ["reconstruction.vr": keys("k", command | shift), "plugin.Other.Run": keys("j", command)]
        #expect(conflict(keys("K", command), assignments: assignments) == .assignment(commandID: "reconstruction.vr"))
        #expect(conflict(keys("j", command), assignments: assignments) == .assignment(commandID: "plugin.Other.Run"))
        // The command's own shortcut is not a conflict with itself.
        #expect(conflict(keys("j", command), to: "plugin.Other.Run", assignments: assignments) == nil)
        #expect(conflict(keys("l", command), assignments: assignments) == nil)
    }

    @Test func aKeyOfTheMenusIsTaken() {
        let occupied = [OccupiedMenuShortcut(title: "Quit", shortcut: keys("q", command)),
                        OccupiedMenuShortcut(title: "Mine", shortcut: keys("m", command), commandID: "plugin.new")]
        #expect(conflict(keys("q", command), occupied: occupied) == .menu(title: "Quit", commandID: nil))
        #expect(conflict(keys("q", command | option), occupied: occupied) == nil)
        // The item of the command itself shows the shortcut it has now.
        #expect(conflict(keys("m", command), occupied: occupied) == nil)
        #expect(conflict(keys("m", command), to: "plugin.else", occupied: occupied) == .menu(title: "Mine", commandID: "plugin.new"))
    }

    @Test func aHotKeyOfTheViewerIsTakenOnlyWithoutAMenuModifier() {
        #expect(conflict(keys("w", 0), hotKeys: ["w", "z"]) == .hotKey("w"))
        #expect(conflict(keys("W", 0), hotKeys: ["w"]) == nil)
        #expect(conflict(keys("w", shift), hotKeys: ["W"]) == .hotKey("W"))
        #expect(conflict(keys("w", command), hotKeys: ["w"]) == nil)
    }

    @Test func aSuggestedShortcutThatIsFreeIsAssigned() {
        // Shift alone gets Command, and is then no hot key of the viewer.
        #expect(decision(keys("k", shift), hotKeys: ["k"]) == .assign)
        #expect(keys("k", shift).withMenuModifier == keys("k", shift | command))
        #expect(keys("k", option).withMenuModifier == keys("k", option))
    }

    @Test func aSuggestedShortcutSomethingElseHasIsRefused() {
        let taken = decision(keys("q", command), occupied: [OccupiedMenuShortcut(title: "Quit", shortcut: keys("q", command))])
        #expect(taken == .refuse(.menu(title: "Quit", commandID: nil)))
        let assigned = decision(keys("k", command), assignments: ["reconstruction.mip": keys("k", command)])
        #expect(assigned == .refuse(.assignment(commandID: "reconstruction.mip")))
    }

    @Test func aSuggestionIsOfferedOnceAndTheUsersChoiceStands() {
        let id = "isixplugin.org.example.run"
        let suggested = keys("k", command)
        let record = MenuShortcutRules.offerRecord(of: suggested)
        // Offered before: assigned then and removed by the user since, or refused then.
        #expect(decision(suggested, for: id, offered: [id: record]) == .leave)
        // The user gave the command a shortcut before the plugin suggested one.
        #expect(decision(suggested, for: id, assignments: [id: keys("j", command)]) == .leave)
        // A later version of the plugin suggests other keys: offered once more.
        #expect(decision(keys("l", command), for: id, offered: [id: record]) == .assign)
        // The same keys written another way are the same offer.
        #expect(MenuShortcutRules.offerRecord(of: keys("K", 0)) == MenuShortcutRules.offerRecord(of: keys("k", command | shift)))
        #expect(decision(keys("", command), for: id) == .leave)
    }

    @Test func theKeysOfACommandThatIsGoneAreFree() {
        let assignments = ["plugin.Gone.Do It": keys("j", command), "plugin.Gone.Other": keys("l", command),
                           "reconstruction.mip": keys("k", command)]
        let existing: Set<String> = ["reconstruction.mip", "reconstruction.3dMPR"]
        #expect(conflict(keys("j", command), to: "reconstruction.3dMPR", assignments: assignments, existing: existing) == nil)
        #expect(decision(keys("j", command), assignments: assignments, existing: existing) == .assign)
        // The one whose keys are given goes, the other waits for its plugin.
        #expect(MenuShortcutRules.leftBehind(withKeysOf: keys("j", command), givenTo: "reconstruction.3dMPR",
                                             assignments: assignments, existing: existing) == ["plugin.Gone.Do It"])
        // A command that exists keeps its keys, and is never left behind; nor is the command given them.
        #expect(conflict(keys("k", command), to: "reconstruction.3dMPR", assignments: assignments, existing: existing)
                == .assignment(commandID: "reconstruction.mip"))
        #expect(decision(keys("k", command), assignments: assignments, existing: existing)
                == .refuse(.assignment(commandID: "reconstruction.mip")))
        #expect(MenuShortcutRules.leftBehind(withKeysOf: keys("k", command), givenTo: "reconstruction.3dMPR",
                                             assignments: assignments, existing: existing).isEmpty)
        #expect(MenuShortcutRules.leftBehind(withKeysOf: keys("j", command), givenTo: "plugin.Gone.Do It",
                                             assignments: assignments, existing: existing).isEmpty)
    }
}
