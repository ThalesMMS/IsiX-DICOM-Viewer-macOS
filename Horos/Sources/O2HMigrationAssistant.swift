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
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Cocoa
import IsiXPreferences

/// Offers, at startup, to import the studies of an OsiriX installation
/// (~/Documents/OsiriX Data/DATABASE.noindex), and remembers the answer in
/// O2H_MIGRATION_USER_ACTION.
///
/// Implemented in Swift: the Objective-C name, the selectors
/// and <Horos/O2HMigrationAssistant.h> are those of the former class.
@objc(O2HMigrationAssistant)
public final class O2HMigrationAssistant: NSWindowController {

    // The values stored in O2H_MIGRATION_USER_ACTION, as NSNumber integers.
    private static let migrationDenied = 1
    private static let migrationPostponed = 2
    private static let migrationAccepted = 3

    /// Stores the answer as an integer number, at once.
    private static func record(_ action: Int) {
        let preferences = PreferencesSource.process.preferences
        preferences.set(.integer(action), for: DatabasePreferences.o2hMigrationUserAction)
        preferences.synchronize()
    }

    /// `assign` in the former header. The browser outlives the assistant, which
    /// it opens and whose window is modal; weak rather than unowned(unsafe), so
    /// a browser gone meanwhile reads as nil, as a message to nil did.
    @objc public weak var browserController: BrowserController!

    private static var osirixDatabasePath: String {
        let paths = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true) as NSArray
        return String(format: "%@/OsiriX Data/DATABASE.noindex", paths.object(at: 0) as! NSString)
    }

    @objc public class func isOsiriXInstalled() -> Bool {
        let osirixPath = osirixDatabasePath

        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: osirixPath, isDirectory: &isDirectory) && isDirectory.boolValue {
            return true
        }

        return false
    }

    @objc(performStartupO2HTasks:)
    public class func performStartupO2HTasks(_ browserController: BrowserController!) {
        //Check if user already said NO or YES before
        // Only a number is an answer, as it was read as an NSNumber.
        let o2hMigrationUserAction = PreferencesSource.process.preferences[DatabasePreferences.o2hMigrationUserAction]
            .flatMap { $0.isNumber ? $0.intValue : nil }

        if o2hMigrationUserAction == migrationDenied || o2hMigrationUserAction == migrationAccepted {
            return
        }

        // While the application is launching, the assistant waits for the
        // end of the launch and is then shown from the main run loop: its
        // window is modal, and the browser asks for it while the main nib
        // loads, before the link that launched the application has been
        // handed over, which would wait for an answer with it.
        let browser: BrowserController? = browserController
        if LaunchEnd.keeps("O2HMigrationAssistant", { O2HMigrationAssistant.showStartupAssistantIfNeeded(browser) }) {
            return
        }

        showStartupAssistantIfNeeded(browserController)
    }

    /// The assistant itself, when the folder of the former application's
    /// database is there: modal, unless the application is hidden.
    private class func showStartupAssistantIfNeeded(_ browserController: BrowserController?) {
        //Open Assistant if OsiriX is installed
        if O2HMigrationAssistant.isOsiriXInstalled() {
            //Launch the assistant
            let migrationAssistant = O2HMigrationAssistant(windowNibName: "O2HMigrationAssistant")
            migrationAssistant.browserController = browserController

            // The former code kept the reference from +alloc until
            // -windowWillClose: autoreleased it; this retain is that one.
            _ = Unmanaged.passRetained(migrationAssistant)

            if NSApp.isHidden {
                migrationAssistant.window?.makeKeyAndOrderFront(self)
            } else if let window = migrationAssistant.window {
                NSApp.runModal(for: window)
            }
        }
    }

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override func windowDidLoad() {
        super.windowDidLoad()

        // Implement this method to handle any initialization after your window controller's window has been loaded from its nib file.
    }

    // The former -awakeFromNib did not call super either (NSObject's does nothing).
    public override func awakeFromNib() {
        MainActor.assumeIsolated {
            let browserControllerWindow = browserController?.window
            let browserFrame = browserControllerWindow?.frame ?? .zero
            let frame = window?.frame ?? .zero

            let xPos = browserFrame.origin.x + browserFrame.size.width / 2 - frame.size.width / 2
            let yPos = browserFrame.origin.y + browserFrame.size.height / 2 - frame.size.height / 2
            window?.makeKeyAndOrderFront(self)
            window?.setFrame(NSMakeRect(xPos, yPos, NSWidth(window?.frame ?? .zero),
                                        NSHeight(window?.frame ?? .zero)), display: true)
        }
    }

    /// The window's delegate, connected in the nib.
    @objc(windowWillClose:)
    public func windowWillClose(_ notification: Notification!) {
        let defaults = PreferencesSource.process.preferences
        if defaults[DatabasePreferences.o2hMigrationUserAction] == nil {
            O2HMigrationAssistant.record(O2HMigrationAssistant.migrationPostponed)
        }

        if NSApp.isHidden {
            window?.orderOut(self)
        } else {
            NSApp.stopModal()
        }

        // The former [self autorelease]: balances the retain taken in
        // +performStartupO2HTasks:, once the current autorelease pool drains.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @IBAction @objc(doNotMigrateFromOsiriX:)
    public func doNotMigrateFromOsiriX(_ sender: Any!) {
        O2HMigrationAssistant.record(O2HMigrationAssistant.migrationDenied)

        window?.close()
    }

    @IBAction @objc(askMeLaterToMigrateFromOsiriX:)
    public func askMeLaterToMigrateFromOsiriX(_ sender: Any!) {
        O2HMigrationAssistant.record(O2HMigrationAssistant.migrationPostponed)

        window?.close()
    }

    /// Imports the studies as File > Import > Import Studies from Horos or
    /// OsiriX does (LegacyStudiesImport): with the database beside the images,
    /// its dialog counts them and leaves out what the former application had
    /// deleted, and the albums, comments and states come with them. Without
    /// that database the folder is copied whole, whatever the Database settings
    /// say. The answer counts as given once an import began: until then it is
    /// "Ask me later", and so it stays when the user cancels that dialog.
    @IBAction @objc(doMigrationFromOsiriX:)
    public func doMigrationFromOsiriX(_ sender: Any!) {
        O2HMigrationAssistant.record(O2HMigrationAssistant.migrationPostponed)

        // This window is modal: it closes before the dialog of the import opens.
        let browser: BrowserController? = browserController
        window?.close()

        guard let browser, O2HMigrationAssistant.isOsiriXInstalled() else { return }
        let osirixPath = O2HMigrationAssistant.osirixDatabasePath
        onMainRunLoop {
            LegacyStudiesImport.shared.importImagesFolder(osirixPath, into: browser, copyingWholeFolder: true) { started in
                if started { O2HMigrationAssistant.record(O2HMigrationAssistant.migrationAccepted) }
            }
        }
    }
}
