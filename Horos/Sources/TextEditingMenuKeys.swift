//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

/// The shortcuts of the main menu that are also gestures of the text system:
/// Command-Delete erases to the start of the line and deletes all the ROIs of
/// the series, Command and the arrows go to an end of the line and to another
/// series, and with Shift they select up to it and open another patient.
///
/// The menu is asked before the text gets the key. In a panel of the viewer,
/// such as ROI Info, the viewer is still the main window and its commands ran
/// while a name was typed. The validations of the image windows ask here first:
/// a command they refuse leaves the key to the text.
@MainActor enum TextEditingMenuKeys {

    /// The commands of those shortcuts, by the selectors the main menu sends.
    private static let commands: Set<String> = ["roiDeleteAll:", "loadSerie:", "loadPatient:"]

    /// Whether the key being handled belongs to the text edited in the key
    /// window, not to `item`. The menu opened with the mouse, or walked with
    /// the arrows alone, keeps its commands.
    static func takeKey(of item: NSMenuItem, event: NSEvent? = NSApp.currentEvent, keyWindow: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let action = item.action, commands.contains(NSStringFromSelector(action)),
              let event, event.type == .keyDown, event.modifierFlags.contains(.command) else { return false }
        return isEditingText(in: keyWindow)
    }

    /// Whether the keys typed in `window` go to a text being edited: a field's
    /// editor or a text view.
    static func isEditingText(in window: NSWindow?) -> Bool {
        (window?.firstResponder as? NSText)?.isEditable ?? false
    }

    /// Whether `event` is Command-Delete, without another modifier.
    static func isCommandDelete(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && ["\u{7F}", "\u{08}"].contains(event.charactersIgnoringModifiers)
    }
}
