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
//
//  ICloudDriveDetector.m
//  Horos
//
//  Created by Fauze Polpeta on 30/01/18.
//  Copyright © 2018 The Horos Project. All rights reserved.
//

import AppKit
import IsiXPreferences
import ObjectiveC
import Synchronization

/// The database path -dontSync: moved away, which the swizzled
/// -confirmDirectoryAtPath: below refuses to create again while Horos quits.
/// Any thread may confirm a directory.
private let purgedDatabasePath = Mutex<String?>(nil)

extension FileManager {
    /// Exchanged with -confirmDirectoryAtPath: by -dontSync:. After the
    /// exchange, the call to itself runs the original method. `dynamic`, so
    /// that call goes through objc_msgSend and sees the exchange.
    @objc(restricted_confirmDirectoryAtPath:)
    dynamic func restricted_confirmDirectory(atPath dirPath: String!) -> String! {
        // Only exchanged once purgedDatabasePath is set.
        if let purgedDatabasePath = purgedDatabasePath.withLock({ $0 }), (dirPath as NSString?)?.contains(purgedDatabasePath) == true {
            return nil
        }

        return restricted_confirmDirectory(atPath: dirPath)
    }
}

/// Warns at startup when the database is in a folder iCloud Drive syncs, and
/// can move it to a ".nosync" folder (ICloudDriveDetector.xib).
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/ICloudDriveDetector.h> are those of the former class, the File's
/// Owner of ICloudDriveDetector.xib.
@objc(ICloudDriveDetector)
public final class ICloudDriveDetector: NSWindowController {

    /// `assign` in the former header: weak here, so a closed browser is not
    /// kept alive nor left dangling.
    @objc public weak var browserController: BrowserController?

    /// The process's dependencies, set by performStartupICloudDriveTasks(_:)
    /// right after it makes the assistant, with the browser.
    var processGraph: ProcessGraph!

    @objc(databasePath)
    class func databasePath() -> String! {
        return DicomDatabase.activeLocal()?.baseDirPath
    }

    @objc(isICloudDriveEnabled)
    class func isICloudDriveEnabled() -> Bool {
        let mobileDocumentsPath = "\(NSHomeDirectory())/Library/Mobile Documents/com~apple~CloudDocs/Documents"
        if FileManager.default.fileExists(atPath: mobileDocumentsPath) {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: mobileDocumentsPath),
               (attributes[.type] as? String) == FileAttributeType.typeSymbolicLink.rawValue {
                return true
            }
        }

