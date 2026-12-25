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

/// The CLUT and opacity editors, sheets of the window whose table they edit.
@MainActor enum TransferEditorSheet {

    /// Whether what `editor`, the object of the notification its Render button
    /// posts, shows is for `window`. Every viewer hears that notification, and
    /// only the window that opened the editor applies its own table again when
    /// the editor is cancelled. An editor that is no sheet, as a plugin's may
    /// be, is for them all.
    static func shows(_ editor: Any?, in window: NSWindow?) -> Bool {
        guard let parent = (editor as? NSView)?.window?.sheetParent else { return true }
        return parent === window
    }
}
