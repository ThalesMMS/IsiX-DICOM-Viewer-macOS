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
import Carbon.HIToolbox
import IsiXImaging

/// What a key press types in a keyboard layout other than as the event tells
/// it: a dead key by its own character, and the key in the Latin layout the
/// system pairs with one that has no Latin letters.
///
/// Text Input Sources answers on the main thread only.
@MainActor enum KeyboardLayoutKeys {

    /// The characters of the key in the active layout, a dead key by its own.
    static func withoutDeadKeys(_ event: NSEvent) -> String? {
        characters(of: event, in: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    /// The characters of the key in the Latin layout used last.
    static func latin(_ event: NSEvent) -> String? {
        characters(of: event, in: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    private static func characters(of event: NSEvent, in source: TISInputSource?) -> String? {
        source.flatMap { characters(keyCode: event.keyCode, modifiers: event.modifierFlags, in: $0) }
    }

    /// The characters of the key `keyCode`, with the modifiers held, in the
    /// layout `source`; nil when it types none, or the source has no layout.
    static func characters(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, in source: TISInputSource) -> String? {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data

        // The modifiers as UCKeyTranslate reads them: those of an EventRecord, shifted right by 8.
        var state = 0
        for (flag, key) in [(NSEvent.ModifierFlags.command, cmdKey), (.shift, shiftKey), (.capsLock, alphaLock),
                            (.option, optionKey), (.control, controlKey)] where modifiers.contains(flag) {
            state |= key
        }

        var deadKeyState: UInt32 = 0
        var length = 0
        var typed = [UniChar](repeating: 0, count: 8)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(table, keyCode, UInt16(kUCKeyActionDown), UInt32(state >> 8), UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, typed.count, &length, &typed)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: typed, count: length)
    }
}

extension HotKeyMap {

    /// The hot key the key press is, whatever the layout; nil when it is none.
    @MainActor func key(typedBy event: NSEvent) -> String? {
        key(typed: event.characters, withoutDeadKeys: KeyboardLayoutKeys.withoutDeadKeys(event), latin: KeyboardLayoutKeys.latin(event))
    }
}
