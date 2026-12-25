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
import CoreData
import DiscRecording
import DiscRecordingUI
import IsiXContracts
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXDatabase
import IsiXPreferences
import Synchronization
import UniformTypeIdentifiers

/// Window Controller for DICOM disk burning
///
/// Implemented in Swift: the Objective-C name, the selectors, the outlets and
/// bindings of BurnViewer.xib and <Horos/BurnerWindowController.h> are those
/// of the former class.
///
/// As before, the controller owns itself while its window is open: the code
/// that makes one does not release it, and -windowWillClose: autoreleases it.
@objc(BurnerWindowController)
public final class BurnerWindowController: NSWindowController, NSWindowDelegate {
    // Main thread only: the burn thread publishes its progress through the main
    // queue.
    private var burning = false
    private var runBurnAnimation = false
    private var isExtracting = false
    private var isSettingUpBurn = false
    private var windowWillClose = false
    /// Whether the window can burn: not once it closed, with its files let go,
    /// although AppKit lists it for as long as something still holds it.
    var isOpen: Bool { !windowWillClose }

    // Pointers, as the former ivars: tools/probe-burn-size-estimate.m sets
    // `files` and `sizeField` by name.
    private var files: NSMutableArray?
    private var anonymizedFiles: NSMutableArray?
    private var dbObjectsID: NSMutableArray?
    private var originalDbObjectsID: NSMutableArray?
    /// The databases those objects are of.
    private var sources: [ObjectSource] = []

    /// A database the objects of the window are of, as it was when the window
    /// opened: the browser may show another one meanwhile, a search may have
    /// brought the rows from one that nothing else keeps open, and an update
    /// gives the database of another computer a new index, without them.
    private struct ObjectSource {
        /// The context of the main thread.
        let context: NSManagedObjectContext
        /// The database of the burn thread, whose context keeps that index.
        let reader: DicomDatabase
    }

    // Instance variables of an older header of the former Horos and OsiriX
    // plugin SDK, each exported at its field's offset for the plugins built
    // with it. isIrisAnimation and writeDMG are written where the timer of
    // the iris animation and the path of the disc image are, and never read:
    // the timer and the path are the state. dbObjects and originalDbObjects
    // are the objects of the database a burn finds again from their IDs, in
    // the database of its own thread, written there by each burn and never
    // read here. The other two have nothing behind them and stay nil, never
    // retained: the disc is made from a folder on disk, with no list of
    // nodes, and the size of the folder is a number written to sizeField.
    final var isIrisAnimation = false, writeDMG = false
    nonisolated(unsafe) final var dbObjects: NSMutableArray?, originalDbObjects: NSMutableArray?
    final unowned(unsafe) var nodeArray: NSMutableArray?, folderSize: NSString?

    @IBOutlet var nameField: NSTextField!
    @IBOutlet var sizeField: NSTextField!
    @IBOutlet var finalSizeField: NSTextField!
    @IBOutlet var compressionMode: NSMatrix!
    @IBOutlet var burnButton: NSButton!
    @IBOutlet var anonymizedCheckButton: NSButton!
    @IBOutlet var passwordWindow: NSWindow!

    private var cdName: String?
    /// The folder of the medium is made inside it, and named as the disc.
    private let mediaWorkspace = ExportWorkspace.media.location()
    private var burnAnimationTimer: Timer?
    private var irisAnimationTimer: Timer?
    private var _multiplePatients = false
    private let cancelState = Mutex(false)
    /// Set on the main thread, read by the burn thread between its steps.
    nonisolated private var cancelled: Bool {
        get { cancelState.withLock { $0 } }
        set { cancelState.withLock { $0 = newValue } }
    }
    // A burn that did not write the medium, and why, so the window can say so
    // instead of sounding and closing as if it had.
    private var failed = false
    private var burnFailure: String?
    private var writeDMGPath: String?
    private var writeVolumePath: String?
    private var anonymizationTags: NSArray?
    /// Whether the documents go on an anonymized medium, as the user answered.
    private var includesDocuments = false
    private var sizeInMb: Int32 = 0

    private var burnAnimationIndex: Int32 = 0
    private var irisAnimationIndex: Int32 = 0

    /// Bound to the enabled state of the window's controls; KVO compliant.
    @objc public dynamic var buttonsDisabled: Bool = false
    /// Bound to the selected index of the USB volume menu.
    @objc public dynamic var selectedUSB: UInt = 0
    /// Bound to the value of the password field.
    @objc public dynamic var password: String?

    @objc public dynamic var filesToBurn: NSArray?

    /// Where the window reads the burn's options and keeps its choices: the
    /// preferences of the process. Its checkboxes are bound to the same keys.
    /// Asked at each read, not stored, so it holds for a window made without
    /// one of its initializers, as tools/probe-burn-size-estimate.m makes one.
    nonisolated private var preferences: any PreferenceStore {
        PreferencesSource.process.preferences
    }

    /// The graph of the database window that opened the burner: the database
    /// of the files to burn, the Sources list a USB volume leaves, and the
    /// browser the HTML pages are written with. Kept under a lock, because the
    /// burn thread reads it; nil for a window made without its initializers.
    private let openingWindow = Mutex<BrowserWindowGraph?>(nil)
    nonisolated private var browserWindow: BrowserWindowGraph? {
        openingWindow.withLock { $0 }
    }

