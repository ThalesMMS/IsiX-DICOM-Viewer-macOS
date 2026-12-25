/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXPreferences
import PreferencePanes

/// The CD/DVD preferences pane.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// OSICDPreferencePanePref.h are those of the former class. Its xib connects
/// the outlets by name.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(OSICDPreferencePanePref)
public final class OSICDPreferencePanePref: NSPreferencePane {
    @IBOutlet var mainWindow: NSWindow?
    /// Beside the path of the folder to burn: what it says when the folder cannot be read.
    @IBOutlet private var supplementaryFolderStatus: NSTextField?

    /// The path of an installation where no folder was chosen.
    private static let noChosenFolder = "/~Documents/FolderToBurn"

    private var topLevelObjects: NSArray?

    /// -[NSPreferencePane init]: no nib, as the inherited initializer did.
    public override init() {
        super.init()
    }

    public override init(bundle: Bundle) {
        // The former initializer called -[super init], not -initWithBundle:.
        super.init()
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        instantiatePaneNib(named: "OSICDPreferencePanePref", topLevelObjects: &topLevelObjects)

        // mainView is declared nonnull, but a missing nib left it nil and the
        // preferences window reports that pane instead of showing it.
        perform(#selector(setter: NSPreferencePane.mainView), with: mainWindow?.contentView)
        mainViewDidLoad()

        let defaults = UserDefaults.standard
        if (defaults.string(forKey: "SupplementaryBurnPath") as NSString?)?.length ?? 0 <= 1 {
            defaults.set(Self.noChosenFolder, forKey: "SupplementaryBurnPath")
        }
        showWhetherFolderIsAvailable()
    }

    /// Says when the chosen folder cannot be read, and leaves the option as it
    /// is: the volume the folder is on may only be out for now, and the burn
    /// window asks before it makes a medium without it.
    private func showWhetherFolderIsAvailable() {
        let path = UserDefaults.standard.string(forKey: "SupplementaryBurnPath") ?? ""
        let isMissing = path != Self.noChosenFolder && !BurnOptions.canList(folderAt: (path as NSString).expandingTildeInPath)
        supplementaryFolderStatus?.stringValue = isMissing ? NSLocalizedString("Not available", comment: "") : ""
    }

    deinit {
        NSLog("dealloc OSICDPreferencePanePref")
    }

    public override func willSelect() {
        assumeMainActor(self) { $0.showWhetherFolderIsAvailable() }
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        mainView.window?.makeFirstResponder(nil)
    }

    @IBAction @objc(chooseSupplementaryBurnPath:)
    public func chooseSupplementaryBurnPath(_ sender: Any?) {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false

        openPanel.begin { result in
            // The access the panel gave is kept for the next launches: without it,
            // the App Sandbox would refuse the folder once the application is reopened.
            guard result == .OK, let folder = openPanel.url, SandboxFileAccess.remember(folder) else { return }

            UserDefaults.standard.set(folder.path, forKey: "SupplementaryBurnPath")
            self.showWhetherFolderIsAvailable()
        }
    }
}
