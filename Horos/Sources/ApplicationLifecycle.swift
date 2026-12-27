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

import Cocoa
import CoreData
import IsiXDatabase
import IsiXPreferences
import IsiXStorage

// The application's launch, activation and quitting: what +initialize, -init,
// -applicationWillFinishLaunching:, -applicationDidFinishLaunching:, the
// activation delegate methods, -terminate: and -applicationWillTerminate: of
// AppController did. AppController keeps those selectors, which AppKit, the
// nib and the former plugins send, and hands their work here.

/// The wait for a volume a launch needs: a panel that offers to quit or to go
/// on, closed when the volume appears or after DatabaseVolume.waitLimit.
@MainActor struct DatabaseVolumeWait {
    /// The volume waited for ("/Volumes/Name").
    let volume: String
    /// What the panel says.
    let message: String

    /// Shows the panel until the user goes on, the volume appears or the time
    /// runs out; Quit ends the process.
    func run() {
        let dialog = NSPanel.alert(withTitle: DatabaseLocation.dataDirectoryName, message: message,
                                   defaultButton: NSLocalizedString("Quit", comment: ""),
                                   alternateButton: NSLocalizedString("Continue", comment: ""), icon: nil)
        let session = NSApp.beginModalSession(for: dialog)
        let deadline = Date.timeIntervalSinceReferenceDate + DatabaseVolume.waitLimit
        waiting: while true {
            let response = NSApp.runModalSession(session).rawValue
            switch DatabaseVolume.step(response: response, quitResponse: HorosAlertPanel.defaultResponse,
                                       continueResponse: HorosAlertPanel.alternateResponse,
                                       volumeExists: FileManager.default.fileExists(atPath: volume),
                                       now: Date.timeIntervalSinceReferenceDate, deadline: deadline) {
            case .quit:
                exit(0)
            case .proceed(let timedOut):
                if timedOut {
                    NSLog("Warning: after waiting for 10 minutes, Horos is switching to the default database location because %@ is still not available", volume as NSString)
                }
                break waiting
            case .wait:
                // A modal session returns at once when there is no event:
                // without a pause the wait would take a whole core for as
                // long as ten minutes.
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        NSApp.endModalSession(session)
        dialog.orderOut(nil)
    }
}

/// The launch, the activation and the quitting of the application, on the
/// main actor. The application controller makes it once and keeps it.
@MainActor final class ApplicationLifecycle {

    /// What the former +initialize set once for the process.
    @MainActor private enum Once {
        static var initialized = false
        static var pluginManager: PluginManager?
        /// The hold on the database this process opened, kept to its end.
        static var databaseUse: DatabaseUseLock?
        /// The hold on the temporary folder, which the copies one user opens
        /// share, on different databases too, kept to the end of the process.
        /// Made without asking the file manager for that folder: it raises when
        /// the folder cannot be made, and a raise in here ends the process.
        static let temporaryFolder = TemporaryFolderUse(in: NSTemporaryDirectory())
        /// What arrives before the application controller and AppKit take it.
        static let requests = LaunchRequests(openFiles: { appController?.externalRequests.open(files: $0) },
                                             openLink: { appController?.externalRequests.open(link: $0) })
    }

    private unowned let controller: AppController
    private let processGraph: ProcessGraph
    private let preferences: any PreferenceStore

    /// The first activation of a launch is the launch's own.
    private var firstActivation = true
    /// Whether a `horos://` link launched the app. Such a launch is a RIS
    /// request, and it does not bring back the Query/Retrieve window left open
    /// at the last quit: the request never uses that window.
    private(set) var launchedForURL = false
    /// Whether the launch has ended, which `LaunchEnd` keeps with what waits for it.
    var launchFinished: Bool { LaunchEnd.reached }
    private(set) var quitting = false
    /// Whether the application opens again as soon as the quit under way has
    /// ended: a copy just moved to Applications, a restart for a setting, an
    /// update. The copy that opens does so on the same database and imports
    /// what waits in the incoming folder, which any other quit puts in the Trash.
    private var reopensAtOnce = false
    /// The stops before the process exits, the same for every orderly end.
    private lazy var quit = makeQuit()
    /// Whether the system is ending the session, which a quit asked for then
    /// must not answer with a question.
    private let sessionEndNotice = SessionEndNotice()
    /// The XML-RPC server of the network, while it is turned on.
    private var xmlrpcNetworkServer: XMLRPCNetworkServer?

    init(controller: AppController, processGraph: ProcessGraph,
         preferences: any PreferenceStore = PreferencesSource.process.preferences) {
        self.controller = controller
        self.processGraph = processGraph
        self.preferences = preferences
    }

    /// The database window, from the application's nib.
    private var browser: BrowserController? {
        controller.browserWindow?.browser
    }

    /// A link arrived: before the launch has finished, it is what launched the app.
    func noteLinkArrived() {
        if !launchFinished { launchedForURL = true }
    }

    // MARK: - Before the application controller

    /// The former +initialize: the log of the machine, the preferences, the
    /// wait for the database's volumes, the crash check of the last start, the
    /// codecs and the plugins. Once per process, before the database window.
    static func initializeProcess() {
        guard !Once.initialized, (Bundle.main.infoDictionary?["CFBundlePackageType"] as? String) == "APPL" else { return }
        Task { await ActivityThread.runUnlisted(name: "DNS resolve") { AppController.DNSResolve(nil) } }

        Once.initialized = true
        // From here on, another copy leaves this one its temporary files.
        _ = Once.temporaryFolder
        // Before the first alert, and before the database opens.
        Once.requests.receive()

        srandom(UInt32(truncatingIfNeeded: time(nil)))

        logMachine()
        ApplicationPreferencesSetup.adoptLayoutDebugging()
        #if DEBUG
        NSLog("**** DEBUG MODE ****")
        #endif

        ApplicationPreferencesSetup.register()

        waitForDatabaseVolumes(preferences: PreferencesSource.process.preferences)

        // Before the first thing a start moves or deletes: the folders of the
        // database and the temporary one are those of a copy already open.
        if !DatabaseFirstUse.hasPendingChoice { takeDatabase() }

        // Before the main menu's nib binds the Web Portal's accounts, which
        // opens them: an import from the earlier versions' folder must come first.
        LegacySupportImportPrompt.importIfNeeded()

        // A temporary file during the start. Before the plugins: Protected
        // Mode chosen here must keep them out, and a plugin marker left by the
        // last run is still there.
        if !DatabaseFirstUse.hasPendingChoice {
            let path = (DicomDatabase.defaultBaseDirPath() as NSString?)?.appendingPathComponent("Loading")
            let pluginMarkerExists = FileManager.default.fileExists(atPath: PluginManager.crashMarkerPath())

            // Asked in server mode too: hiding listener errors has nothing
            // to do with a start that keeps failing.
            if FileManager.default.fileExists(atPath: path ?? "") &&
                PluginUpdateRecovery.shouldOfferDatabaseRebuild(loadingFileExists: true, pluginMarkerExists: pluginMarkerExists) {
                let result = HorosAlertPanel.runInformational(title: NSLocalizedString("IsiX DICOM Viewer crashed during last startup", comment: ""), message: NSLocalizedString("Previous crash is maybe related to a corrupt database or corrupted images.\r\rShould I run IsiX DICOM Viewer in Protected Mode (recommended) (no images displayed)? To allow you to delete the crashing/corrupted images/studies.\r\rOr Should I rebuild the local database? All albums, comments and status will be lost.", comment: ""), defaultButton: NSLocalizedString("Continue normally", comment: ""), alternateButton: NSLocalizedString("Protected Mode", comment: ""), otherButton: NSLocalizedString("Rebuild Database", comment: ""))

                if result == HorosAlertPanel.alternateResponse { ProtectedMode.activate() }
                withdrawIndex(for: result == HorosAlertPanel.otherResponse ? .rebuildDatabase
                    : result == HorosAlertPanel.alternateResponse ? .protectedMode : .continueNormally)
            }

            if let path {
                try? path.write(toFile: path, atomically: false, encoding: .utf8)
            }
        }

        LegacySupportImportPrompt.offerPluginsIfNeeded()

        // DCMTK starts its own log, written to the standard error, at a level
        // where it prints the identifier of each C-FIND a peer sends the
        // listener. Set here, before anything of DCMTK runs - the plugins, the
        // listeners, a query or a send - and not when the first send does it.
        IsiXDCMTKLog.configure(dumpsDatasets: PreferencesSource.process.preferences[NetworkPreferences.dumpsDICOMDatasets])

        // Plugins may read DICOM through DCMObject as they load.
        AppController.registerDCMTKCodecs()
        Once.pluginManager = PluginManager()

        ApplicationPreferencesSetup.addPresets()

        // Not while first use is still to answer: the location may then be a
        // Horos or OsiriX database, which the question says is left as it is,
        // or a folder the user is about to replace. The database the answer
        // opens gets its templates as it opens.
        if !DatabaseFirstUse.hasPendingChoice {
            Reports.checkForWordTemplates()
            Reports.checkForPagesTemplate()
        }
    }

    /// Takes the database this process opens, or ends here when another copy of
    /// the application has it: two of them would write in one index, and this one
    /// would clear, on opening and on quitting, the folders the other one is
    /// receiving into. A copy that restarts opens only once the former process has
    /// ended, and finds the database free.
    private static func takeDatabase() {
        // The folder the database opens in, which an alias may stand for.
        guard let folder = (DicomDatabase.defaultBaseDirPath() as NSString?)?.resolvingSymlinksAndAliases() else { return }
        switch DatabaseUseLock.take(inFolder: folder) {
        case .taken(let lock):
            Once.databaseUse = lock
        case .unavailable(let error):
            NSLog("---- whether another copy uses the database in %@ cannot be known here: %@", folder as NSString, error.localizedDescription as NSString)
        case .inUse(let holder):
            NSLog("******** the database in %@ is open in another copy of the application (process %d): this one ends", folder as NSString, holder ?? 0)
            // None to show when it is another user's, or another Mac's.
            let other = holder.flatMap { NSRunningApplication(processIdentifier: $0) }
            let message = String(format: NSLocalizedString("Another copy of IsiX DICOM Viewer is using the database in %@. Two copies cannot use the same database at the same time.\n\nTo use this copy, quit the other one first and open this one again.", comment: "A second copy opened on the same database"), folder as NSString)
            let quit = NSLocalizedString("Quit", comment: "")
            let answer = HorosAlertPanel.runCritical(title: NSLocalizedString("IsiX DICOM Viewer is already open", comment: "A second copy opened on the same database"), message: message,
                                                     defaultButton: other == nil ? quit : NSLocalizedString("Show Open Copy", comment: "A second copy opened on the same database: button that brings the first one to the front"),
                                                     alternateButton: other == nil ? nil : quit, otherButton: nil)
            if let other, answer == HorosAlertPanel.defaultResponse {
                NSApp.yieldActivation(to: other)
                other.activate(from: .current, options: [.activateAllWindows])
            }
            abandonLaunch()
        }
    }

    /// The temporary folder and the TLS files of an earlier run: only once no
    /// other copy has the database, and while none has any other open.
    private static func removeTemporaryFolder() {
        Once.temporaryFolder.whileAlone {
            DICOMTLS.eraseKeys()
            try? FileManager.default.removeItem(atPath: FileManager.default.tmpDirPath())
        }
    }

    /// Carries out Rebuild Database after a start that did not finish: before the
    /// database opens, as opening its index may be what ends the application. The
    /// opening finds none and rebuilds it. One that cannot be moved opens as it is,
    /// and so does one whose files are on a volume that is not mounted.
    private static func withdrawIndex(for choice: FailedStartChoice) {
        guard let folder = DicomDatabase.defaultBaseDirPath(), let index = DicomDatabase.sqlFilePath(forBasePath: folder) else { return }
        do {
            guard let backup = try IndexWithdrawal.carryOut(choice, index: index, versionFile: (folder as NSString).appendingPathComponent("DB_VERSION"),
                                                               dataFolder: DatabaseVolume.dataFolder(ofDatabaseIn: folder),
                                                               resolvingLinks: { ($0 as NSString).resolvingSymlinksAndAliases() }) else { return }
            NSLog("---- the database is rebuilt as asked after a start that did not finish; its former index is in %@", backup as NSString)
            // Exported to the plugins of the former SDK; nothing here reads them.
            NEEDTOREBUILD = true
            COMPLETEREBUILD = true
        } catch let missing as IndexWithdrawal.MissingDataFolder {
            NSLog("******** the database in %@ is not rebuilt: its data folder, %@, is not there", folder as NSString, missing.folder as NSString)
            let message = if let volume = missing.volume {
                String(format: NSLocalizedString("The database will not be rebuilt, because its images are on the volume %@, which is not mounted.\n\nIts index was left as it is. Connect the volume before you rebuild the database.", comment: "Rebuild Database chosen after a start that did not finish"), volume as NSString)
            } else {
                String(format: NSLocalizedString("The database will not be rebuilt, because the folder of its images was not found: %@\n\nIts index was left as it is.", comment: "Rebuild Database chosen after a start that did not finish"), missing.folder as NSString)
            }
            HorosAlertPanel.runCritical(title: NSLocalizedString("Rebuild Database", comment: ""), message: message,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        } catch {
            NSLog("******** the index of %@ could not be set aside: %@", folder as NSString, error.localizedDescription as NSString)
            HorosAlertPanel.runCritical(title: NSLocalizedString("Rebuild Database", comment: ""),
                                        message: String(format: NSLocalizedString("The database will not be rebuilt, because its current index could not be set aside: %@\n\nThe database will open as it is.", comment: "Rebuild Database chosen after a start that did not finish"), error.localizedDescription as NSString),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// The processors, screens, versions and localization, in the log.
    private static func logMachine() {
        var processors: Int32 = 0
        var mib: [Int32] = [CTL_HW, HW_NCPU]
        var dataLen: Int = MemoryLayout<Int32>.size // 'num' is an 'int'
        if sysctl(&mib, 2, &processors, &dataLen, nil, 0) == -1 {
            processors = 1
        }
        let bits = MemoryLayout<Int>.size == 8 ? "64-bit" : "32-bit"

        NSLog("*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*-+-*")
        NSLog("Number of processors: %d / %d", processors, Int32(truncatingIfNeeded: ProcessInfo.processInfo.processorCount))
        NSLog("Number of screens: %d", Int32(truncatingIfNeeded: NSScreen.screens.count))
        NSLog("Main screen backingScaleFactor: %f", Double(Float(NSScreen.main?.backingScaleFactor ?? 0)))
        let info = Bundle.main.infoDictionary
        NSLog("Horos version: %@ - %@ - %@", String(describing: info?[kCFBundleVersionKey as String] ?? "(null)") as NSString,
              String(describing: info?["CFBundleShortVersionString"] ?? "(null)") as NSString, bits as NSString)
        // <OpenJPEG/opj_config.h> is not published with the framework: AppController+CAPI.m reads it.
        var opjMajor: Int32 = 0, opjMinor: Int32 = 0, opjBuild: Int32 = 0
        AppControllerCAPIOpenJPEGVersion(&opjMajor, &opjMinor, &opjBuild)
        NSLog("OpenJPEG %d.%d.%d", opjMajor, opjMinor, opjBuild)
        let components = (Bundle.main.path(forResource: "Localizable", ofType: "strings") as NSString?)?.pathComponents ?? []
        if components.count > 3 {
            NSLog("Localization: %@", components[components.count - 2] as NSString)
        }
    }

    /// The database's documents folder resolved from the preferences; nil
    /// when it cannot be (a folder on a volume that is not mounted). Not made
    /// while first use has still to answer: the answer may name another one.
    private static func resolvedDocumentsFolder(_ preferences: any PreferenceStore) -> String? {
        var path: String?
        if let exception = HorosObjCException.caught({
            path = DicomDatabase.baseDirPath(forMode: Int32(truncatingIfNeeded: preferences[DatabasePreferences.databaseLocation]),
                                             path: preferences[DatabasePreferences.databaseLocationURL])
        }) {
            _N2LogExceptionImpl(exception, false, "+[AppController initialize]")
        }
        return path
    }

    /// A database on a volume that is not mounted yet waits for it, and so
    /// does a data folder moved to one: if the volume does not appear after a
    /// few minutes, the launch goes on (to the database in the user's home for
    /// the first).
    private static func waitForDatabaseVolumes(preferences: any PreferenceStore) {
        var dataBasePath = resolvedDocumentsFolder(preferences)

        if let volume = DatabaseVolume.documentsVolume(resolved: dataBasePath,
                                                       locationMode: preferences[DatabasePreferences.databaseLocation],
                                                       chosenFolder: preferences[DatabasePreferences.databaseLocationURL]),
           !FileManager.default.fileExists(atPath: volume) {
            let chosen = preferences[DatabasePreferences.databaseLocationURL] ?? "(null)"
            DatabaseVolumeWait(volume: volume, message: String(format: NSLocalizedString("IsiX DICOM Viewer is configured to use the database located at %@. This volume is currently not available: the system may not have mounted it yet, it may be unplugged or turned off, or you may not have write permission for this location. IsiX DICOM Viewer will wait for a few minutes, then open the database in the current user's home directory for this launch only. The next launch will look for this volume again. To change the location permanently, choose another one in Settings > Database.", comment: "Alert while a launch waits for the volume of the database"), chosen as NSString)).run()
            SandboxFileAccess.restore(onVolumeJustMounted: volume)

            if let exception = HorosObjCException.caught({
                dataBasePath = DicomDatabase.baseDirPath(forMode: Int32(truncatingIfNeeded: preferences[DatabasePreferences.databaseLocation]),
                                                         path: preferences[DatabasePreferences.databaseLocationURL])
            }) {
                _ = exception
                // The Documents folder instead, for this launch alone.
                ApplicationPreferencesSetup.fallBackToDocumentsDatabase()
            }
        }

        // Some databases keep their data on another volume, named by the
        // DBFOLDER_LOCATION file of the documents folder: that volume is
        // waited for too.
        dataBasePath = DicomDatabase.baseDirPath(forPath: dataBasePath) // the data directory's path
        // An alias in DBFOLDER_LOCATION is not followed to its volume.
        let dataFolderLocation = DatabaseVolume.dataFolder(ofDatabaseIn: dataBasePath)
        if let volume = DatabaseVolume.dataVolume(dataFolderLocation: dataFolderLocation),
           !FileManager.default.fileExists(atPath: volume) {
            DatabaseVolumeWait(volume: volume, message: String(format: NSLocalizedString("IsiX DICOM Viewer is configured to use the database with data located at %@. This volume is currently not available, most likely because it hasn't yet been mounted by the system, or because it is not plugged in or is turned off, or because you don't have write permissions for this location. IsiX DICOM Viewer will wait for a few minutes, then give up and ignore this highly dangerous situation.", comment: ""), (dataFolderLocation ?? "(null)") as NSString)).run()
            SandboxFileAccess.restore(onVolumeJustMounted: volume)
        }
    }

    /// The former -init: the globals of the former SDK, the temporary folder,
    /// the debug log, the locks and the handler of the links.
    func prepareProcess() {
        if let exception = HorosObjCException.caught({
            appController = self.controller
            OsiriX = self.controller

            ExportWorkspace.recover()
            // With first use to answer, whether another copy has the database is
            // known only then, and it may be using this folder.
            if !DatabaseFirstUse.hasPendingChoice { ApplicationLifecycle.removeTemporaryFolder() }

            if let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .localDomainMask).first,
               let bundleName = Bundle.main.object(forInfoDictionaryKey: kCFBundleNameKey as String) as? String,
               FileManager.default.fileExists(atPath: ((applicationSupport.path as NSString).appendingPathComponent(bundleName) as NSString).appendingPathComponent("DLog.enable")) {
                N2Debug.setActive(true)
            }

            // The lock the plugin SDK exports: plugins take it around their own
            // reading of files. The application waits for it nowhere.
            PapyrusLock = NSRecursiveLock()
            DCMPixParsedFileCache.watchTheMainRunLoop()
            // Before a plugin loads: what a plugin built with later headers of the SDK sends.
            LaterPluginSDKAnswers.install()
            STORESCP = NSRecursiveLock()
            STORESCPTLS = NSRecursiveLock()

            NSAppleEventManager.shared().setEventHandler(self.controller, andSelector: #selector(AppController.getUrl(_:withReplyEvent:)),
                                                         forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))

            AppControllerCAPITestGraphicBoard()
        }) {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Error", comment: ""), message: exception.reason ?? "(null)", defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            _N2LogExceptionImpl(exception, true, "-[AppController init]")
        }
    }

    // MARK: - Launch

    /// -applicationWillFinishLaunching: the database chosen at first use, the
    /// menus, DCMTK, the files an interrupted run left in the temporary folders
    /// and then the listener, the database and browser classes, the Web Portal,
    /// Bonjour, XML-RPC, the presets menus and the launch count.
    func willFinishLaunching() {
        // The event that launched the app: the link itself when one did.
        if Once.requests.receivedLink { launchedForURL = true }
        if let launch = NSAppleEventManager.shared().currentAppleEvent,
           launch.eventClass == AEEventClass(kInternetEventClass), launch.eventID == AEEventID(kAEGetURL) {
            launchedForURL = true
        }
        if let dictionary = HorosVendoredDicomDictionaryPath() {
            _ = HorosLoadVendoredDicomDictionary(dictionary)
        }

        if DatabaseFirstUse.hasPendingChoice {
            if !DatabaseFirstUse.choosePreparedLocation() {
                exit(0)
            }
            ApplicationPreferencesSetup.useDefaultDatabaseLocation()
            ApplicationLifecycle.takeDatabase()
            ApplicationLifecycle.removeTemporaryFolder()
            browser?.completeFirstUseDatabaseSetup()
            // Whatever had to wait for the database chosen at first use.
            DatabaseFirstUse.databaseDidOpen()
        }

        DispatchQueue.main.async { [controller] in
            _ = controller.setupCrashReporter()
        }

        ApplicationMenuLookup.installSectionHeaders(in: NSApp.mainMenu)

        AppController.cleanOsiriXSubProcesses()

        // Series are independent viewers; tabbing breaks tiling and active-viewer routing.
        NSWindow.allowsAutomaticWindowTabbing = false

        ApplicationPreferencesSetup.migrateAtLaunch()

        // A plugin that raises here used to take the rest of this method with it,
        // and the rest of this method is the DICOM stack: an exception escaping
        // the notification observer left DCMTK, the store SCP, the database and
        // browser classes, the Web Portal, Bonjour and the XML-RPC interface
        // uninitialised, with the application still on screen and nothing but a
        // log line to say so.
        if let exception = HorosObjCException.caught({ controller.installPluginMenus() }) {
            _N2LogExceptionImpl(exception, true, "-[AppController applicationWillFinishLaunching:]")
        }

        appController = controller
        controller.initDCMTK()
        // Before the listener starts: it writes in the temporary folder what it is
        // receiving, which would be taken for the leftovers of an interrupted run.
        moveInterruptedFilesToIncoming()
        controller.restartSTORESCP()

        DicomDatabase.initializeDicomDatabaseClass()
        BrowserController.initializeBrowserControllerClass()
        WebPortal.initializeWebPortalClass()
        controller.adoptBonjourPublisher(BonjourPublisher())

        // The interface the links and AppleScript call in this process, with
        // either turned on; the port of the network only with the server.
        if preferences[NetworkPreferences.xmlrpcServer] {
            if ProtectedMode.isActive { ProtectedMode.skip("XML-RPC server") }
            else if let interface = requestInterface() {
                xmlrpcNetworkServer = XMLRPCNetworkServer(interface: interface, processGraph: processGraph)
            }
        } else if preferences[NetworkPreferences.linkSchemeSupport] {
            _ = requestInterface()
        }

        processGraph.applicationMenus.observePresetChanges()
        processGraph.applicationMenus.updatePresetMenus()

        NotificationCenter.default.addObserver(controller, selector: #selector(AppController.applicationDidChangeScreenParameters(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: NSApp)

        controller.updateScreenParameters()

        // The launch counter; its first value replaces FIRSTTIME. The first
        // launch of a new installation asks about the automatic checks before
        // the first of them, and stores either answer.
        if ApplicationPreferencesSetup.asksAboutUpdateChecks(launchCount: ApplicationPreferencesSetup.countLaunch()) {
            let answer = HorosAlertPanel.runInformational(title: NSLocalizedString("IsiX DICOM Viewer Updates", comment: ""), message: NSLocalizedString("Would you like to activate automatic checking for updates?", comment: ""), defaultButton: NSLocalizedString("Yes", comment: ""), alternateButton: NSLocalizedString("No", comment: ""), otherButton: nil)
            preferences.set(answer == HorosAlertPanel.defaultResponse, for: ApplicationPreferences.checkHorosUpdates)
        }

        // Checks for Bonjour enabled dicom servers. Most likely other copies of Horos
        _ = DICOMNodeService.shared

        controller.startPreferenceChanges()

        ApplicationPreferencesSetup.applyViewerValues()

        controller.initTilingWindows()
    }

    /// What a run that ended abruptly left in the temporary and decompression
    /// folders goes back to the incoming folder, to be imported. JPEGs kept
    /// for Mail or Photos are outputs, not interrupted receptions, and stay.
    private func moveInterruptedFilesToIncoming() {
        let database = processGraph.activeLocalDatabase
        let incoming = processGraph.databaseIngest.incomingFolderPath(of: database)
        let temporary = database?.tempDirPath()
        let decompression = database?.decompressionDirPath()
        // [NSArray arrayWithObjects: temporary, decompression, nil]: stops at the first nil.
        let folders = temporary.map { [$0] + (decompression.map { [$0] } ?? []) } ?? []
        for folder in folders {
            for case let name as String in FileManager.default.enumerator(atPath: folder, filesOnly: false, recursive: false) {
                if folder == temporary && ImageExportPath.isPrivateExportDirectory(atPath: (folder as NSString).appendingPathComponent(name)) {
                    continue
                }
                if let destination = (incoming as NSString?)?.appendingPathComponent(name) {
                    try? FileManager.default.moveItem(atPath: (folder as NSString).appendingPathComponent(name), toPath: destination)
                }
            }
        }
    }

    /// -applicationDidFinishLaunching: the menu items made in code, the Dock,
    /// the listener's session watch, the notifications, the update checks, the
    /// server mode, the Query window left open at the last quit.
    func didFinishLaunching() {
        ViewerController.installROIInterchangeMenuItems()
        ViewerLengthRatio.installMenuItem()
        ViewerMSKMeasurements.shared.install()
        ViewerStructureCommand.installMenuItem()
        ViewerController.installRegistrationMenuItems()
        ViewerController.installSeriesListPlacementMenuItems()
        ViewerController.installRegisteredGIFMenuItems()
        ViewerController.installGSPSMenuItems()
        SyntheticDWICommand.install(in: processGraph.applicationMenus.exportMenu())
        BrowserController.installAutomaticCleanupPreviewMenu()
        BrowserController.installSurgicalProcedureImportMenu()
        DatabaseStudyCommands.installMenuItem()
        ViewerMasksCommands.installMenuItems()
        ViewerWindowCommands.install()

        // The progress of the running activities on the Dock icon.
        DockProgress.shared.start()
        ApplicationLifecycle.loadImportStatusImages()
        // ROIs shown on the series propagated with the one they are drawn on.
        ROISeriesPropagation.start()
        // The labels of ratios of two lengths, written again when a length changes.
        ROIRatioLabels.start()
        // The PI-RADS drafts not saved when the session ended, as their studies open.
        ProstateReportEditor.offerKeptDraftsAsStudiesOpen()
        controller.receivingIndicator.start()

        processGraph.dicomListener.observeSessionSwitches()

        processGraph.userNotifications.requestAuthorization()

        let serverMode = preferences[NetworkPreferences.hidesListenerErrors]

        preferences.set(true, for: ViewerPreferences.alwaysUsesToolbarPanel)
        preferences.set(true, for: DatabasePreferences.syncPreviewList)
        preferences.set(true, for: ViewerPreferences.seriesListVisible)

        #if !MACAPPSTORE
        if ProtectedMode.isActive {
            ProtectedMode.skip("automatic update checks for the application and its plugins")
        } else {
            if !serverMode && preferences[ApplicationPreferences.checkForUpdatesPlugins] {
                Once.pluginManager?.checkForUpdates(nil)
            }
            let updateCheckScheduler = controller.updateCheckScheduler
            Task { await updateCheckScheduler.startAtLaunch() }
        }
        #endif
        DistributionChannel.configureMenu(NSApp.mainMenu)

        if serverMode {
            browser?.window?.orderOut(controller)
        }

        processGraph.applicationMenus.testMenus()

        ROI.loadDefaultSettings()

        // The offer to move to Applications is not made over an import, and a
        // move that was accepted ends this copy as the Quit command does: an
        // import may begin while the offer is on screen.
        HorosApplicationInstaller.importsUnderWay = { IncomingImportGate.shared.isImporting }
        HorosApplicationInstaller.awaitImports = { [unowned self] in self.waitForImportsBeforeTheMove() }
        HorosApplicationInstaller.resumeImports = { [unowned self] in
            if self.quit.phase == .idle { IncomingImportGate.shared.reopen() }
        }
        HorosApplicationInstaller.leave = { [unowned self] in self.leaveForTheCopyInApplications() }
        #if !DEBUG
        HorosApplicationInstaller.moveToApplicationsFolderIfNecessary()
        #endif

        if preferences[ApplicationPreferences.syncsPreferencesFromURL] {
            // A plain http: address is refused where the list is read, and said so.
            let url = preferences[ApplicationPreferences.preferencesSyncURL].flatMap { URL(string: $0) }
            Task { await ActivityThread.runUnlisted(name: "Preferences from URL") { OSIGeneralPreferencePanePref.addPreferences(from: url) } }
        }

        if let reports = browser?.reports {
            _ = LaunchEnd.keeps("CopiesOfReportsKeptWhileQuitting") { reports.tellCopiesKeptWhileQuitting() }
        }
        _ = LaunchEnd.keeps("ReportDraftsKeptAtTheEndOfTheSession") { KeptReportDrafts.process.offer() }
        // What was asked for during the launch and has a modal window is
        // shown from now on, from the main run loop.
        LaunchEnd.reach()
        LaunchedWindow.checkSoon(browser?.window)
        // Which application the system gives the links to: looked at now,
        // with nothing modal, since a link may be what launched the app.
        LinkSchemeStartupCheck(preferences: preferences).run()
        if preferences[ApplicationPreferences.isQueryWindowVisible] && !launchedForURL {
            if QueryController.current() == nil {
                _ = QueryController(autoQuery: false)
            }
            QueryController.current()?.showWindow(controller)
        }
    }

    /// The images an import shows first - the cancel button of its Activity
    /// row and the browser's marks of a study just received or added - and
    /// where Pages is, for the report toolbar item the browser updates after
    /// an import. Each image is a file of the bundle read when it is first
    /// measured or drawn, and reading it, like finding Pages, asks
    /// LaunchServices: right after an import, with no LaunchServices context
    /// alive, that made it copy its database (about 45 MiB) on top of the
    /// import's memory peak. Done once here; the images are kept.
    private static func loadImportStatusImages() {
        let names = ["Activity_Stop", "Activity_StopPressed", "Receiving.tif",
                     "Realised1.tif", "Realised2.tif", "Realised3.tif", "Realised4.tif"]
        ImportStatusImages.kept = names.compactMap { name in
            let image = NSImage(named: name)
            _ = image?.size
            return image
        }
        _ = PagesApplication.url()
    }

    // MARK: - Activation

    func willBecomeActive() {
        if firstActivation { return }
        NSRunningApplication.current.activate(options: .activateAllWindows)
    }

    /// Reports are synchronized; outside server mode, a hidden or minimized
    /// database window comes back when no viewer is open.
    func didBecomeActive() {
        if firstActivation {
            firstActivation = false
            return
        }

        browser?.reports.applicationBecameActive()

        if !preferences[NetworkPreferences.hidesListenerErrors] { // Server mode
            if (browser?.window?.isMiniaturized ?? false) || !(browser?.window?.isVisible ?? false) {
                if NSApp.windows.contains(where: { $0.windowController is ViewerController }) { return }
                browser?.window?.makeKeyAndOrderFront(controller)
            }
        }
    }

    func shouldHandleReopen(hasVisibleWindows flag: Bool) -> Bool {
        if preferences[NetworkPreferences.hidesListenerErrors] { // Server mode
            return true
        }
        if !flag {
            browser?.window?.makeKeyAndOrderFront(controller)
        }
        return true
    }

    // MARK: - Quitting

    /// The Quit command: the browser may refuse (a transfer under way), then
    /// the rest of quitting. The questions are put here, from the menu's
    /// action, as they always were; a quit already under way is not asked again.
    func terminate(_ sender: Any?) {
        guard quit.agreeNow() else { return }
        finishTermination(sender)
    }

    // MARK: - Links and XML-RPC

    /// The interface whose methods a link, AppleScript and the XML-RPC server
    /// call, made when it is first asked for: turning the links on needs no
    /// restart. It opens no port. Nil in protected mode, which carries out no
    /// request from outside.
    func requestInterface() -> XMLRPCInterface? {
        if controller.xmlrpcServer == nil && !ProtectedMode.isActive {
            controller.xmlrpcServer = XMLRPCInterface()
        }
        return controller.xmlrpcServer
    }

    /// The application quits and opens again once this process has ended, for
    /// a setting that takes effect only at launch, once the database window
    /// has agreed to quit, as it does before its folder is moved: it is not
    /// asked a second time. The copy that runs is the one reopened, by the
    /// shell that waits for the process as it does after an update, and with
    /// the arguments this launch was given: a copy opened on a database of
    /// its own for one launch would otherwise come back on the database of
    /// the Documents folder.
    /// `stale` names the preferences whose launch arguments no longer hold,
    /// which the copy that opens is not given again.
    @discardableResult func restartAlreadyAgreed(_ sender: Any?, droppingArgumentsFor stale: Set<String>) -> ApplicationRestart.Outcome {
        restart(sender, agree: { true }, droppingArgumentsFor: stale)
    }

    private func restart(_ sender: Any?, agree: @escaping @MainActor () -> Bool,
                         droppingArgumentsFor stale: Set<String>) -> ApplicationRestart.Outcome {
        let arguments = ApplicationRestart.arguments(ofLaunch: ProcessInfo.processInfo.arguments, dropping: stale)
        return ApplicationRestart(
            agree: agree,
            reopen: { try HorosNativeInstallOperations().relaunch(Bundle.main.bundleURL, diskImage: nil, arguments: arguments) },
            quit: { self.finishTerminationToReopen(sender) }).run()
    }

    /// The rest of quitting for an application that opens again as soon as
    /// this process has ended, the reopening being scheduled already: what
    /// waits in the incoming folder is left where it is, for the copy that
    /// opens to import. In the Trash, where any other quit puts it, nothing
    /// would bring it back to a database that is closed for a moment only.
    func finishTerminationToReopen(_ sender: Any?) {
        reopensAtOnce = true
        finishTermination(sender)
        // Back here, AppKit did not terminate.
        reopensAtOnce = false
    }

    /// Waits for the imports under way once the move to Applications is
    /// accepted, with a notice of the wait, and closes their gate at the
    /// moment it is empty: none is cut short, and none begins behind the move
    /// and the exit that follows it.
    ///
    /// The offer is not made over an import, but one may begin while it is on
    /// screen. This runs before the move touches this copy: the notice comes
    /// from a nib of its bundle, which is in the Trash once the move is done.
    /// The wait serves the main run loop, which the imports need to go on.
    private func waitForImportsBeforeTheMove() {
        let gate = IncomingImportGate.shared
        if gate.stopWhenIdle() { return }
        let notice = WaitRendering(NSLocalizedString("Waiting for the import to finish before reopening from Applications...", comment: "Shown after the move to the Applications folder was accepted, while files are still being imported"))
        notice?.showWindow(nil)
        let session = notice?.window.map { NSApp.beginModalSession(for: $0) }
        while !gate.stopWhenIdle() {
            if let session {
                _ = NSApp.runModalSession(session)
                Thread.sleep(forTimeInterval: 0.02)
            } else {
                // No window to show: the imports are served all the same.
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
        }
        if let session { NSApp.endModalSession(session) }
        notice?.close()
    }

    /// Ends this copy once the one in Applications is ready to open, which it
    /// does when this process has ended.
    ///
    /// The gate of the imports was closed, empty, before the move, and stays
    /// closed through the quit: nothing is waited for here, and nothing here
    /// is built from the bundle of this copy, which the move may have put in
    /// the Trash.
    private func leaveForTheCopyInApplications() {
        let gate = IncomingImportGate.shared
        if !gate.stopWhenIdle() {
            NSLog("******** an import began behind the move to Applications: waiting for it without a notice")
            while !gate.stopWhenIdle() {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
            }
        }
        finishTerminationToReopen(nil)
        // Back here, AppKit did not terminate. The copy in Applications
        // opens when this one ends, whenever that is; until then this one
        // imports again, unless a quit of its own is under way.
        if quit.phase == .idle { gate.reopen() }
        NSLog("******** the application moved to Applications and could not quit: a quit is under way or a modal window is open")
    }

    /// Ends the process for a launch that cannot go on: before the database is
    /// open, when another copy has it, or after. Once it is open, the listener
    /// and an import of the incoming folder may be running, an alert having
    /// served the main run loop, and `exit()` would destroy the static objects of
    /// the DICOM library under them. Nothing of this launch is worth an orderly
    /// quit, which would also put what waits in the incoming folder in the Trash:
    /// the process ends at once, without running static destructors, and the next
    /// launch finds the folder as it was.
    static func abandonLaunch() -> Never {
        PreferencesSource.process.processGraph.preferences.synchronize()
        _exit(0)
    }

    /// The rest of quitting, once the browser has agreed to it: AppKit asks
    /// `shouldTerminate()`, which stops what has to stop and then lets it
    /// terminate, without asking again.
    func finishTermination(_ sender: Any?) {
        quit.agree()
        NSApp.terminate(sender)
        // Back here, the application goes on: AppKit never asked, or the
        // request met a quit already under way.
        quit.withdrawAgreement()
    }

    /// -applicationShouldTerminate:, which AppKit sends before every orderly
    /// end: the Quit command, the Dock, a quit Apple event, the end of the
    /// session. A quit that did not come through the Quit command used to go
    /// straight to `exit()`, which destroys DCMTK's static loggers while the
    /// listener thread reads them. Every route now gets the same stops, and
    /// the reply after them (`OrderlyQuit`).
    func shouldTerminate() -> NSApplication.TerminateReply {
        switch quit.request(QuitRoute.current(notice: sessionEndNotice)) {
        case .now: return .terminateNow
        case .later: return .terminateLater
        case .cancel: return .terminateCancel
        }
    }

    private func makeQuit() -> OrderlyQuit {
        let listener = processGraph.dicomListener
        return OrderlyQuit(work: OrderlyQuit.Work(
            // Before the database window exists the agreement has nothing to
            // ask: a quit during the launch is not refused, whoever asks.
            agrees: { [unowned self] asking in
                // Drain the modal panel's temporary objects before AppKit
                // enters its termination loop.
                autoreleasepool { BrowserQuitAgreement(browser: self.browser, goesOnQuitting: true).allowsQuit(asking: asking) }
            },
            begin: { [unowned self] in
                self.processGraph.databaseIngest.stopScheduler()
                // A database move may already have closed the viewers.
                if self.browser?.horos_databaseIvar != nil {
                    BrowserQuitAgreement(browser: self.browser).closeViewersAndDetachDatabase()
                }
                self.beginQuitting()
            },
            // The incoming import stops at its own gate: ThreadsManager may not
            // list it yet, and an import left reading a file when exit()
            // destroys DCMTK crashed quitting.
            stopImports: { IncomingImportGate.shared.stop() },
            resumeImports: { IncomingImportGate.shared.reopen() },
            stopDeletion: { [processGraph] deadline in processGraph.deleteQueue?.stop(before: deadline) ?? true },
            // exit() destroys DCMTK's static loggers while a listener thread
            // that is still running reads them: the listener reads its abort
            // only after waiting up to a second for an association, so a fixed
            // half-second pause let quitting crash on the "DICOM Store-SCP" thread.
            stopListeners: { deadline in listener.stopListeners(before: deadline) },
            // Finished threads leave the list on the main thread, in a mode of
            // the run loop that the wait for the reply does not run: they are
            // taken out here, or the count would never fall.
            cancelThreads: {
                onMainRunLoopSync {
                    ThreadsManager.default()?.cleanupFinishedThreads(nil)
                    let threads = ThreadsManager.default()?.threads()?.compactMap { $0 as? Thread } ?? []
                    for thread in threads where !thread.isCancelled {
                        thread.cancel()
                    }
                    return threads.count
                }
            },
            waitForImports: { deadline in IncomingImportGate.shared.waitUntilIdle(before: deadline) },
            end: { [unowned self] in self.endQuitting() },
            reply: { terminate in
                NSApp.reply(toApplicationShouldTerminate: terminate)
                // AppKit reads the reply once the loop it waits in goes on. An
                // alert that came up during the stops and that nobody answered
                // holds that loop with its own, and its window is closed by
                // now: the process stayed alive with nothing on screen. Asked
                // again here, AppKit terminates from inside the modal loop, and
                // what showed the alert gets no answer it could act on.
                if terminate, NSApp.modalWindow != nil { NSApp.terminate(nil) }
            },
            drawsImages: { draws in ImageDrawingPause.set(!draws) },
            fromMainRunLoop: { body in onMainRunLoop(body) },
            log: { message in NSLog("******** %@", message as NSString) }))
    }

    /// The first step of quitting, once it is agreed: the Query window's
    /// visibility kept for the next launch, and the windows out of the screen
    /// while the stops are waited for.
    private func beginQuitting() {
        // Quitting was asked for and agreed to. A plugin whose dialog is still
        // open, so that its code is on the stack, did not stop anything: its
        // note goes now, before the waits, and not only when the application
        // terminates.
        PluginManager.endProtectForCrash()

        preferences.set(QueryController.current()?.window?.isVisible ?? false, for: ApplicationPreferences.isQueryWindowVisible)
        for window in NSApp.windows {
            window.orderOut(nil)
        }
    }

    /// The last step before AppKit is told to terminate.
    ///
    /// The windows of the application include some of AppKit's own, such as
    /// the one drawn behind an alert, which stays listed while anything keeps
    /// the alert. It belongs to the frame of the alert and is still marked as
    /// released when closed: closing it here took a reference nobody had
    /// given, and the frame, freed later in the quit, released it again and
    /// crashed. A window with neither controller nor delegate is closed
    /// without being released; the process is about to end.
    private func endQuitting() {
        for window in NSApp.windows {
            if window.windowController == nil, window.delegate == nil {
                window.isReleasedWhenClosed = false
            }
            window.close()
        }

        processGraph.preferences.synchronize()
    }

    /// -applicationWillTerminate: the viewers closed, the threads cancelled,
    /// the database window, the Web Portal, Bonjour and DCMTK put away, and the
    /// temporary folders emptied: what is still in the incoming folder, or was
    /// taken from it to be converted, goes to the Trash, where it stays
    /// recoverable, or stays for the next opening while the import is paused.
    func willTerminate() {
        // Every orderly end comes through here, also one that did not come
        // through the Quit command (the Dock, the system shutting down): the
        // note naming a plugin on the stack is only left by an end that was not
        // asked for.
        PluginManager.endProtectForCrash()

        // Another copy still open goes on using them, and erases them as it quits.
        Once.temporaryFolder.whileAlone { DICOMTLS.eraseKeys() }

        xmlrpcNetworkServer = nil
        controller.xmlrpcServer = nil

        controller.closeAllViewers(controller)
        // ROIs of a series left for other slices, still being saved.
        ROISaveJob.finishAll()

        for thread in ThreadsManager.default()?.threads()?.compactMap({ $0 as? Thread }) ?? [] {
            thread.cancel()
        }

        browser?.browserPrepareForClose()

        WebPortal.finalizeWebPortalClass()

        ROI.saveDefaultSettings()

        processGraph.dicomListener.withdrawBonjour()

        quitting = true

        controller.destroyDCMTK()

        AppController.cleanOsiriXSubProcesses()

        let database = processGraph.activeLocalDatabase
        ApplicationLifecycle.empty(database?.dumpDirPath(), named: "dumpDirectory")

        clearReceptionFolders(of: database)

        // What another copy still open has there is left to it.
        Once.temporaryFolder.whileAlone {
            // Delete all process_state files
            let processFolder = String(cString: HorosDICOMProcessFolder())
            for name in (try? FileManager.default.contentsOfDirectory(atPath: processFolder)) ?? [] where name.hasPrefix("process_state-") {
                try? FileManager.default.removeItem(atPath: (processFolder as NSString).appendingPathComponent(name))
            }

            try? FileManager.default.removeItem(atPath: (FileManager.default.tmpDirPath() as NSString).appendingPathComponent("zippedCD"))

            ApplicationLifecycle.empty(FileManager.default.tmpDirPath(), named: "tmpDirPath")
        }

        // The threads of the exports were cancelled and waited for, but one may
        // still be reading a file, and one on the main thread is under this call.
        ExportPublication.withdrawAll(before: Date().addingTimeInterval(QuitTimeLimits.person.each))
    }

    /// The folders a received file goes through before it is in the database.
    /// TEMP.noindex holds receptions that did not end, and is deleted. A file in
    /// DECOMPRESSION.noindex was received whole and taken from the incoming folder
    /// to be converted, or could not be converted: it is the only copy, as in the
    /// incoming folder, and both go to the Trash, or stay when they are the queue
    /// of the next opening.
    private func clearReceptionFolders(of database: DicomDatabase?) {
        let admission = database.map { processGraph.databaseIngest.admission(of: $0) }
        let queue = IncomingQueueOnQuit(keptByPreference: preferences[DatabasePreferences.keepsIncomingFolderFiles],
                                        reopensAtOnce: reopensAtOnce,
                                        pauseAnnounced: database?.incomingImportWaitingForSpace ?? false,
                                        volumeFull: admission?.isVolumeFull() ?? false,
                                        indexClosed: admission?.indexIsClosed ?? false)
        if !queue.keepsUnfinishedReceptions {
            ApplicationLifecycle.empty(database?.tempDirPath(), named: "tempDirectory")
        }
        if !queue.staysInPlace {
            ApplicationLifecycle.sendToTrash(database?.decompressionDirPath())
        }

        // EMPTY THE INCOMING.noindex DIRECTORY... into the Trash: what is still there
        // was received and never imported, so it stays recoverable.
        let incomingDirectoryPath = processGraph.databaseIngest.incomingFolderPath(of: database)
        if !queue.staysInPlace {
            ApplicationLifecycle.sendToTrash(incomingDirectoryPath)
        } else {
            let waiting = [incomingDirectoryPath, database?.decompressionDirPath()]
                .reduce(0) { $0 + IncomingFolderOnQuit.pendingEntries(inFolder: $1 ?? "").count }
            NSLog("---- quit: %ld received file(s) or folder(s) not imported yet stay in place for the next opening", waiting)
        }

        _ = FileManager.default.confirmDirectory(atPath: incomingDirectoryPath)
    }

    /// Sends a folder of received files to the Trash when it holds any, and logs
    /// one that stays.
    private static func sendToTrash(_ folder: String?) {
        guard let folder else { return }
        do {
            try IncomingFolderOnQuit.sendToTrashIfPending(folder, resultingPath: nil)
        } catch {
            NSLog("******** FAILED to send the received files of %@ to the Trash: %@", folder as NSString, error.localizedDescription as NSString)
        }
    }

    /// Removes a folder of the database or of the application, or moves it to
    /// the Trash when it cannot be removed, and logs one that stays.
    private static func empty(_ folder: String?, named name: String) {
        let path = folder ?? ""
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
        if FileManager.default.fileExists(atPath: path) {
            FileManager.default.moveItemAtPath(toTrash: folder)
        }
        if FileManager.default.fileExists(atPath: path) {
            NSLog("******** FAILED to clean the %@ directory: %@", name as NSString, (folder ?? "(null)") as NSString)
        }
    }

    // MARK: - The former plugins' dictionary of URL handlers

    /// Adds the dicom: URL scheme to the LaunchServices preferences when no
    /// handler has it (a former SDK method, which nothing calls). The handler
    /// written is the application that is running, under the identifier of
    /// its own bundle: a build with another identifier names itself.
    static func checkForOsirixMimeType() {
        let path = ("~/Library/Preferences/com.apple.LaunchServices.plist" as NSString).expandingTildeInPath
        let stored = FileManager.default.contents(atPath: path)
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let handlers = stored?["LSHandlers"] as? [Any]
        if handlers?.contains(where: { ($0 as? [String: Any])?["LSHandlerURLScheme"] as? String == "dicom" }) ?? false {
            return
        }
        // Without the file or its list of handlers there is nothing to add
        // to: the system keeps the handlers elsewhere, and the method leaves
        // them alone.
        guard let handlers else { return }
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        var updated = stored ?? [:]
        updated["LSHandlers"] = handlers + [["LSHandlerRoleAll": identifier, "LSHandlerURLScheme": "dicom"]]
        try? FileManager.default.removeItem(atPath: path)
        if let data = try? PropertyListSerialization.data(fromPropertyList: updated, format: .xml, options: 0) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}

/// The images loadImportStatusImages() loaded at launch, kept for the life of
/// the application so that they stay read.
@MainActor private enum ImportStatusImages {
    // Written once, when the application has finished launching.
    static var kept: [NSImage] = []
}
