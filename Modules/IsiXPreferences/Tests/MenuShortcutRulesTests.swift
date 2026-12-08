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
                          occupied: [OccupiedMenuShortcut] = [], hotKeys: [String] = []) -> MenuShortcutConflict? {
        MenuShortcutRules.conflict(assigning: shortcut, toCommand: id, assignments: assignments, occupied: occupied,
                                   viewerHotKeys: hotKeys)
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
        let decision = MenuShortcutRules.decision(suggesting: keys("k", shift), forCommand: "isixplugin.org.example.run",
                                                  offered: [:], assignments: [:], occupied: [], viewerHotKeys: ["k"])
        // Shift alone gets Command, and is then no hot key of the viewer.
        #expect(decision == .assign)
        #expect(keys("k", shift).withMenuModifier == keys("k", shift | command))
        #expect(keys("k", option).withMenuModifier == keys("k", option))
    }

    @Test func aSuggestedShortcutSomethingElseHasIsRefused() {
        let taken = MenuShortcutRules.decision(suggesting: keys("q", command), forCommand: "isixplugin.org.example.run",
                                               offered: [:], assignments: [:],
                                               occupied: [OccupiedMenuShortcut(title: "Quit", shortcut: keys("q", command))],
                                               viewerHotKeys: [])
        #expect(taken == .refuse(.menu(title: "Quit", commandID: nil)))
        let assigned = MenuShortcutRules.decision(suggesting: keys("k", command), forCommand: "isixplugin.org.example.run",
                                                  offered: [:], assignments: ["reconstruction.mip": keys("k", command)],
                                                  occupied: [], viewerHotKeys: [])
        #expect(assigned == .refuse(.assignment(commandID: "reconstruction.mip")))
    }

    @Test func aSuggestionIsOfferedOnceAndTheUsersChoiceStands() {
        let id = "isixplugin.org.example.run"
        let suggested = keys("k", command)
        let record = MenuShortcutRules.offerRecord(of: suggested)
        // Offered before: assigned then and removed by the user since, or refused then.
        #expect(MenuShortcutRules.decision(suggesting: suggested, forCommand: id, offered: [id: record], assignments: [:],
                                           occupied: [], viewerHotKeys: []) == .leave)
        // The user gave the command a shortcut before the plugin suggested one.
        #expect(MenuShortcutRules.decision(suggesting: suggested, forCommand: id, offered: [:],
                                           assignments: [id: keys("j", command)], occupied: [], viewerHotKeys: []) == .leave)
        // A later version of the plugin suggests other keys: offered once more.
        #expect(MenuShortcutRules.decision(suggesting: keys("l", command), forCommand: id, offered: [id: record], assignments: [:],
                                           occupied: [], viewerHotKeys: []) == .assign)
        // The same keys written another way are the same offer.
        #expect(MenuShortcutRules.offerRecord(of: keys("K", 0)) == MenuShortcutRules.offerRecord(of: keys("k", command | shift)))
        #expect(MenuShortcutRules.decision(suggesting: keys("", command), forCommand: id, offered: [:], assignments: [:],
                                           occupied: [], viewerHotKeys: []) == .leave)
    }
}
