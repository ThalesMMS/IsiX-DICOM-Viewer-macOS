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

/// The keys of a menu command: a character and the modifier keys held with it.
public struct MenuShortcut: Hashable, Sendable {
    /// The modifier keys, with the values the events of the system give them.
    public static let shift: UInt = 1 << 17
    public static let control: UInt = 1 << 18
    public static let option: UInt = 1 << 19
    public static let command: UInt = 1 << 20
    public static let modifierMask: UInt = shift | control | option | command

    /// The character, as a menu item keeps it: a capital letter means Shift.
    public var keyEquivalent: String
    public var modifierFlags: UInt

    public init(keyEquivalent: String, modifierFlags: UInt) {
        self.keyEquivalent = keyEquivalent
        self.modifierFlags = modifierFlags
    }

    /// Whether Command, Option or Control is held: a key with none of them
    /// is a key the viewer may read as a hot key.
    public var hasMenuModifier: Bool {
        (modifierFlags & (Self.command | Self.option | Self.control)) != 0
    }

    /// The shortcut as the keyboard tells it apart from another: the first
    /// character in lower case, with Shift for a capital letter, and the four
    /// modifier keys alone. Nil when there is no character.
    public var signature: MenuShortcut? {
        guard let first = keyEquivalent.first else { return nil }
        var flags = modifierFlags & Self.modifierMask
        if first.isLetter, first.isUppercase { flags |= Self.shift }
        return MenuShortcut(keyEquivalent: String(first).lowercased(), modifierFlags: flags)
    }

    /// A shortcut with none of Command, Option and Control gets Command, as
    /// the panel of the shortcuts gives it to a letter typed alone.
    public var withMenuModifier: MenuShortcut {
        var flags = modifierFlags & Self.modifierMask
        if (flags & (Self.command | Self.option | Self.control)) == 0 { flags |= Self.command }
        return MenuShortcut(keyEquivalent: keyEquivalent, modifierFlags: flags)
    }
}

/// A menu item that has a shortcut already.
public struct OccupiedMenuShortcut: Equatable, Sendable {
    public var title: String
    public var shortcut: MenuShortcut
    /// The command of the item, when it is one whose shortcut the user assigns.
    public var commandID: String?

    public init(title: String, shortcut: MenuShortcut, commandID: String? = nil) {
        self.title = title
        self.shortcut = shortcut
        self.commandID = commandID
    }
}

/// What has the keys a shortcut asks for.
public enum MenuShortcutConflict: Equatable, Sendable {
    /// Another command the user gave these keys to.
    case assignment(commandID: String)
    /// An item of the menus, by its title; its command when it has one.
    case menu(title: String, commandID: String?)
    /// A hot key of the viewer.
    case hotKey(String)
}

/// What becomes of the shortcut a command suggests for itself.
public enum SuggestedShortcutDecision: Equatable, Sendable {
    /// It was offered before, or the user gave the command a shortcut
    /// already: whatever the user made of it stands.
    case leave
    /// The keys are free: they become the command's shortcut.
    case assign
    /// The keys are taken: the command stays without a shortcut.
    case refuse(MenuShortcutConflict)
}

/// The shortcuts the user assigns to menu commands: who has a key already,
/// and what becomes of a shortcut a command suggests for itself.
///
/// The assignment of a command that does not exist, of a plugin that was
/// removed or that renamed its command, is kept: a plugin that comes back
/// finds its shortcut. It holds its keys against nobody, since no list shows
/// it and the user could not clear it: whoever is given the keys takes them,
/// and the assignment goes (`leftBehind`).
public enum MenuShortcutRules {
    /// The key a shortcut can have of the `characters` a key press gave, or
    /// nil: a letter, a digit or a symbol of ASCII. Shift-Tab, the Enter of
    /// the keypad and Delete give control characters, which a menu shows as
    /// nothing, and the arrows and function keys give characters beyond ASCII.
    public static func typedKey(_ characters: String?) -> String? {
        guard let first = characters?.first, let code = first.asciiValue, (0x21...0x7E).contains(code) else { return nil }
        return String(first)
    }

    /// What has the keys of `shortcut` other than the command `commandID`:
    /// the assignment of another of the `existing` commands, then an item of
    /// the menus, then, for a key with none of Command, Option and Control, a
    /// hot key of the viewer. Nil when the keys are free, and for a shortcut
    /// with no character.
    public static func conflict(assigning shortcut: MenuShortcut, toCommand commandID: String,
                                assignments: [String: MenuShortcut], existing: Set<String>, occupied: [OccupiedMenuShortcut],
                                viewerHotKeys: [String]) -> MenuShortcutConflict? {
        guard let signature = shortcut.signature else { return nil }
        // By name, so that of two commands with the keys the same one is told each time.
        for otherID in assignments.keys.sorted() where otherID != commandID && existing.contains(otherID) {
            if assignments[otherID]?.signature == signature { return .assignment(commandID: otherID) }
        }
        for item in occupied where item.commandID != commandID {
            if item.shortcut.signature == signature { return .menu(title: item.title, commandID: item.commandID) }
        }
        if !signature.hasMenuModifier {
            for key in viewerHotKeys.sorted() where MenuShortcut(keyEquivalent: key, modifierFlags: 0).signature == signature {
                return .hotKey(key)
            }
        }
        return nil
    }

    /// The commands that have the keys of `shortcut` in `assignments` and are
    /// not among the `existing` ones: their assignments are removed when the
    /// keys are given to the command `commandID`.
    public static func leftBehind(withKeysOf shortcut: MenuShortcut, givenTo commandID: String,
                                  assignments: [String: MenuShortcut], existing: Set<String>) -> [String] {
        guard let signature = shortcut.signature else { return [] }
        return assignments.filter { $0.key != commandID && !existing.contains($0.key) && $0.value.signature == signature }.keys.sorted()
    }

    /// How the offer of a suggested shortcut is remembered: the keys it
    /// asked for. A command that later suggests other keys is offered them once.
    public static func offerRecord(of suggested: MenuShortcut) -> String {
        let signature = suggested.withMenuModifier.signature ?? suggested
        return "\(signature.modifierFlags):\(signature.keyEquivalent)"
    }

    /// What becomes of the shortcut the command `commandID` suggests for
    /// itself. It is offered once: `offered` holds, by command, the record of
    /// what was offered before. A command the user gave a shortcut keeps it.
    /// Free keys are assigned; keys something else has are refused, as the
    /// panel refuses them to the user, and the command stays without a
    /// shortcut until the user gives it one.
    public static func decision(suggesting suggested: MenuShortcut, forCommand commandID: String,
                                offered: [String: String], assignments: [String: MenuShortcut],
                                existing: Set<String>, occupied: [OccupiedMenuShortcut],
                                viewerHotKeys: [String]) -> SuggestedShortcutDecision {
        let shortcut = suggested.withMenuModifier
        guard shortcut.signature != nil, offered[commandID] != offerRecord(of: suggested), assignments[commandID] == nil else {
            return .leave
        }
        if let conflict = conflict(assigning: shortcut, toCommand: commandID, assignments: assignments, existing: existing,
                                   occupied: occupied, viewerHotKeys: viewerHotKeys) {
            return .refuse(conflict)
        }
        return .assign
    }
}
