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
import IsiXVolumeRendering

/// The sheet that names and saves the curves of the 16-bit CLUT editor. It
/// closes once they are saved: until then it stays, with the name typed.
extension CLUTOpacityView {
    /// The folder of the CLUTs of the database the 3D window's series is from, nil without one.
    var savedCLUTFolder: SavedCLUTFolder? {
        guard let path = OSIWindowController.browserWindowGraph(serving: vrView)?.database?.clutsDirPath() else { return nil }
        return SavedCLUTFolder(path: path)
    }

    /// Saves the curves as the name typed in the sheet, after asking when a CLUT has it already.
    func saveFromSheet(as name: String) {
        guard let sheet = chooseNameAndSaveWindow else { return }
        guard SavedCLUTFolder.accepts(name) else {
            HorosAlertPanel.begin(withTitle: NSLocalizedString("This name cannot be used for a CLUT", comment: "16-bit CLUT editor: title of an alert, the name typed to save the curves is refused"),
                                  message: NSLocalizedString("The name cannot contain “/” or “:”, nor start with a period.", comment: "16-bit CLUT editor: why the name typed to save the curves is refused"),
                                  defaultButton: nil, alternateButton: nil, otherButton: nil, modalFor: sheet)
            return
        }
        guard savedCLUTFolder?.holds(name) == true else {
            finishSaving(as: name, in: sheet)
            return
        }
        HorosAlertPanel.begin(withTitle: String(format: NSLocalizedString("A CLUT named %@ already exists. Do you want to replace it?", comment: "16-bit CLUT editor: %@ is the name typed to save the curves"), name),
                              message: NSLocalizedString("The curves saved in it will be lost.", comment: "16-bit CLUT editor: in the question whether to replace a saved CLUT"),
                              defaultButton: NSLocalizedString("Replace", comment: ""),
                              alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil,
                              modalFor: sheet) { [self] response in
            // The sheet ends on the main thread.
            MainActor.assumeIsolated {
                if response == HorosAlertPanel.defaultResponse { finishSaving(as: name, in: sheet) }
            }
        }
    }

    private func finishSaving(as name: String, in sheet: NSWindow) {
        do {
            try saveCLUT(as: name)
            sheet.orderOutAndEndSheet()
        } catch {
            HorosAlertPanel.begin(withTitle: NSLocalizedString("The CLUT could not be saved", comment: "16-bit CLUT editor: title of an alert, followed by the system's reason"),
                                  message: error.localizedDescription, defaultButton: nil, alternateButton: nil, otherButton: nil, modalFor: sheet)
        }
    }
}