    /// Overridden so that -initWithWindowNibName: is inherited, unchanged.
    public override init(window: NSWindow?) {
        super.init(window: window)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    @objc(createDMG:withSource:)
    func createDMG(_ imagePathIn: String!, withSource directoryPathIn: String!) -> Bool {
        let result = BurnerWindowController.makeDiskImage(imagePathIn, from: directoryPathIn)
        if result.written == false {
            burnFailure = result.failure
        }
        return result.written
    }

    /// Builds the disc image at `imagePathIn` from `directoryPathIn`, on the burn
    /// thread; `failure` says why when the image was not written.
    nonisolated private static func makeDiskImage(_ imagePathIn: String?, from directoryPathIn: String?, cancelled: () -> Bool = { false }) -> (written: Bool, failure: String?) {
        guard let imagePath = imagePathIn, let source = directoryPathIn,
              imagePath.hasPrefix("/"), source.hasPrefix("/") else {
            return (false, CocoaError(.fileWriteInvalidFileName).localizedDescription)
        }
        let staged: ExportArchive
        do { staged = try ExportArchive(destinationPath: imagePath) }
        catch { return (false, error.localizedDescription) }
        let temporaryImage = staged.archivePath + ".dmg"
        #if MACAPPSTORE
        // Creating from a folder attaches a writable disk, which the sandbox
        // refuses. Build the filesystem in a file, then compress it offline.
        let rawImage = staged.archivePath + ".raw.dmg"
        let commands = [
            ["makehybrid", "-o", rawImage, source, "-hfs"],
            ["convert", rawImage, "-format", "UDZO", "-o", temporaryImage],
        ]
        #else
        let commands = [["create", temporaryImage, "-srcfolder", source]]
        #endif

        for arguments in commands {
            guard !cancelled() else { return (false, CocoaError(.userCancelled).localizedDescription) }
            let makeImageTask = Process()
            makeImageTask.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            makeImageTask.arguments = arguments
            var taskError: NSError?
            if HorosRunTaskUntilExit(makeImageTask, 1800, &taskError) == false {
                NSLog("****** disk image creation failed: %@", taskError?.localizedDescription ?? "(null)")
                return (false, taskError?.localizedDescription)
            }
            if makeImageTask.terminationStatus != 0 {
                NSLog("****** disk image creation failed: hdiutil exited %d", makeImageTask.terminationStatus)
                return (false, String(format: NSLocalizedString("The disc image could not be created at %@ (hdiutil exited %d). The files were not written.", comment: ""), imagePath, makeImageTask.terminationStatus))
            }
        }

        do {
            guard !cancelled() else { throw CocoaError(.userCancelled) }
            try FileManager.default.moveItem(atPath: temporaryImage, toPath: staged.archivePath)
            try staged.commit()
        } catch { return (false, error.localizedDescription) }

        return (true, nil)
    }

    @objc(initWithFiles:)
    public convenience init(files theFiles: [Any]!) {
        self.init(windowNibName: "BurnViewer")
        // The selectors the browser and the plugins send: the burner of the
        // database window of the process.
        openingWindow.withLock { $0 = PreferencesSource.process.processGraph.browserWindow }

        removeWorkspace()

        files = (theFiles as NSArray?)?.mutableCopy() as? NSMutableArray
        burning = false

        window?.center()

        NSLog("Burner allocated")
    }

    @objc(initWithFiles:managedObjects:)
    public convenience init(files theFiles: [Any]!, managedObjects: [Any]!) {
        self.init(windowNibName: "BurnViewer")
        openingWindow.withLock { $0 = PreferencesSource.process.processGraph.browserWindow }

        removeWorkspace()

        files = (theFiles as NSArray?)?.mutableCopy() as? NSMutableArray // file paths
        takeObjects(managedObjects)

        files?.removeDuplicatedStrings(inSyncWithThisArray: dbObjectsID)

        var patient: NSString?
        _multiplePatients = false

        for case let managedObject? in rows(dbObjectsID as? [Any]) {
            let newPatient = (managedObject as AnyObject).value(forKeyPath: "series.study.patientUID") as? NSString

            if patient == nil {
                patient = newPatient
            } else if let current = patient,
                      current.compare((newPatient ?? "") as String, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != .orderedSame {
                _multiplePatients = true
                break
            }
            patient = newPatient
        }

        burning = false

        window?.center()

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(self, selector: #selector(_observeVolumeNotification(_:)), name: NSWorkspace.didMountNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(_observeVolumeNotification(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        workspaceCenter.addObserver(self, selector: #selector(_observeVolumeNotification(_:)), name: NSWorkspace.didRenameVolumeNotification, object: nil)

        NSLog("Burner allocated")
    }

    @objc(_observeVolumeNotification:)
    func _observeVolumeNotification(_ notification: Notification) {
        willChangeValue(forKey: "volumes")
        didChangeValue(forKey: "volumes")
    }

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override func windowDidLoad() {
        super.windowDidLoad()
        NSLog("BurnViewer did load")
        browserWindow?.browser._burnerWindowController = self

        window?.delegate = self
        setup(nil)

        compressionMode?.selectCell(withTag: BurnOptions(preferences).compressionMode)
    }

    deinit {
        windowWillClose = true

        runBurnAnimation = false

        NSWorkspace.shared.notificationCenter.removeObserver(self)

        NSLog("Burner dealloc")
    }

    // MARK: -

    @objc(extractFileNames:)
    public func extractFileNames(_ filenames: [Any]!) -> [Any]! {
        var isDir: ObjCBool = false

        let fileNames = NSMutableArray()
        for case let fname as String in (filenames ?? []) {
            autoreleasepool {
                let manager = FileManager.default
                if manager.fileExists(atPath: fname, isDirectory: &isDir) && isDir.boolValue {
                    let direnum = manager.enumerator(atPath: fname)
                    //Loop Through directories
                    while let pname = direnum?.nextObject() as? String {
                        let pathName = (fname as NSString).appendingPathComponent(pname) //make pathanme
                        if manager.fileExists(atPath: pathName, isDirectory: &isDir) && !isDir.boolValue {
                            //check for directory
                            if DicomFile.isDICOMFile(pathName) {
                                fileNames.add(pathName)
                            }
                        }
                    } //while pname

                } //if
                else if DicomFile.isDICOMFile(fname) { //Pathname
                    fileNames.add(fname)
                }
            }
        } //while
        return fileNames as? [Any]
    }

    //Actions
    @IBAction @objc(burn:)
    public func burn(_ sender: Any?) {
        if !(isExtracting || isSettingUpBurn || burning) {
            cancelled = false

            sizeField?.stringValue = ""
            // Whatever ends this before the burn starts, the window waits again with the size.
            defer { if !isSettingUpBurn { estimateFolderSize(nil) } }

            cdName = nameField?.stringValue

            if (cdName as NSString?)?.length ?? 0 <= 0 {
                cdName = "UNTITLED"
            }

            removeWorkspace()

            writeVolumePath = nil

            writeDMGPath = nil
            writeDMG = false

            anonymizationTags = nil

            // The options the burn starts with: the window's controls are disabled
            // from here until it ends, and the burn thread reads these.
            var options = BurnOptions(preferences)

            guard IncompleteStudyMarks.shared.confirmsLeaving(rows(dbObjectsID as? [Any]), title: NSLocalizedString("Burn Warning", comment: "")) else {
                return
            }

            // This medium only: the option stays on, for when the folder is back.
            if options.lacksSupplementaryFolder {
                guard Self.burnsWithoutSupplementaryFolder(options.supplementaryFolderPath) else {
                    return
                }
                options.includesSupplementaryFolder = false
            }

            // Asked, and said, before the fields are asked for.
            includesDocuments = false
            if let documents = anonymizableContent(anonymized: options.anonymized)?.documents, documents.count > 0 {
                switch documents.choose() {
                case .leaveOut: break
                case .include: includesDocuments = true
                case .cancel:
                    return
                }
            }
            if options.anonymized && mediaContent(anonymized: true).files.isEmpty {
                _ = HorosAlertPanel.run(title: NSLocalizedString("Burn Warning", comment: ""),
                                        message: NSLocalizedString("There are no files to burn. The ROIs, annotations, reports and window layouts the app keeps in a study identify the patient and do not go on an anonymized medium.", comment: "Burn window, with the anonymization on"),
                                        defaultButton: NSLocalizedString("OK", comment: ""),
                                        alternateButton: nil, otherButton: nil)
                return
            }

            if options.anonymized {
                let panelController = Anonymization.showPanel(forDefaultsKey: "AnonymizationFields", modalFor: window, modalDelegate: nil, didEnd: nil, representedObject: nil)

                if Int64(panelController?.end ?? 0) == Int64(AnonymizationPanelCancel.rawValue) {
                    return
                }

                // Asked here, before the burn takes the fields to its thread.
                let media = mediaContent(anonymized: true), paths = media.files as? [String] ?? []
                let images = rows(media.dbObjectsID).map { $0 as? DicomImage }
                guard let tags = AnonymizationIdentityLeft.confirm(panelController?.anonymizationViewController?.tagsValues() as NSArray?, paths: paths,
                                                                   images: images.count == paths.count ? images : []) else { return }
                anonymizationTags = tags
            } else {
                anonymizedFiles = nil
            }

            buttonsDisabled = true

            if let exception = HorosObjCException.caught({
                if let cdName = self.cdName, (cdName as NSString).length > 0 {
                    self.runBurnAnimation = true

                    if options.destination == Int(USBKey.rawValue) {
                        self.writeVolumePath = nil
                        if self.selectedUSB != UInt(bitPattern: NSNotFound) && self.selectedUSB < UInt(self.volumes().count) {
                            self.writeVolumePath = self.volumes()[Int(self.selectedUSB)] as? String
                        }

                        if self.writeVolumePath == nil {
                            HorosAlertPanel.runCritical(title: NSLocalizedString("USB Writing", comment: ""), message: NSLocalizedString("No destination selected.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)

                            self.buttonsDisabled = false
                            self.runBurnAnimation = false
                            self.burning = false
                            return
                        }

                        // Asked before the user agrees to the volume being emptied, and
                        // before the files are prepared: a volume the application may not
                        // write on is said now, with nothing changed on it.
                        if let volumePath = self.writeVolumePath, self.volumeTakesFiles(volumePath) == false {
                            self.buttonsDisabled = false
                            self.runBurnAnimation = false
                            self.burning = false
                            return
                        }

                        let answer = BurnerWindowController.volumeErasureQuestion(self.writeVolumePath ?? "(null)").runModal()
                        if BurnerWindowController.erasesVolume(answer) == false {
                            self.buttonsDisabled = false
                            self.runBurnAnimation = false
                            self.burning = false
                            return
                        }
                    }

                    if options.destination == Int(DMGFile.rawValue) {
                        let savePanel = NSSavePanel()
                        savePanel.canSelectHiddenExtension = true
                        savePanel.allowedContentTypes = [UTType(filenameExtension: "dmg")!]
                        savePanel.title = "Save as DMG"
                        savePanel.nameFieldStringValue = cdName

                        if savePanel.runModal() == .OK {
                            self.writeDMGPath = savePanel.url?.path
                            self.writeDMG = self.writeDMGPath != nil
                        } else {
                            self.buttonsDisabled = false
                            self.runBurnAnimation = false
                            self.burning = false
                            return
                        }
                    }

                    self.password = ""

                    if options.encrypted {
                        var result = NSApplication.ModalResponse(rawValue: 0)
                        ZIPEncryptionChoice.show(in: self.passwordWindow)
                        repeat {
                            self.window!.beginSheet(self.passwordWindow, completionHandler: nil)

                            result = NSApp.runModal(for: self.passwordWindow)
                            self.passwordWindow.makeFirstResponder(nil)

                            self.passwordWindow.sheetParent?.endSheet(self.passwordWindow)
                            self.passwordWindow.orderOut(self)
                        } while ((self.password as NSString?)?.length ?? 0) < 8 && result == .stop

                        if result == .stop {

                        } else {
                            self.buttonsDisabled = false
                            self.runBurnAnimation = false
                            self.burning = false
                            return
                        }
                    }

                    // The volume leaves the sources and is not read as a disc that
                    // arrived while it is written: the copy ends by renaming it, with
                    // the studies on it, and the question about a mounted disc would
                    // come for the medium just written, and keep this window open.
                    if let volumePath = self.writeVolumePath {
                        self.browserWindow?.browser.sourceList.beginWriting(volumeAtPath: volumePath)
                    }

                    // What the thread needs is taken here, on the main thread.
                    self.isSettingUpBurn = true
                    let t = Thread(target: self, selector: #selector(self.performBurn(_:)), object: self.burnJob(options))
                    t.name = NSLocalizedString("Burning...", comment: "")
                    ThreadsManager.default().addThreadAndStart(t)
                } else {
                    _ = HorosAlertPanel.run(title: NSLocalizedString("Burn Warning", comment: ""),
                                            message: NSLocalizedString("Please add CD name", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""),
                                            alternateButton: nil, otherButton: nil)

                    self.buttonsDisabled = false
                    self.runBurnAnimation = false
                    self.burning = false
                    return
                }
            }) {
                NSLog("*** exception: %@", exception)
            }
        }
    }

    /// Asks whether to make a medium without the supplementary folder, which
    /// cannot be read now.
    private static func burnsWithoutSupplementaryFolder(_ path: String?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The supplementary folder is not available", comment: "Burn window")
        alert.informativeText = String(format: NSLocalizedString("The folder to include in every medium cannot be read:\n%@\n\nIf it is on a disk or a server that is not connected, connect it and burn again. Otherwise, choose the folder again in the CD/DVD preferences.", comment: "Burn window; %@ is the path of the folder"), path ?? "")
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Continue Without the Folder", comment: "Burn window"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// What the burn thread needs from the window, taken on the main thread
    /// before the thread starts, with the options in the preferences now
    /// unless the burn read them already.
    private func burnJob(_ options: BurnOptions? = nil) -> BurnJob {
        let options = options ?? BurnOptions(preferences)
        // The window may be open for long: the reports go as they are now, in
        // the files of the SRs it took.
        let images = rows(dbObjectsID as? [Any]).compactMap { $0 as? DicomImage }
        if !options.anonymized, let browser = browserWindow?.browser {
            _ = browser.reports.archivingReports(of: images)
        }
        let content = mediaContent(anonymized: options.anonymized)
        return BurnJob(files: content.files as NSArray,
                       readers: sources.map(\.reader),
                       dbObjectsID: content.dbObjectsID ?? [],
                       originalDbObjectsID: originalDbObjectsID as? [Any] ?? [],
                       anonymizationTags: anonymizationTags?.copy() as? NSArray,
                       openedReports: options.addsReports ? browserWindow?.browser.reports.openedSharedReports(for: images) ?? OpenedSharedReports() : OpenedSharedReports(),
                       workspace: mediaWorkspace.path,
                       folder: folderToBurn(),
                       name: cdName,
                       options: options,
                       writeDMGPath: writeDMGPath,
                       writeVolumePath: writeVolumePath,
                       compressionMode: compressionMode?.selectedTag() ?? 0,
                       password: password,
                       strongEncryption: preferences[ApplicationPreferences.strongZIPEncryption])
    }

    /// Takes the objects of the window's files, by their IDs, and the databases
    /// they are of, as they are now. A plug-in may give the IDs, or their URIs.
    private func takeObjects(_ managedObjects: [Any]?) {
        let shown = browserWindow?.database
        let identifiers = (managedObjects ?? []).map { object -> Any in
            if let object = object as? NSManagedObject { return object.objectID }
            return object is NSManagedObjectID ? object : (shown?.object(withID: object) as? NSManagedObject)?.objectID ?? object
        }
        dbObjectsID = NSMutableArray(array: identifiers)
        originalDbObjectsID = NSMutableArray(array: identifiers)
        sources = DICOMFolderExport.databases(of: identifiers.compactMap { $0 as? NSManagedObjectID }).compactMap { database in
            guard let context = database.managedObjectContext, let reader = database.privateQueueIndependentDatabase() as? DicomDatabase else { return nil }
            return ObjectSource(context: context, reader: reader)
        }
    }

    /// The objects of the window with these IDs, in step with them.
    private func rows(_ identifiers: [Any]?) -> [NSManagedObject?] {
        Self.objects(withIDs: identifiers ?? [], in: sources.map(\.context))
    }

    /// The objects `identifiers` name, in step with them, each read in the one
    /// of `contexts` whose store holds it: nil for one that is no longer there.
    nonisolated private static func objects(withIDs identifiers: [Any], in contexts: [NSManagedObjectContext]) -> [NSManagedObject?] {
        identifiers.map { identifier in
            guard let objectID = identifier as? NSManagedObjectID, let coordinator = objectID.persistentStore?.persistentStoreCoordinator,
                  let context = contexts.first(where: { $0.persistentStoreCoordinator === coordinator }) else { return nil }
            return try? context.existingObject(with: objectID)
        }
    }

    /// The files of a burn and their database objects, in step: those of the
    /// window, on an anonymized medium without the app's own structured reports
    /// and, unless the user includes them, the other documents.
    /// The window keeps them: it can burn again without the anonymization.
    private func mediaContent(anonymized: Bool) -> (files: [Any], dbObjectsID: [Any]?) {
        guard let content = anonymizableContent(anonymized: anonymized) else { return (files as? [Any] ?? [], dbObjectsID as? [Any]) }
        if includesDocuments { return (content.files, content.dbObjectsID) }
        return (content.documents.others.map { content.files[$0] }, content.documents.others.map { content.dbObjectsID[$0] })
    }

    /// The files an anonymized medium can have, and the documents among them:
    /// all but the app's own structured reports. Anonymizing replaces fields of
    /// the header, and these have the patient's name and identifiers, or the
    /// whole report, in their content. An object the database no longer finds
    /// stays, and the burn stops for it. Nil when the medium is not
    /// anonymized or the window has no objects for its files.
    private func anonymizableContent(anonymized: Bool) -> (files: [Any], dbObjectsID: [Any], documents: AnonymizationDocuments)? {
        let paths = files as? [Any] ?? []
        guard anonymized, let objects = dbObjectsID as? [Any], objects.count == paths.count else { return nil }
        let ownReports = ExportSeriesFilter.ownReports(reportClasses: DICOMSOPClass.structuredReportSyntaxes())
        var kept: (files: [Any], dbObjectsID: [Any], images: [DicomImage?]) = ([], [], [])
        for ((path, object), image) in zip(zip(paths, objects), rows(objects)) {
            if let image, ownReports.evaluate(with: image) { continue }
            kept.files.append(path)
            kept.dbObjectsID.append(object)
            kept.images.append(image as? DicomImage)
        }
        return (kept.files, kept.dbObjectsID, AnonymizationDocuments(of: kept.images))
    }

    // MARK: - Burn thread

    /// The input of a burn: the files, the database objects, the anonymization
    /// tags, the folder and its name, the options of the preferences, the paths
    /// chosen for the destination, the compression mode and the password.
    /// Taken on the main thread by -burnJob and read by the burn thread instead
    /// of the window; immutable, its arrays copies.
    private final class BurnJob: @unchecked Sendable {
        let files: NSArray
        /// The databases the objects are of, for the burn thread.
        let readers: [DicomDatabase]
        let dbObjectsID: [Any]
        let originalDbObjectsID: [Any]
        /// The reports of a shared database opened here: those that may be
        /// older than the one of the other computer, and those edited here that
        /// it does not have.
        let openedReports: OpenedSharedReports
        let anonymizationTags: NSArray?
        /// The private folder of the burn, removed whole, and the one in it
        /// that is put on the medium and names it.
        let workspace: String
        let folder: String
        let name: String?
        let options: BurnOptions
        let writeDMGPath: String?
        let writeVolumePath: String?
        let compressionMode: Int
        let password: String?
        let strongEncryption: Bool

        init(files: NSArray, readers: [DicomDatabase], dbObjectsID: [Any], originalDbObjectsID: [Any], anonymizationTags: NSArray?,
             openedReports: OpenedSharedReports, workspace: String, folder: String, name: String?, options: BurnOptions, writeDMGPath: String?,
             writeVolumePath: String?, compressionMode: Int, password: String?, strongEncryption: Bool) {
            self.files = files
            self.readers = readers
            self.dbObjectsID = dbObjectsID
            self.originalDbObjectsID = originalDbObjectsID
            self.openedReports = openedReports
            self.anonymizationTags = anonymizationTags
            self.workspace = workspace
            self.folder = folder
            self.name = name
            self.options = options
            self.writeDMGPath = writeDMGPath
            self.writeVolumePath = writeVolumePath
            self.compressionMode = compressionMode
            self.password = password
            self.strongEncryption = strongEncryption
        }
    }

    /// The burn thread, started by -burn: with the BurnJob it took. nonisolated,
    /// so that the @objc thunk does not trap when the thread calls it.
    /// The thread reads only the job; what the window shows - the state its
    /// bindings observe, the alert, the sound, the close - is published on the
    /// main thread, in order, through the main queue. Called without a
    /// job, it takes one from the window first.
    @objc(performBurn:)
    nonisolated public func performBurn(_ object: Any?) {
        let job = (object as? BurnJob) ?? onMainActorSync { () -> BurnJob in
            self.isSettingUpBurn = true
            return self.burnJob()
        }

        autoreleasepool {
            // The burn reads its images on private-queue contexts, one for each of
            // their databases, on the queues of all of them.
            let readers = job.readers
            DICOMFolderExport.perform(on: readers[...]) {
                for reader in readers {
                    // Retained and never released, as before.
                    _ = Unmanaged.passUnretained(reader).retain()
                    // What an earlier burn of the window read may have changed.
                    reader.managedObjectContext?.refreshAllObjects()
                }

                let contexts = readers.compactMap { $0.managedObjectContext }
                let found = Self.objects(withIDs: job.dbObjectsID, in: contexts), originals = Self.objects(withIDs: job.originalDbObjectsID, in: contexts)
                let missing = max(found.count(where: { $0 == nil }), originals.count(where: { $0 == nil }))
                let dbObjects: NSMutableArray? = NSMutableArray(array: found.compactMap { $0 })
                let originalDbObjects: NSMutableArray? = NSMutableArray(array: originals.compactMap { $0 })
                self.dbObjects = dbObjects
                self.originalDbObjects = originalDbObjects

                if let exception = HorosObjCException.caught({
                    for reader in readers { job.openedReports.associateEditedDocuments(in: reader) }
                    var files = job.files
                    var discPanelOwnsFiles = false
                    defer {
                        // File and volume writes finish on this worker. A
                        // physical disc panel continues reading after return.
                        if !discPanelOwnsFiles {
                            try? FileManager.default.removeItem(atPath: job.workspace)
                            try? FileManager.default.removeItem(atPath: job.workspace + "-anonymous")
                        }
                    }

                    if missing == 0, let anonymizationTags = job.anonymizationTags {
                        var anonymizationError: NSError?
                        let anonOut = Anonymization.anonymizeFiles(job.files, dicomImages: dbObjects, toPath: job.workspace + "-anonymous", withTags: anonymizationTags, error: &anonymizationError)
                        if anonOut == nil {
                            // A requested anonymized burn must never fall back to the source files.
                            let anonymizationError = anonymizationError
                            onMainActor {
                                self.isSettingUpBurn = false
                                self.buttonsDisabled = false
                                self.runBurnAnimation = false
                                self.burning = false
                                self.estimateFolderSize(nil)
                                if !(anonymizationError?.domain == NSCocoaErrorDomain && anonymizationError?.code == NSUserCancelledError) {
                                    AnonymizationErrorPresenter.present(error: anonymizationError)
                                }
                            }
                            return
                        }

                        files = anonOut!.allValues as NSArray
                        // The window keeps its own copy.
                        nonisolated(unsafe) let anonymizedFiles = files.mutableCopy() as? NSMutableArray
                        onMainActor { self.anonymizedFiles = anonymizedFiles }
                    }

                    // The files are all there, by their paths: a medium with them would
                    // look whole, without the reports and the pages of what is missing.
                    let preparationFailure = missing == 0
                        ? self.prepareContent(job, files: files, dbObjects: dbObjects, originalDbObjects: originalDbObjects)
                        : String(format: NSLocalizedString("Images of this burn that can no longer be read in their database: %ld. Nothing was written. Close this window, select the studies again, then burn them.", comment: "Burn window: images deleted, or their database gone, since it was opened"), missing)

                    onMainActor {
                        self.isSettingUpBurn = false
                        self.burning = true
                    }

                    var failed = preparationFailure != nil && !self.cancelled
                    var burnFailure = preparationFailure
                    var volumeKeepsPrevious = false

                    if !failed && FileManager.default.fileExists(atPath: job.folder) && self.cancelled == false {
                        if files.count != 0 {
                            switch job.options.destination {
                            case Int(DMGFile.rawValue):
                                let result = BurnerWindowController.makeDiskImage(job.writeDMGPath, from: job.folder, cancelled: { self.cancelled })
                                if result.written == false {
                                    failed = true
                                    burnFailure = result.failure
                                }

                            case Int(CDDVD.rawValue):
                                // Disc Recording's panels, on the main thread once the state above is
                                // published; outside the main queue block, as they are modal.
                                discPanelOwnsFiles = true
                                onMainActor {
                                    self.performSelector(onMainThread: #selector(self.burnCD(_:)), with: nil, waitUntilDone: false)
                                }
                                return

                            case Int(USBKey.rawValue):
                                let result = BurnerWindowController.copyToVolume(job.writeVolumePath, from: job.folder, name: job.name, cancelled: { self.cancelled })
                                if result.written == false {
                                    failed = true
                                    burnFailure = result.failure
                                    volumeKeepsPrevious = result.keepsPrevious
                                }

                            default:
                                break
                            }
                        }
                    }

                    let result = (failed: failed, failure: burnFailure, keepsPrevious: volumeKeepsPrevious)
                    onMainActor {
                        self.failed = result.failed
                        self.burnFailure = result.failure
                        self.browserWindow?.browser.sourceList.endWritingVolumes()

                        self.buttonsDisabled = false
                        self.runBurnAnimation = false
                        self.burning = false

                        if self.failed {
                            // A medium that was not written must not sound and look like one that
                            // was. The window stays open, so the destination can be changed and
                            // the burn tried again.
                            let message = self.burnFailure ?? NSLocalizedString("The files were not written.", comment: "")
                            onMainRunLoop {
                                let alert = NSAlert()
                                alert.messageText = result.keepsPrevious
                                    ? NSLocalizedString("Files of the previous contents are still on the volume", comment: "Burn window: the new files were written, but not everything the volume had could be deleted")
                                    : NSLocalizedString("The medium was not created", comment: "")
                                alert.informativeText = message
                                alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
                                alert.runModal()
                            }
                        } else if self.cancelled == false {
                            // Finished ! Close the window....

                            NSSound(named: "Glass.aiff")?.play()
                            self.window?.performSelector(onMainThread: #selector(NSWindow.performClose(_:)), with: self, waitUntilDone: false)
                        }
                        if self.failed || self.cancelled { self.estimateFolderSize(nil) }
                    }
                }) {
                    NSLog("*** exception: %@", exception)
                    // Or the window could neither burn again nor close, and it keeps another from opening.
                    onMainActor {
                        self.browserWindow?.browser.sourceList.endWritingVolumes()
                        self.isSettingUpBurn = false
                        self.buttonsDisabled = false
                        self.runBurnAnimation = false
                        self.burning = false
                        self.estimateFolderSize(nil)
                    }
                }
            }
        }
    }

    @IBAction @objc(setAnonymizedCheck:)
    public func setAnonymizedCheck(_ sender: Any?) {
        // An anonymized medium has fewer files.
        includesDocuments = false
        estimateFolderSize(sender)
        if anonymizedCheckButton?.state == .on {
            if (nameField?.stringValue as NSString?)?.isEqual(to: defaultTitle()) == true {
                setCDTitle(String(format: "Archive-%@", BurnerWindowController.calendarDescription(Date(), "%Y%m%d")))
            }
        }
    }

    @objc(setCDTitle:)
    public func setCDTitle(_ title: String!) {
        if let title = title {
            cdName = ((title as NSString).uppercased as NSString).filenameString() as String
            nameField?.stringValue = cdName ?? ""
        }
    }

    @IBAction @objc(setCDName:)
    public func setCDName(_ sender: Any?) {
        let name = (nameField?.stringValue as NSString?)?.uppercased
        setCDTitle(name)
    }

    @objc(folderToBurn)
    public func folderToBurn() -> String! {
        return ExportWorkspace.mediaRoot(named: cdName, in: mediaWorkspace).path
    }

    /// What a burn of the window left, whatever name its disc had.
    private func removeWorkspace() {
        try? FileManager.default.removeItem(at: mediaWorkspace)
        try? FileManager.default.removeItem(atPath: mediaWorkspace.path + "-anonymous")
    }

    @objc(volumes)
    public func volumes() -> [Any]! {
        let keys: Set<URLResourceKey> = [.volumeIsRemovableKey, .volumeIsReadOnlyKey]
        let removeableMedia = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: []) ?? []
        let array = NSMutableArray()

        for mediaURL in removeableMedia {
            guard let values = try? mediaURL.resourceValues(forKeys: keys) else { continue }
            // Unmountable is distinct from ejectable. This current workspace
            // API preserves the original writing-destination eligibility.
            var isUnmountable: ObjCBool = false
            NSWorkspace.shared.getFileSystemInfo(forPath: mediaURL.path, isRemovable: nil, isWritable: nil, isUnmountable: &isUnmountable, description: nil, type: nil)
            if values.volumeIsRemovable == true && values.volumeIsReadOnly == false && isUnmountable.boolValue {
                array.add(mediaURL.path)
            }
        }

        return array as? [Any]
    }

    @objc(saveOnVolume)
    public func saveOnVolume() -> Bool {
        let result = BurnerWindowController.copyToVolume(writeVolumePath, from: folderToBurn(), name: cdName)
        if result.written == false {
            burnFailure = result.failure
        }
        return result.written
    }

    /// Where System Settings lists the applications that may use removable volumes.
    nonisolated private static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")

    /// The sentence for a volume that did not take a file, which says that nothing
    /// on it was changed and, where the user can do something about it, what.
    nonisolated private static func volumeRefusalMessage(_ refusal: VolumeWriteProbe.Refusal, volumePath: String) -> String {
        switch refusal {
        case .notPermitted where SandboxFileAccess.isSandboxed:
            return String(format: NSLocalizedString("IsiX DICOM Viewer was not given access to %@, and nothing on it was changed. Start again and, in the panel that opens, select the volume itself.", comment: ""), volumePath)
        case .notPermitted:
            return String(format: NSLocalizedString("macOS did not let IsiX DICOM Viewer write on %@, and nothing on it was changed. Allow IsiX DICOM Viewer to use removable volumes in System Settings > Privacy & Security > Files & Folders, then start again.", comment: ""), volumePath)
        case .accessDenied:
            return String(format: NSLocalizedString("The permissions of %@ do not let this account write on it, and nothing on it was changed.", comment: ""), volumePath)
        case .readOnly:
            return String(format: NSLocalizedString("%@ is read-only, and nothing on it was changed.", comment: ""), volumePath)
        case .other(let errorNumber):
            return String(format: NSLocalizedString("%@ did not take a test file (%@), and nothing on it was changed.", comment: ""), volumePath, String(cString: strerror(errorNumber)))
        }
    }

    /// The question before a volume is emptied. No key answers Erase: Burn, the
    /// step before, is pressed with Return, and what the volume has is kept
    /// nowhere else. Escape answers Cancel.
    static func volumeErasureQuestion(_ volumePath: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("USB Writing", comment: "")
        alert.informativeText = String(format: NSLocalizedString("The ENTIRE content of the selected media (%@) will be deleted, before writing the new data. Do you confirm?", comment: ""), volumePath)
        let erase = alert.addButton(withTitle: NSLocalizedString("Erase", comment: ""))
        erase.hasDestructiveAction = true
        // The mark alone does not take Return from the first button on every macOS.
        erase.keyEquivalent = ""
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "")).keyEquivalent = "\u{1b}"
        return alert
    }

    /// Whether the answer to `volumeErasureQuestion` is Erase.
    static func erasesVolume(_ response: NSApplication.ModalResponse) -> Bool {
        response == .alertFirstButtonReturn
    }

    /// Whether the volume takes a file. The App Sandbox lets the application write
    /// only where the user pointed in a panel, and a volume chosen in the window's
    /// menu is not one of those places: there the user is first asked for it.
    /// A volume that does not take it is said here, with the way to the privacy
    /// settings when they are what keeps the application from it.
    private func volumeTakesFiles(_ volumePath: String) -> Bool {
        var refusal = VolumeWriteProbe.refusal(writingTo: volumePath)
        if refusal == .notPermitted && SandboxFileAccess.isSandboxed {
            let message = String(format: NSLocalizedString("To write on %@, IsiX DICOM Viewer needs your permission: select the volume and click Allow.", comment: ""), volumePath)
            guard SandboxFileAccess.ask(forVolume: volumePath, message: message) != nil else { return false }
            refusal = VolumeWriteProbe.refusal(writingTo: volumePath)
        }
        guard let refusal else { return true }

        NSLog("****** the volume %@ did not take a file: %@", volumePath, String(describing: refusal))
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("USB Writing", comment: "")
        alert.informativeText = BurnerWindowController.volumeRefusalMessage(refusal, volumePath: volumePath)
        if refusal == .notPermitted && SandboxFileAccess.isSandboxed == false, let url = BurnerWindowController.privacySettingsURL {
            alert.addButton(withTitle: NSLocalizedString("Open Privacy Settings", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(url)
            }
        } else {
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
        }
        return false
    }

    /// Stage every file before replacing the confirmed volume contents.
    nonisolated private static func copyToVolume(_ writeVolumePath: String?, from folder: String, name: String?, cancelled: () -> Bool = { false }) -> (written: Bool, failure: String?, keepsPrevious: Bool) {
        let writeVolume = (writeVolumePath ?? "") as NSString
        if let refusal = VolumeWriteProbe.refusal(writingTo: writeVolumePath ?? "") {
            return (false, volumeRefusalMessage(refusal, volumePath: writeVolumePath ?? "(null)"), false)
        }
        do {
            try ExportPublication.writeMedium(from: URL(fileURLWithPath: folder), to: writeVolume as String, cancelled: cancelled)
        } catch let error as ExportPublication.PreviousContentsLeft {
            // The volume may still have images of another patient: it is not
            // renamed, nor ejected as one that is ready.
            return (false, error.localizedDescription, true)
        } catch {
            return (false, String(format: NSLocalizedString("The files could not be copied to %@: %@", comment: ""), writeVolume as String, error.localizedDescription), false)
        }

        var newName = name ?? ""

        renameVolume(writeVolumePath, to: newName)

        //Did we succeed? Basic MS-DOS FAT support only CAPITAL letters and maximum of 10 characters...
        if FileManager.default.fileExists(atPath: (writeVolume.deletingLastPathComponent as NSString).appendingPathComponent(newName)) == false {
            if (newName as NSString).length > 10 {
                newName = (newName as NSString).substring(to: 10)
            }

            renameVolume(writeVolumePath, to: (newName as NSString).uppercased)

            if FileManager.default.fileExists(atPath: (writeVolume.deletingLastPathComponent as NSString).appendingPathComponent(newName)) == false {
                newName = "DICOM"

                renameVolume(writeVolumePath, to: newName)
            }
        }

        // A volume that kept its name through every rename is ejected under it.
        let renamedPath = (writeVolume.deletingLastPathComponent as NSString).appendingPathComponent(newName)
        let ejectedPath = FileManager.default.fileExists(atPath: renamedPath) ? renamedPath : writeVolume as String
        NSWorkspace.shared.unmountAndEjectDevice(atPath: ejectedPath)

        NSLog("Ejecting new DICOM Volume: %@", ejectedPath)

        return (true, nil, false)
    }

    // diskutil used to be waited for by polling -isRunning with no deadline, three
    // times over, on the thread doing the burn.
    @objc(renameVolumeTo:)
    public func renameVolume(to name: String!) {
        BurnerWindowController.renameVolume(writeVolumePath, to: name)
    }

    nonisolated private static func renameVolume(_ writeVolumePath: String?, to name: String?) {
        let rename = Process()
        rename.launchPath = "/usr/sbin/diskutil"
        // +arrayWithObjects: ends at the first nil.
        var arguments = ["rename"]
        if let writeVolumePath = writeVolumePath {
            arguments.append(writeVolumePath)
            if let name = name { arguments.append(name) }
        }
        rename.arguments = arguments

        var taskError: NSError?
        if HorosRunTaskUntilExit(rename, 120, &taskError) == false {
            NSLog("****** renaming the volume did not finish: %@", taskError?.localizedDescription ?? "(null)")
        }

        Thread.sleep(forTimeInterval: 1)
    }

    @objc(burnCD:)
    public func burnCD(_ object: Any?) {
        if Thread.isMainThread == false {
            NSLog("******* THIS SHOULD BE ON THE MAIN THREAD: burnCD")
        }

        sizeInMb = getSizeOfDirectory(folderToBurn()).int32Value / 1024

        let track = DRTrack(forRootFolder: BurnerWindowController.factory(DRFolder.self, "folderWithPath:", folderToBurn()))

        if let track = track, let bsp = BurnerWindowController.factory(DRBurnSetupPanel.self, "setupPanel") {

            bsp.delegate = self

            if bsp.run() == NSApplication.ModalResponse.OK.rawValue {
                let bpp = BurnerWindowController.factory(DRBurnProgressPanel.self, "progressPanel")
                bpp?.delegate = self
                bpp?.beginProgressSheet(for: bsp.burnObject(), layout: track, modalFor: window)

                return
            }
        }

        buttonsDisabled = false
        runBurnAnimation = false
        burning = false
        estimateFolderSize(nil)
    }

    // MARK: -

    @objc(validateMenuItem:)
    public func validateMenuItem(_ sender: Any?) -> Bool {
        if (sender as AnyObject?)?.action == #selector(NSApplication.terminate(_:)) {
            return burning == false // No quitting while a burn is going on
        }

        return true
    }

    public override func setupPanel(_ aPanel: DRSetupPanel!, deviceContainsSuitableMedia device: DRDevice!, promptString prompt: AutoreleasingUnsafeMutablePointer<NSString?>!) -> Bool {
        return assumeMainActor((device, prompt)) { (device, prompt) in
            let status = device.status() as NSDictionary?

            // [... longLongValue] * 2UL / 1024UL, stored into an int.
            let blocksFree = ((status?.object(forKey: DRDeviceMediaInfoKey) as? NSDictionary)?.object(forKey: DRDeviceMediaBlocksFreeKey) as? NSNumber)?.int64Value ?? 0
            let freeSpace = Int32(truncatingIfNeeded: UInt(bitPattern: Int(blocksFree)) &* 2 / 1024)

            if freeSpace > 0 && sizeInMb >= freeSpace {
                prompt.pointee = String(format: NSLocalizedString("The data to burn is larger than a media size (%d MB), you need a DVD to burn this amount of data (%d MB).", comment: ""), freeSpace, sizeInMb) as NSString
                cancelled = true
                return false
            } else if freeSpace > 0 {
                prompt.pointee = String(format: NSLocalizedString("Data to burn: %d MB (Media size: %d MB), representing %2.2f %%.", comment: ""), sizeInMb, freeSpace, Double(Float(sizeInMb)) * 100.0 / Double(Float(freeSpace))) as NSString
            }

            return true
        }
    }

    public override func burnProgressPanelWillBegin(_ aNotification: Notification!) {
        MainActor.assumeIsolated {
            burnAnimationIndex = 0
            runBurnAnimation = true
        }
    }

    public override func burnProgressPanelDidFinish(_ aNotification: Notification!) {

    }

    public override func burnProgressPanel(_ theBurnPanel: DRBurnProgressPanel!, burnDidFinish burn: DRBurn!) -> Bool {
        return assumeMainActor(burn) { burn in
            let burnStatus = burn.status() as NSDictionary?
            let state = burnStatus?.object(forKey: DRStatusStateKey) as? NSString
            var succeed = false

            if state?.isEqual(to: DRStatusStateFailed) == true {
                let errorStatus = burnStatus?.object(forKey: DRErrorStatusKey) as? NSDictionary
                let errorString = errorStatus?.object(forKey: DRErrorStatusErrorStringKey) as? String

                HorosAlertPanel.runCritical(title: NSLocalizedString("Burning failed", comment: ""), message: errorString ?? "(null)", defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            } else {
                succeed = true
                sizeField?.stringValue = NSLocalizedString("Burning is finished !", comment: "")
            }

            buttonsDisabled = false
            runBurnAnimation = false
            burning = false

            if succeed {
                window?.perform(#selector(NSWindow.performClose(_:)), with: nil, afterDelay: 1)
            } else {
                estimateFolderSize(nil)
            }

            return true
        }
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: Notification) {
        irisAnimationTimer?.invalidate()
        irisAnimationTimer = nil
        isIrisAnimation = false
        // The browser's copy of its burner, for a plugin built with an older
        // header of the former SDK: unretained, so taken back here.
        if let browser = browserWindow?.browser, browser._burnerWindowController === self { browser._burnerWindowController = nil }

        burnAnimationTimer?.invalidate()
        burnAnimationTimer = nil

        windowWillClose = true

        preferences.set(compressionMode?.selectedTag() ?? 0, for: ApplicationPreferences.burnCompressionMode)

        NSLog("Burner windowWillClose")

        // A burn that ended before its copy let no volume go.
        browserWindow?.browser.sourceList.endWritingVolumes()

        window?.delegate = nil

        isExtracting = false
        isSettingUpBurn = false
        burning = false
        runBurnAnimation = false

        // [self autorelease]: the reference the code that made it kept.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    @objc(windowShouldClose:)
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSLog("Burner windowShouldClose")

        if isExtracting || isSettingUpBurn || burning {
            return false
        } else {
            removeWorkspace()

            filesToBurn = nil
            files = nil
            anonymizedFiles = nil

            NSLog("Burner windowShouldClose YES")

            return true
        }
    }

    // MARK: -

    @objc(importFiles:)
    public func importFiles(_ filenames: [Any]!) {
    }

    @objc(defaultTitle)
    public func defaultTitle() -> String! {
        var title: String?

        if let files = files, files.count > 0 {
            let file = files.object(at: 0) as? String
            title = DicomFile.getDicomField("PatientsName", forFile: file)
        }

        if title == nil {
            title = "UNTITLED"
        }

        return ((title! as NSString).uppercased as NSString).filenameString() as String
    }

    @objc(setup:)
    public func setup(_ sender: Any?) {
        autoreleasepool {
            runBurnAnimation = false
            burnButton?.isEnabled = false
            isExtracting = true

            performSelector(onMainThread: #selector(estimateFolderSize(_:)), with: nil, waitUntilDone: true)
            isExtracting = false

            let irisTimer = Timer(timeInterval: 0.07, target: self, selector: #selector(irisAnimation(_:)), userInfo: nil, repeats: true)
            irisAnimationTimer = irisTimer
            isIrisAnimation = true
            RunLoop.current.add(irisTimer, forMode: .modalPanel)
            RunLoop.current.add(irisTimer, forMode: .default)

            let burnTimer = Timer(timeInterval: 0.07, target: self, selector: #selector(burnAnimation(_:)), userInfo: nil, repeats: true)
            burnAnimationTimer = burnTimer

            RunLoop.current.add(burnTimer, forMode: .modalPanel)
            RunLoop.current.add(burnTimer, forMode: .default)

            burnButton?.isEnabled = true

            var title: String?

            if _multiplePatients || BurnOptions(preferences).anonymized {
                title = String(format: "Archive-%@", BurnerWindowController.calendarDescription(Date(), "%Y%m%d"))
            } else {
                title = (defaultTitle() as NSString).uppercased
            }

            setCDTitle(title)
        }
    }

    // MARK: -

    @objc(addDICOMDIRUsingDCMTK_forFilesAtPaths:dicomImages:)
    func addDICOMDIRUsingDCMTK_forFiles(atPaths paths: [Any]!, dicomImages dimages: [Any]!) {
        DicomDir.createDicomDir(atDir: folderToBurn())
    }

    @objc(produceHtml:dicomObjects:)
    nonisolated func produceHtml(_ burnFolder: String!, dicomObjects originalDbObjects: NSMutableArray!) {
        // -exportQuicktimeInt:::, without the window: the class method is the one
        // made for any thread.
        BrowserController.exportQuicktime(imagesOfPages(in: originalDbObjects), burnFolder, true, browserWindow?.browser, nil)
    }

    /// The objects the HTML pages show: the images, not the PR nor the hidden DICOM SR.
    nonisolated private func imagesOfPages(in objects: NSMutableArray?) -> [DicomImage] {
        (objects ?? []).compactMap { $0 as? DicomImage }.filter {
            DicomStudy.displaySeries(withSOPClassUID: $0.series?.seriesSOPClassUID, andSeriesDescription: $0.series?.name)
        }
    }

    /// Adds the HTML pages of a burn. Without them the medium is not the one that
    /// was asked for: the user says whether it is made all the same, and false
    /// stops the burn. The question is asked from the run loop, which leaves the
    /// main queue served; this thread waits, with the queues of the databases
    /// opened for this burn alone, which the main thread never waits for.
    nonisolated private func addHTMLPages(to burnFolder: String, of objects: NSMutableArray?) -> Bool {
        let images = imagesOfPages(in: objects)
        let problem: String
        do {
            let pages = try SelectionMovieExport().writeSeries(of: images, to: burnFolder, html: true, browser: browserWindow?.browser, seriesPaths: nil)
            if pages.wroteFiles || images.isEmpty {
                SelectionMovieExport.present(pages.gaps)
                return true
            }
            problem = pages.gaps.first?.reason ?? CocoaError(.fileReadUnknown).localizedDescription
        } catch {
            problem = error.localizedDescription
        }
        return onMainRunLoopSync {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = NSLocalizedString("The HTML pages could not be made", comment: "Burn window")
            alert.informativeText = String(format: NSLocalizedString("%@\n\nThe medium can be made without the HTML pages, with everything else it was to have. If you stop, no medium is made.", comment: "Burn window; %@ is the error"), problem)
            alert.addButton(withTitle: NSLocalizedString("Stop", comment: "Burn window: make no medium"))
            alert.addButton(withTitle: NSLocalizedString("Continue Without HTML Pages", comment: "Burn window"))
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    @objc(getSizeOfDirectory:)
    nonisolated public func getSizeOfDirectory(_ path: String!) -> NSNumber! {
        if FileManager.default.fileExists(atPath: path ?? "") == false { return NSNumber(value: 0 as Int) }

        let attributes = (try? FileManager.default.attributesOfItem(atPath: path)) as NSDictionary?
        let fileType = attributes?.object(forKey: FileAttributeKey.type) as? NSString
        if fileType?.isEqual(to: FileAttributeType.typeSymbolicLink.rawValue) != true && fileType?.isEqual(to: FileAttributeType.typeUnknown.rawValue) != true {
            let args = ["-ks", path!]
            let fromPipe = Pipe()
            let fromDu = fromPipe.fileHandleForWriting
            let duTool = Process()

            duTool.launchPath = "/usr/bin/du"
            duTool.standardOutput = fromDu
            duTool.arguments = args

            var taskError: NSError?
            if HorosRunTaskUntilExit(duTool, 300, &taskError) == false {
                NSLog("****** du failed for %@: %@", path, taskError?.localizedDescription ?? "(null)")
            }

            // du prints "<KiB>\t<path>\n". The output used to be copied, without its length, into an
            // uninitialized 300-byte buffer and read back as a C string: the size came out as 0
            // whenever the bytes after it were not a terminator, and a long path overran the buffer.
            fromDu.closeFile()
            let duOutput = fromPipe.fileHandleForReading.readDataToEndOfFile()
            let size = NSString(data: duOutput, encoding: String.Encoding.utf8.rawValue)

            return NSNumber(value: UInt64(Swift.max(size?.longLongValue ?? 0, 0)))
        } else {
            return NSNumber(value: 0 as UInt64)
        }
    }

    @IBAction @objc(cancel:)
    public func cancel(_ sender: Any?) {
        NSApp.abortModal()
    }

    @IBAction @objc(ok:)
    public func ok(_ sender: Any?) {
        NSApp.stopModal()
    }

    @objc(cleanStringForFile:)
    nonisolated func cleanString(forFile sIn: String!) -> String! {
        var s = sIn as NSString?
        s = s?.replacingOccurrences(of: "/", with: "-") as NSString?
        s = s?.replacingOccurrences(of: ":", with: "-") as NSString?

        return s as String?
    }

    /// The medium's content from the window's current state; the burn thread
    /// prepares it from its BurnJob instead.
    @objc(prepareCDContent::)
    nonisolated public func prepareCDContent(_ dbObjects: NSMutableArray!, _ originalDbObjects: NSMutableArray!) {
        let (job, files) = onMainActorSync { () -> (BurnJob, NSArray) in
            let job = self.burnJob()
            return (job, (self.anonymizedFiles?.copy() as? NSArray) ?? job.files)
        }
        if let error = prepareContent(job, files: files, dbObjects: dbObjects, originalDbObjects: originalDbObjects) {
            onMainActor { self.failed = true; self.burnFailure = error }
        }
    }

    /// Copies `files` into the job's folder, with the DICOMDIR and what the
    /// preferences add, on the burn thread. Reads the job, not the window, and
    /// shows the final size on the main thread.
    nonisolated private func prepareContent(_ job: BurnJob, files: NSArray, dbObjects: NSMutableArray?, originalDbObjects: NSMutableArray?) -> String? {
        onMainActor { self.finalSizeField?.stringValue = "" }
        var failure: String?
        if let e = HorosObjCException.caught({
            do { try self.stageContent(job, files: files, dbObjects: dbObjects, originalDbObjects: originalDbObjects) }
            catch { failure = error.localizedDescription }
        }) {
            _N2LogExceptionImpl(e, false, "-[BurnerWindowController prepareCDContent::]")
            failure = e.reason ?? CocoaError(.fileWriteUnknown).localizedDescription
        }
        if failure != nil || cancelled {
            try? FileManager.default.removeItem(atPath: job.workspace)
        }
        return failure
    }

    nonisolated private func stageContent(_ job: BurnJob, files: NSArray, dbObjects: NSMutableArray?, originalDbObjects: NSMutableArray?) throws {
        let thread = Thread.current
        let selectedCompressionMode = job.compressionMode
        let options = job.options

        let enumerator: NSEnumerator? = files.objectEnumerator()

        let burnFolder = job.folder
        let subFolder = String(format: "%@/DICOM", burnFolder)
        let manager = FileManager.default
        var i: Int32 = 0

        guard files.count > 0 else { throw CocoaError(.fileNoSuchFile) }
        try manager.createDirectory(atPath: job.workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(atPath: burnFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(atPath: subFolder, withIntermediateDirectories: false)

        let newFiles = NSMutableArray()
        let compressedArray = NSMutableArray()
        let bigEndianFilesToConvert = NSMutableArray()

        while let file = enumerator?.nextObject() as? String, self.cancelled == false {
            try autoreleasepool {
                let newPath = String(format: "%@/%05d", subFolder, i)
                i += 1

                try manager.copyItem(atPath: file, toPath: newPath)

                if DicomFile.isDICOMFile(newPath) {
                    if (DicomFile.getDicomField("TransferSyntaxUID", forFile: newPath) as NSString?)?.isEqual(to: DCMTransferSyntax.explicitVRBigEndianUID) == true {
                        bigEndianFilesToConvert.add(newPath)
                    }

                    switch selectedCompressionMode {
                    case 0:
                        break

                    case 1:
                        compressedArray.add(newPath)

                    case 2:
                        compressedArray.add(newPath)

                    default:
                        break
                    }
                }

                newFiles.add(newPath)
            }
        }

        if bigEndianFilesToConvert.count != 0 {
            _ = DatabaseIngest.process.fileConverting(of: nil).convertNow(bigEndianFilesToConvert.map { "\($0)" }, mode: .decompress, into: nil)
        }

        var unlisted: [String] = []
        if newFiles.count > 0 && self.cancelled == false {
            // Any database converts the copies, which are of none.
            let ingest = DatabaseIngest.process
            let conversion = (job.readers.first ?? ingest.browserDatabase).map { ingest.fileConverting(of: $0) }
            // The conversion catches and logs what the Decompress
            // service and the database raise; a failed conversion
            // leaves the files as they were.
            switch selectedCompressionMode {
            case 1:
                // The user's lists stay as they are, for what arrives meanwhile.
                try? conversion?.convertInChunks(compressedArray.map { "\($0)" }, mode: .compress, into: nil,
                                                 compression: options.jpegInsteadOfJPEG2000 ? .losslessJPEG : .preferences)

            case 2:
                try? conversion?.convertInChunks(compressedArray.map { "\($0)" }, mode: .decompress, into: nil)

            default:
                break
            }

            thread.name = NSLocalizedString("Burning...", comment: "")
            thread.status = NSLocalizedString("Writing DICOMDIR...", comment: "")
            // What the DICOMDIR does not list goes on the medium all the same.
            unlisted = try DicomDir.index(folder: burnFolder).keys.map { burnFolder + "/" + $0 }
            if options.includesWeasis && !self.cancelled,
               PortableMedia.available(in: Bundle.main.resourceURL) {
                try DICOMFolderExport.installPortableViewer(at: burnFolder,
                    expected: Set(newFiles.compactMap { $0 as? String }).subtracting(unlisted), cancelled: { self.cancelled })
                // Keep the user's local configuration overrides within the supplied package.
                let resource = URL(fileURLWithPath: burnFolder).appendingPathComponent("weasis")
                for path in Horos.weasisCustomizationPaths().reversed() where manager.fileExists(atPath: path) {
                    let source = URL(fileURLWithPath: path)
                    try PortableMedia.checkTree(source)
                    guard let entries = manager.enumerator(atPath: path) else { throw CocoaError(.fileReadUnknown) }
                    while let relative = entries.nextObject() as? String {
                        if relative.hasSuffix(".DS_Store") { continue }
                        let dest = resource.appendingPathComponent(relative)
                        if entries.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                            try manager.createDirectory(at: dest, withIntermediateDirectories: true)
                        } else {
                            if manager.fileExists(atPath: dest.path) { try manager.removeItem(at: dest) }
                            try manager.copyItem(at: source.appendingPathComponent(relative), to: dest)
                        }
                    }
                }
            }

            if options.addsHTML && self.cancelled == false {
                thread.name = NSLocalizedString("Burning...", comment: "")
                thread.status = NSLocalizedString("Adding HTML pages...", comment: "")
                if !self.addHTMLPages(to: burnFolder, of: originalDbObjects) {
                    self.cancelled = true
                    return
                }
            }

            if options.includesSupplementaryFolder && self.cancelled == false {
                thread.name = NSLocalizedString("Burning...", comment: "")
                thread.status = NSLocalizedString("Adding Supplementary folder...", comment: "")
                // It was there when the burn started: gone since, it stops the burn
                // rather than leave a medium without it.
                guard let supplementaryBurnPath = options.usableSupplementaryFolder() else {
                    throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: options.supplementaryFolderPath ?? ""])
                }
                let source = URL(fileURLWithPath: supplementaryBurnPath)
                try PortableMedia.checkTree(source)
                for item in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                    if self.cancelled { throw CocoaError(.userCancelled) }
                    try manager.copyItem(at: item, to: URL(fileURLWithPath: burnFolder).appendingPathComponent(item.lastPathComponent))
                }
            }

            if options.addsReports && self.cancelled == false {
                thread.name = NSLocalizedString("Burning...", comment: "")
                thread.status = NSLocalizedString("Adding Reports...", comment: "")

                let studies = NSMutableArray()

                for im in dbObjects ?? [] {
                    let image = im as AnyObject
                    if image.value(forKeyPath: "series.study.reportURL") != nil {
                        if let study = image.value(forKeyPath: "series.study"), studies.contains(study) == false {
                            studies.add(study)
                        }
                    }
                }

                var skipped = 0
                for case let study as DicomStudy in studies {
                    if self.cancelled { break }
                    let modality = self.cleanString(forFile: study.value(forKey: "modality") as? String) ?? "(null)"
                    let date = self.cleanString(forFile: BrowserController.dateTime(withSecondsFormat: study.value(forKey: "date") as? Date)) ?? "(null)"
                    let report = MediaReport(folder: URL(fileURLWithPath: burnFolder), modality: modality, date: date)
                    do {
                        guard let path = study.value(forKey: "reportURL") as? String, !path.isEmpty else {
                            throw CocoaError(.fileReadInvalidFileName)
                        }
                        if let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased()) {
                            try report.download(url) { self.cancelled }
                        } else {
                            var pdfPath: String?
                            let fromItsSR = job.openedReports.rowsConvertingTheirSR.contains(study.objectID)
                            do {
                                pdfPath = try study.reportPDFInTmp(fromItsSR: fromItsSR)
                            } catch {
                                // The document here may be an earlier one: left out, and said, rather than burned.
                                if fromItsSR { throw error }
                                NSLog("Report not converted to PDF for the medium. Copying the original.")
                            }
                            defer {
                                if let pdfPath { try? manager.removeItem(atPath: pdfPath) }
                            }
                            if let pdfPath, !pdfPath.isEmpty, manager.fileExists(atPath: pdfPath) {
                                try manager.copyItem(atPath: pdfPath, toPath: report.destination(extension: "pdf").path)
                            } else {
                                try manager.copyItem(atPath: path, toPath: report.destination(extension: (path as NSString).pathExtension).path)
                            }
                        }
                    } catch {
                        if self.cancelled { break }
                        skipped += 1
                    }
                }
                if skipped > 0 && !self.cancelled {
                    let message = String(format: NSLocalizedString("Reports omitted from the medium: %ld. The remaining files will be included.", comment: ""), skipped)
                    onMainRunLoop {
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("Adding Reports...", comment: "")
                        alert.informativeText = message
                        alert.runModal()
                    }
                }
            }
        }

        if options.encrypted && !self.cancelled {
            defer { onMainActor { self.password = "" } }
            guard let password = job.password, !password.isEmpty else { throw CocoaError(.fileWriteNoPermission) }
            thread.status = NSLocalizedString("Encrypting...", comment: "")
            let archive = burnFolder + ".zip"
            defer { try? manager.removeItem(atPath: archive) }
            try ProtectedZipArchiver().archive(items: [burnFolder], to: archive, password: password, strongEncryption: job.strongEncryption,
                                               deletingSources: false)
            try manager.removeItem(atPath: burnFolder)
            try manager.createDirectory(atPath: burnFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try manager.moveItem(atPath: archive, toPath: (burnFolder as NSString).appendingPathComponent("encryptedDICOM.zip"))
            let instructions = job.strongEncryption
                ? NSLocalizedString("The images are encrypted with a password in this ZIP file: first, unzip this file to read the content. Use an unzip application that supports AES-256 to extract the files.", comment: "ReadMe.txt of an encrypted medium")
                : NSLocalizedString("The images are encrypted with a password in this ZIP file: first, unzip this file to read the content. Use an Unzip application to extract the files.", comment: "")
            try instructions.write(toFile: (burnFolder as NSString).appendingPathComponent("ReadMe.txt"), atomically: true, encoding: .utf8)
        }

        thread.name = NSLocalizedString("Burning...", comment: "")
        thread.status = String(format: NSLocalizedString("Writing %3.2fMB...", comment: ""), Double(Float(self.getSizeOfDirectory(burnFolder).int64Value / 1024)))

        let finalSize = String(format: NSLocalizedString("Final files size to burn: %3.2fMB", comment: ""), Double(Float(self.getSizeOfDirectory(burnFolder).int64Value / 1024)))
        onMainActor { self.finalSizeField?.stringValue = finalSize }
        if !unlisted.isEmpty && !self.cancelled {
            let count = unlisted.count
            // Not waited for: this thread has the queues of the databases.
            onMainRunLoop { DICOMFolderExport.presentUnlistedFiles(count: count) }
        }
    }

    @IBAction @objc(estimateFolderSize:)
    public func estimateFolderSize(_ sender: Any?) {
        var size = 0
        let manager = FileManager.default

        let options = BurnOptions(preferences)
        let media = mediaContent(anonymized: options.anonymized).files

        for file in media {
            let attributes = (file as? String).flatMap { try? manager.attributesOfItem(atPath: $0) }
            let bytes = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            size += Int(truncatingIfNeeded: bytes / 1024)
        }

        if options.includesWeasis {
            size += PortableMedia.packageBytes(in: Bundle.main.resourceURL) / 1024
        }

        // The size of the folder as the preference writes it, its tilde not expanded.
        if options.includesSupplementaryFolder && !options.lacksSupplementaryFolder {
            size += Int(getSizeOfDirectory(options.supplementaryFolderPath).int64Value)
        }

        sizeField?.stringValue = String(format: "%@ %d  %@ %3.2fMB", NSLocalizedString("No of files:", comment: ""), Int32(truncatingIfNeeded: media.count), NSLocalizedString("Files size (without compression):", comment: ""), Double(size) / 1024.0)
    }

    // MARK: -

    @objc(burnAnimation:)
    func burnAnimation(_ timer: Timer!) {
        if windowWillClose {
            return
        }

        if runBurnAnimation == false {
            return
        }

        if burnAnimationIndex > 11 {
            burnAnimationIndex = 0
        }

        let animation = String(format: "burn_anim%02d.tif", burnAnimationIndex)
        burnAnimationIndex += 1
        let image = NSImage(named: animation)
        burnButton?.image = image
    }

    @objc(irisAnimation:)
    public func irisAnimation(_ timer: Timer!) {
        if runBurnAnimation {
            return
        }

        if irisAnimationIndex > 17 {
            irisAnimationIndex = 0
        }

        let animation = String(format: "burn_iris%02d.tif", irisAnimationIndex)
        irisAnimationIndex += 1
        let image = NSImage(named: animation)
        burnButton?.image = image
    }

    // MARK: - Helpers

    /// +[DRFolder folderWithPath:], +[DRBurnSetupPanel setupPanel] and
    /// +[DRBurnProgressPanel progressPanel], as the former class called them: Swift
    /// imports them as initializers, which it compiles to +alloc and -init... instead.
    private static func factory<Object: NSObject>(_ objectClass: Object.Type, _ factory: String, _ argument: Any? = nil) -> Object? {
        let selector = NSSelectorFromString(factory)
        let result = argument == nil ? (objectClass as AnyObject).perform(selector) : (objectClass as AnyObject).perform(selector, with: argument)
        return result?.takeUnretainedValue() as? Object
    }

    /// -[NSDate descriptionWithCalendarFormat:timeZone:nil locale:nil], which Swift
    /// cannot call.
    private static func calendarDescription(_ date: Date, _ format: String) -> String {
        return DICOMCalendarDate.string(from: date, calendarFormat: format) ?? "(null)"
    }
}