        return false
    }

    @objc(hasNoSyncDeployed:)
    class func hasNoSyncDeployed(_ databasePath: String!) -> Bool {
        return (databasePath as NSString?)?.contains(".nosync/") ?? false
    }

    @objc(isDatabaseLocatedInICloudDrive:)
    class func isDatabaseLocatedInICloudDrive(_ databasePath: String!) -> Bool {
        var paths = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)
        let docFolder = paths[0]
        paths = NSSearchPathForDirectoriesInDomains(.desktopDirectory, .userDomainMask, true)
        let desktopFolder = paths[0]

        if let databasePath = databasePath as NSString?,
           databasePath.hasPrefix(docFolder) || databasePath.hasPrefix(desktopFolder) {
            return true
        }

        return false
    }

    @objc(hasUserIgnoredICloudDriveSyncRisk)
    class func hasUserIgnoredICloudDriveSyncRisk() -> Bool {
        // -integerValue of the stored object, a number or a string.
        return (ProcessGraph.process.preferences[DatabasePreferences.iCloudDriveSyncRiskIgnored]?.intValue ?? 0) != 0
    }

    @objc(requiresUserNotificationOnICloudDrive)
    class func requiresUserNotificationOnICloudDrive() -> Bool {
        // None while the default database could not be opened.
        guard let databasePath = ICloudDriveDetector.databasePath() else { return false }

        if !ICloudDriveDetector.hasUserIgnoredICloudDriveSyncRisk() {
            if ICloudDriveDetector.isDatabaseLocatedInICloudDrive(databasePath) {
                if !ICloudDriveDetector.hasNoSyncDeployed(databasePath) {
                    if ICloudDriveDetector.isICloudDriveEnabled() {
                        return true
                    }
                }
            }
        }

        return false
    }

    @objc(performStartupICloudDriveTasks:)
    public class func performStartupICloudDriveTasks(_ browserController: BrowserController!) {
        // While the application is launching, the check waits for the end of
        // the launch and its warning is then shown from the main run loop:
        // the window is modal, and the browser asks for it while the main nib
        // loads, before the link that launched the application has been
        // handed over, which would wait for an answer with it.
        let browser: BrowserController? = browserController
        if LaunchEnd.keeps("ICloudDriveDetector", { ICloudDriveDetector.performStartupICloudDriveTasks(browser) }) {
            return
        }

        if ICloudDriveDetector.requiresUserNotificationOnICloudDrive() {
            //Launch the assistant
            let detector = ICloudDriveDetector(windowNibName: "ICloudDriveDetector")

            // The detector keeps itself until its window closes: the former
            // code did not release it, and -windowWillClose: autoreleases it.
            _ = Unmanaged.passRetained(detector)

            detector.browserController = browserController
            detector.processGraph = ProcessGraph.process

            if NSApp.isHidden {
                detector.window?.makeKeyAndOrderFront(self)
            } else {
                NSApp.runModal(for: detector.window!)
            }
            return
        }

        let databasePath = ICloudDriveDetector.databasePath()
        let shouldWarn = NSSelectorFromString("shouldWarnAboutActiveDatabaseAtPath:")
        let present = NSSelectorFromString("presentActiveDatabaseWarningForPath:")
        // Class methods, sent as the former objc_msgSend casts did.
        if let cloud: AnyClass = NSClassFromString("HorosCloudFileAccess"),
           let metaclass: AnyClass = object_getClass(cloud),
           class_respondsToSelector(metaclass, shouldWarn) && class_respondsToSelector(metaclass, present) {
            typealias WarnImp = @convention(c) (AnyObject, Selector, NSString?) -> Bool
            typealias PresentImp = @convention(c) (AnyObject, Selector, NSString?) -> Void
            let warnImp = unsafeBitCast(class_getMethodImplementation(metaclass, shouldWarn), to: WarnImp.self)
            if warnImp(cloud, shouldWarn, databasePath as NSString?) {
                let presentImp = unsafeBitCast(class_getMethodImplementation(metaclass, present), to: PresentImp.self)
                presentImp(cloud, present, databasePath as NSString?)
            }
        }
    }

    /*-----------------------------------------------------
     * Instance methods
     ------------------------------------------------------*/

    /// The texts of the warning come from the catalog in a language that has
    /// no copy of its nib.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override func windowDidLoad() {
        super.windowDidLoad()
        // Implement this method to handle any initialization after your window controller's window has been loaded from its nib file.
    }

    public override func awakeFromNib() {
        MainActor.assumeIsolated {
            let browserControllerWindow = self.browserController?.window
            let browserFrame = browserControllerWindow?.frame ?? .zero

            let xPos = browserFrame.origin.x + browserFrame.size.width / 2 - (self.window?.frame.size.width ?? 0) / 2
            let yPos = browserFrame.origin.y + browserFrame.size.height / 2 - (self.window?.frame.size.height ?? 0) / 2
            self.window?.makeKeyAndOrderFront(self)
            self.window?.setFrame(NSMakeRect(xPos, yPos, NSWidth(self.window?.frame ?? .zero),
                                             NSHeight(self.window?.frame ?? .zero)), display: true)
        }
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: Notification) {
        if NSApp.isHidden {
            self.window?.orderOut(self)
        } else {
            NSApp.stopModal()
        }

        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @IBAction @objc(askLater:)
    public func askLater(_ sender: Any!) {
        self.window?.close()
    }

    /// Quits, with the application opening again once this process has ended.
    ///
    /// The database window agreed before anything was moved: the restart goes
    /// on to the rest of quitting, with its stops, and no second question. The
    /// copy that opens waits for this one to end, so that two copies never
    /// hold the database and the ports at once.
    ///
    /// `databaseMoved` says the folder is in its new place, which is now the
    /// stored location: a location the launch was given as an argument names
    /// the folder that is gone, and is not given to the copy that opens.
    private func relaunch(databaseMoved: Bool) {
        guard let lifecycle = processGraph.appController?.lifecycle else { return }
        let location = DatabasePreferences.location, defaultLocation = DatabasePreferences.defaultLocation
        let stale: Set<String> = databaseMoved
            ? [location.mode.name, location.folder.name, defaultLocation.mode.name, defaultLocation.folder.name] : []
        if case .notScheduled(let reason) = lifecycle.restartAlreadyAgreed(self, droppingArgumentsFor: stale) {
            // The application cannot stay on a database that was moved, or
            // that could not be: it says that it has to be opened again, and quits.
            NSLog("ICloudDriveDetector - the application could not be scheduled to reopen: %@", reason as NSString)
            HorosAlertPanel.runInformational(title: NSLocalizedString("Restart", comment: ""),
                                             message: NSLocalizedString("Restart IsiX DICOM Viewer to apply this change.", comment: ""),
                                             defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            lifecycle.finishTermination(self)
        }
    }

    /// The question put before the database is moved, as a sheet of the warning.
    ///
    /// No key answers Continue. The move takes the database out of its folder
    /// and restarts the application, and the warning comes up by itself, over
    /// whatever was being typed in another window: only a click on Continue
    /// starts the move. Escape answers Cancel, and Return answers nothing, as
    /// in an alert whose first button destroys something.
    private func moveConfirmation(from databasePath: String, to nosyncPath: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Stop synchronizing the IsiX DICOM Viewer database with iCloud Drive?",
                                              comment: "iCloud Drive warning: the confirmation of the move")
        alert.informativeText = String(
            format: NSLocalizedString("The database and its image files will be moved from “%@” to “%@”. IsiX DICOM Viewer restarts when the move is finished.",
                                      comment: "iCloud Drive warning: where the database is, then where it goes"),
            databasePath, nosyncPath)
        let proceed = alert.addButton(withTitle: NSLocalizedString("Continue", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        // The first button of an alert answers Return unless its key is taken
        // away. Cancel cannot take Return as well: a window's default button
        // answers Return alone, and it would stop answering Escape.
        proceed.keyEquivalent = ""
        return alert
    }

    @IBAction @objc(dontSync:)
    public func dontSync(_ sender: Any!) {
        guard let databasePath = ICloudDriveDetector.databasePath() else { return }

        var nosyncPath = "\(databasePath).nosync"

        while FileManager.default.fileExists(atPath: nosyncPath) {
            // Convert date object to desired output format
            let dateFormat = DateFormatter()
            dateFormat.dateFormat = "yyyyMMddhhmmss"
            let date = Date()
            let timestamp = dateFormat.string(from: date)

            nosyncPath = "\(databasePath)_\(timestamp).nosync"
        }

        let alert = moveConfirmation(from: databasePath, to: nosyncPath)

        alert.beginSheetModal(for: self.window!) { returnCode in
            if returnCode == .alertSecondButtonReturn {
                NSLog("ICloudDriveDetector - User canceled database migration")
                return
            }

            alert.window.sheetParent?.endSheet(alert.window)

            // The detector's own modal loop serves this block, also when the
            // launch raised that loop: nothing below waits for the launch to end.
            onMainRunLoop {
                // A message to a nil browser answered NO, and aborted too.
                if (self.processGraph.currentBrowser?.shouldTerminate(nil) ?? false) == false {
                    HorosAlertPanel.runInformational(title: NSLocalizedString("Abort", comment: ""),
                                                     message: NSLocalizedString("Operation was aborted because there are background tasks executing.", comment: ""),
                                                     defaultButton: NSLocalizedString("Return", comment: ""), alternateButton: nil, otherButton: nil)

                    return
                }

                var error: Error? = nil
                do {
                    try FileManager.default.createDirectory(atPath: nosyncPath, withIntermediateDirectories: true, attributes: nil)
                } catch let e {
                    error = e
                }
                if error != nil {
                    HorosAlertPanel.runInformational(title: NSLocalizedString("Failure", comment: ""),
                                                     message: NSLocalizedString("Operation has failed. IsiX DICOM Viewer will restart and try to restore your database.", comment: ""),
                                                     defaultButton: NSLocalizedString("Restart", comment: ""), alternateButton: nil, otherButton: nil)

                    self.window?.orderOut(self)
                    NSApp.stopModal()

                    self.relaunch(databaseMoved: false)

                    return
                }

                let newDatabasePath = "\(nosyncPath)/\((databasePath as NSString).lastPathComponent)"

                error = nil
                do {
                    try FileManager.default.moveItem(atPath: databasePath, toPath: newDatabasePath)
                } catch let e {
                    error = e
                }
                if error != nil {
                    try? FileManager.default.removeItem(atPath: newDatabasePath)

                    HorosAlertPanel.runInformational(title: NSLocalizedString("Failure", comment: ""),
                                                     message: NSLocalizedString("Operation has failed. IsiX DICOM Viewer will restart and try to restore your database.", comment: ""),
                                                     defaultButton: NSLocalizedString("Restart", comment: ""), alternateButton: nil, otherButton: nil)

                    self.window?.orderOut(self)
                    NSApp.stopModal()

                    self.relaunch(databaseMoved: false)

                    return
                }

                let preferences = self.processGraph.preferences
                preferences.set(.folder(newDatabasePath), for: DatabasePreferences.defaultLocation)

                // The default location is the one opened; one given at the launch is not stored.
                LaunchPreferenceMigrations.copyDefaultDatabaseLocation(in: preferences)

                preferences.synchronize()

                // Loading this static var to be used byt tge swizzling below
                purgedDatabasePath.withLock { $0 = databasePath }

                // Swizzling to avoid creation of old database path directories when terminating - (NSString*)confirmDirectoryAtPath:(NSString*)dirPath;

                let theClass: AnyClass = FileManager.self

                let originalSelector_confirmDirectoryAtPath = NSSelectorFromString("confirmDirectoryAtPath:")
                let swizzledSelector_confirmDirectoryAtPath = NSSelectorFromString("restricted_confirmDirectoryAtPath:")

                let originalMethod_confirmDirectoryAtPath = class_getInstanceMethod(theClass, originalSelector_confirmDirectoryAtPath)
                let swizzledMethod_confirmDirectoryAtPath = class_getInstanceMethod(theClass, swizzledSelector_confirmDirectoryAtPath)

                if let originalMethod_confirmDirectoryAtPath = originalMethod_confirmDirectoryAtPath,
                   let swizzledMethod_confirmDirectoryAtPath = swizzledMethod_confirmDirectoryAtPath {
                    let didAddMethod =
                        class_addMethod(theClass,
                                        originalSelector_confirmDirectoryAtPath,
                                        method_getImplementation(swizzledMethod_confirmDirectoryAtPath),
                                        method_getTypeEncoding(swizzledMethod_confirmDirectoryAtPath))

                    if didAddMethod {
                        class_replaceMethod(theClass,
                                            swizzledSelector_confirmDirectoryAtPath,
                                            method_getImplementation(originalMethod_confirmDirectoryAtPath),
                                            method_getTypeEncoding(originalMethod_confirmDirectoryAtPath))
                    } else {
                        method_exchangeImplementations(originalMethod_confirmDirectoryAtPath, swizzledMethod_confirmDirectoryAtPath)
                    }
                }

                self.window?.orderOut(self)
                NSApp.stopModal()

                self.relaunch(databaseMoved: true)
            }
        }
    }

    @IBAction @objc(keepSync:)
    public func keepSync(_ sender: Any!) {
        processGraph.preferences.set(.integer(1), for: DatabasePreferences.iCloudDriveSyncRiskIgnored)
        processGraph.preferences.synchronize()

        self.window?.close()
    }
}
