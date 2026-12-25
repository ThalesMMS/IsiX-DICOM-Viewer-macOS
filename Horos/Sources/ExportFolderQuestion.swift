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
import IsiXImaging

/// Asks where an export of several files goes: a folder and the name the files
/// share. A save panel would ask about a file that is never written, and in a
/// sandbox it would let the app write that one alone.
@MainActor
enum ExportFolderQuestion {
    /// The files, which `makeFiles` makes of the folder and the name, and whether
    /// the user agreed to replace those that exist; nil when the user cancelled.
    static func ask(name: String, count: Int, files makeFiles: (URL, String) -> NumberedExportFiles) -> (files: NumberedExportFiles, replacing: Bool)? {
        let nameField = NSTextField(string: name)
        nameField.usesSingleLineMode = true
        nameField.cell?.isScrollable = true
        let row = NSGridView(views: [[NSTextField(labelWithString: NSLocalizedString("Name:", comment: "")), nameField]])
        row.columnSpacing = 8
        row.rowAlignment = .firstBaseline
        row.column(at: 1).width = 320
        let margin: CGFloat = 12
        let size = row.fittingSize
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 2 * margin, height: size.height + 2 * margin))
        row.frame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        accessory.addSubview(row)

        var folder: URL?
        while true {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            if count > 1 {
                panel.message = String(format: NSLocalizedString("Select the folder where to export the %d images:", comment: "PET-CT window, Export to JPEG"), count)
            }
            panel.prompt = NSLocalizedString("Export", comment: "")
            panel.accessoryView = accessory
            panel.isAccessoryViewDisclosed = true
            if let folder { panel.directoryURL = folder }
            guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
            panel.makeFirstResponder(nil) // the name being typed is the field's

            let files = makeFiles(chosen, nameField.stringValue)
            let existing = files.existing()
            guard let first = existing.first else { return (files, false) }

            switch askToReplace(existing.count, first: first, of: files) {
            case .alertFirstButtonReturn: folder = chosen
            case .alertSecondButtonReturn: return (files, true)
            default: return nil
            }
        }
    }

    /// Another name, replace or cancel, in this order.
    private static func askToReplace(_ existing: Int, first: URL, of files: NumberedExportFiles) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: NSLocalizedString("Replace the images already in “%@”?", comment: "Export of several images: the folder"), files.folder.lastPathComponent)
        alert.informativeText = String(format: NSLocalizedString("%d of the %d files to write are already there, from “%@” on. The images they hold now cannot be recovered.", comment: "Export of several images: how many files exist, how many are to be written, the first that exists"),
                                       existing, files.urls.count, first.lastPathComponent)
        let leftOver = files.leftOver().count
        if leftOver > 0 {
            alert.informativeText += "\n\n" + String(format: NSLocalizedString("Older images with the same name that will stay in the folder, after the new ones: %d.", comment: "Export of several images over a longer export of the same name: how many images are not replaced"), leftOver)
        }
        alert.addButton(withTitle: NSLocalizedString("Choose Another Name", comment: "Export of several images"))
        alert.addButton(withTitle: NSLocalizedString("Replace", comment: "")).hasDestructiveAction = true
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"
        return alert.runModal()
    }
}
