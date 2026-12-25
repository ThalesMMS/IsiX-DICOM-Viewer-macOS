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
import IsiXHTTPServer
import IsiXPluginLoading
import IsiXPreferences

// What arrives from outside the application: isix://, horos:// and osirix:// links,
// files opened from the Finder or another application, and plugins to
// install. AppController keeps -getUrl:withReplyEvent:,
// -application:openFiles: and -installPlugins:, which AppKit and the former
// plugins send, and hands their work here.

/// The interface's methods run on the connection threads by design: each call
/// makes its own connection, and what has to happen on the main thread is sent
/// there. A link's request is handed to the queue of the links with it.
extension XMLRPCInterface: @unchecked Sendable {}

/// A link's XML-RPC call, as the queue of the links runs it.
struct LinkRequest: Sendable {
    let server: XMLRPCInterface?
    let methodName: String
    let parameters: [String: String]

    /// Runs the method in this process, as the XML-RPC server would for a
    /// call of the network, and logs its answer: a link has no caller to
    /// answer. Without an interface (protected mode) nothing runs.
    func run() {
        do {
            let response = try server?.methodCall(methodName, parameters: parameters)
            let code = (response as? [AnyHashable: Any])?["error"].map { "\($0)" } ?? "-"
            NSLog("horos URL %@ answered error %@", methodName as NSString, code as NSString)
        } catch {
            NSLog("horos URL %@ answered error %ld", methodName as NSString, (error as NSError).code)
        }
    }
}

/// Receives the files and the links that arrive during the launch, from before the
/// first thing in it that serves events: an alert, or the upgrade of the index of
/// the database. The main nib makes the application controller and the browser,
/// which opens the database, in no fixed order: with the controller second, nobody
/// handled what arrived meanwhile, and the system dropped it.
///
/// All of it is kept for the end of the launch, and the sender is always told that it
/// was taken. AppKit puts its own handler of the files in the place of this one as it
/// finishes launching, and the controller its own of the links once it is made.
@MainActor final class LaunchRequests: NSObject {
    private let openFiles: @MainActor @Sendable ([String]) -> Void
    private let openLink: @MainActor @Sendable (String) -> Void
    /// Whether a link was among what arrived.
    private(set) var receivedLink = false

    init(openFiles: @escaping @MainActor @Sendable ([String]) -> Void, openLink: @escaping @MainActor @Sendable (String) -> Void) {
        self.openFiles = openFiles
        self.openLink = openLink
    }

    /// The event manager does not keep its handlers: the caller keeps this one.
    func receive() {
        let events = NSAppleEventManager.shared()
        events.setEventHandler(self, andSelector: #selector(openDocuments(_:withReplyEvent:)),
                               forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
        events.setEventHandler(self, andSelector: #selector(getLink(_:withReplyEvent:)),
                               forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let documents = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        let items = documents.numberOfItems > 0 ? (1...documents.numberOfItems).compactMap { documents.atIndex($0) } : [documents]
        let paths = items.compactMap { $0.fileURLValue?.path }
        guard !paths.isEmpty else { return }
        if !LaunchEnd.keeps("files " + paths.joined(separator: "\n"), { [openFiles] in openFiles(paths) }) { openFiles(paths) }
    }

    @objc private func getLink(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let link = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else { return }
        receivedLink = true
        if !LaunchEnd.keeps("link " + link, { [openLink] in openLink(link) }) { openLink(link) }
    }
}

/// The requests from outside the application, on the main actor. The
/// application controller makes it once and keeps it.
@MainActor final class ExternalRequestHandler {

    private unowned let controller: AppController
    private let processGraph: ProcessGraph
    private let preferences: any PreferenceStore

    /// The queue horos:// links run their XML-RPC method on, one at a time.
    private let linkQueue = DispatchQueue(label: "horos.url-request", qos: .userInitiated)

    /// The links that arrived with the links turned off, while the user is
    /// asked whether to turn them on, and the alert that asks.
    private var linksAwaitingActivation = LinksAwaitingActivation<HorosSchemeURL>()
    private var activationAlert: NSAlert?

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

    /// Keeps `request` for the end of the launch while the launch upgrades the
    /// index of its database, and answers whether it did. The main run loop turns
    /// then, and what arrives finds neither a database nor its window: a link that
    /// launched the application would look for its study in nothing.
    private func waitsForTheDatabase(_ name: String, _ request: @escaping @MainActor @Sendable () -> Void) -> Bool {
        !DatabaseModelUpgrade.underWay.isEmpty && LaunchEnd.keeps(name, request)
    }

    // MARK: - Links

    /// An isix://, horos:// or osirix:// link, each handled the same way.
    /// Parsing lives in HorosSchemeURL so a Chrome 94+ protocol block and a
    /// missing StudyInstanceUID are not the same diagnosis. LaunchServices is
    /// not rewritten here; the schemes are in Info.plist, and which
    /// application the system gives them to is looked at once, at launch.
    func open(link: String?) {
        if waitsForTheDatabase("link " + (link ?? ""), { self.open(link: link) }) { return }
        if HorosSchemeURL.consumeDuplicate(link ?? "") {
            NSLog("horos URL ignored duplicate within 1s")
            return
        }

        let parsed = HorosSchemeURL.parse(link ?? "")

        if parsed.layer == "parser" {
            let fallback = link.flatMap { URL(string: $0) }
            if parsed.invocation == nil && fallback?.pathExtension == "xml" {
                BrowserController.asyncWADOXMLDownloadURL(fallback)
                return
            }
            NSLog("horos URL parser (%@): %@", parsed.code as NSString, parsed.message as NSString)
            return
        }

        guard let invocation = parsed.invocation else { return }

        if !preferences[NetworkPreferences.linkSchemeSupport] {
            // The alert names the request with its values; the log, the method and which parameters it had.
            NSLog("horos URL held, URL support is off: %@ with %@", (invocation.methodName ?? "image") as NSString,
                  invocation.parameters.keys.filter { $0 != "methodName" }.sorted().joined(separator: ", ") as NSString)
            guard linksAwaitingActivation.hold(invocation) else {
                // The question is on screen, in a modal session this link
                // arrived in: it names this request too, and its answer decides both.
                activationAlert?.informativeText = activationMessage
                activationAlert?.layout()
                return
            }
            let accepted = askToActivate()
            let links = linksAwaitingActivation.decide(accepted: accepted)
            guard accepted else {
                NSLog("horos URL not carried out: the user left URL support off")
                return
            }
            preferences.set(true, for: NetworkPreferences.linkSchemeSupport)
            processGraph.preferences.synchronize()
            NSLog("URL support turned on from the alert of a link")
            links.forEach { carryOut($0) }
            return
        }

        carryOut(invocation)
    }

    /// Asks whether to turn the links on, for the links that wait for it.
    private func askToActivate() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = NSLocalizedString("URL scheme", comment: "")
        alert.informativeText = activationMessage
        alert.addButton(withTitle: NSLocalizedString("No", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Activate", comment: "URL scheme: turns the links on"))
        activationAlert = alert
        defer { activationAlert = nil }
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// What the alert that offers to turn the links on says. The links have a
    /// switch of their own: a link runs inside the application, so turning
    /// them on opens no port and leaves the XML-RPC server as it is. The alert
    /// says so, and nothing has to start again.
    private var activationMessage: String {
        var message = NSLocalizedString("IsiX DICOM Viewer URL scheme [isix:// , horos:// , osirix://] is currently not activated!\r\rShould I activate it now?", comment: "")
            + "\r\r" + NSLocalizedString("Links run inside IsiX DICOM Viewer: activating them opens no network port and does not turn on the XML-RPC server.", comment: "URL scheme activation: what it does not open")
        // Each request is named, since it waits for the answer: a link from
        // a RIS otherwise only brings the app to the front.
        for link in linksAwaitingActivation.links {
            let request = RISRequestAlert.describe(method: link.methodName, parameters: link.parameters)
            message = message + "\r\r" + RISRequestAlert.waitsForActivation(request)
        }
        return message
    }

    /// Carries out the request of a link, with the links turned on.
    private func carryOut(_ invocation: HorosSchemeURL) {
        if let methodName = invocation.methodName, !methodName.isEmpty {
            // The methods tell the user about their failures, and the code is
            // logged. They run off the main thread, as the XML-RPC server runs
            // them: DisplayStudy and FindObject with PACS On-Demand query the
            // PACS and wait up to 20 s for the study, which froze the app, the
            // Activity panel and the Dock progress. One queue keeps the links
            // in the order they came.
            let request = LinkRequest(server: controller.lifecycle.requestInterface(), methodName: methodName, parameters: invocation.parameters)
            // Whoever can put a link in front of the user can have it opened: a
            // method that changes or ends what the user is doing runs only
            // after the user agrees to the request, named with its values.
            // A download from a host the user chose to trust is not asked about.
            let trusted = LinkTrustedHosts.list(in: preferences)
            if XMLRPCLinkPolicy.verdict(methodName: methodName, parameters: invocation.parameters, trustedHosts: trusted) == .confirm {
                // The request is named without the query of a download's
                // URL, which can carry a token.
                let described = RISRequestAlert.describe(method: methodName, parameters: invocation.parameters)
                NSLog("horos URL asks for %@: the user is asked first", methodName as NSString)
                var message = String(format: NSLocalizedString("A link asks IsiX DICOM Viewer to carry out the request %@.\r\rA link can come from any web page, e-mail or document. Carry it out only if you expected it.", comment: "URL scheme: confirmation of a request that changes or ends what the user is doing"), described)
                // A download whose URL names a host offers to trust that
                // host from now on; no other request does.
                let origin = methodName.lowercased() == XMLRPCLinkPolicy.downloadMethod ? XMLRPCLinkPolicy.downloadOrigin(invocation.parameters) : nil
                var always: String?
                if let origin {
                    if !origin.isSecure {
                        message += "\r\r" + NSLocalizedString("This link is not encrypted (http): what it downloads can be read or replaced on the network. “Always Allow” also accepts links that are not encrypted from this host.", comment: "URL scheme: confirmation of a download whose URL is http")
                    }
                    message += "\r\r" + String(format: NSLocalizedString("“Always Allow” adds %@ to the trusted hosts of the Listener settings (Open Links with IsiX…): its download links are then carried out without asking.", comment: "URL scheme: confirmation of a download, what the Always Allow button does; %@ is a host"), origin.entry)
                    always = String(format: NSLocalizedString("Always Allow %@", comment: "URL scheme: button that carries out the download and trusts its host from now on; %@ is a host"), origin.entry)
                }
                let answer = HorosAlertPanel.runCritical(title: NSLocalizedString("URL scheme", comment: ""), message: message,
                                                         defaultButton: NSLocalizedString("Cancel", comment: ""),
                                                         alternateButton: NSLocalizedString("Carry Out", comment: "URL scheme: carries out the link's request"), otherButton: always)
                if let origin, always != nil, answer == HorosAlertPanel.otherResponse {
                    LinkTrustedHosts.add(XMLRPCLinkTrustedHost(trusting: origin), in: preferences)
                    processGraph.preferences.synchronize()
                    NSLog("horos URL %@: the user trusts the host %@ from now on", methodName as NSString, origin.entry as NSString)
                } else if answer != HorosAlertPanel.alternateResponse {
                    NSLog("horos URL %@ not carried out: the user declined", methodName as NSString)
                    return
                }
            }
            linkQueue.async { request.run() }
            return
        }

        if let imageSpecifier = invocation.imageSpecifier, !imageSpecifier.isEmpty {
            openImage(imageSpecifier)
        }
    }

    /// A link to one image, "SOPClassUID+SOPInstanceUID": found among the
    /// selected study's images, else in the series of its class, and
    /// opened; the reason is told when it is not.
    private func openImage(_ imageSpecifier: String) {
        let components = imageSpecifier.components(separatedBy: "+")
        guard components.count == 2 else { return }
        let sopClassUID = components[0], sopInstanceUID = components[1]
        let searchedUID = DicomImage.sopInstanceUIDEncode(sopInstanceUID)
        var succeeded = false
        browser?.lastStudyNotOpenedReason = nil

        // First, among the images of the selection.
        let selection = NSMutableArray()
        _ = browser?.files(forDatabaseOutlineSelection: selection)
        let context = browser?.database?.managedObjectContext

        N2ManagedObjectContextPerformAndWait(context) {
            if let exception = HorosObjCException.caught({
                let matching = selection.compactMap { $0 as? DicomImage }
                    .filter { ($0.compressedSopInstanceUID as NSData?)?.isEqual(toSopInstanceUID: searchedUID) ?? false }
                if let image = matching.last {
                    // A refusal here used to be recorded as a success: the link
                    // was answered, no viewer appeared, and the second search
                    // below was skipped because of it.
                    succeeded = self.browser?.display(image.series?.study, object: image, command: "Open") ?? false
                }
            }) {
                LogText.log(exception, stack: true, in: "-[AppController getUrl:withReplyEvent:]")
            }
        }

        // Then in the entire database.
        if !succeeded, let context, let searchedUID {
            N2ManagedObjectContextPerformAndWait(context) {
                if let exception = HorosObjCException.caught({
                    // A failed fetch finds no image.
                    if let found = (try? SOPInstanceSearch.image(encoded: searchedUID, sopClassUID: sopClassUID, in: context)) as? DicomImage {
                        succeeded = self.browser?.display(found.series?.study, object: found, command: "Open") ?? false
                    }
                }) {
                    LogText.log(exception, stack: true, in: "-[AppController getUrl:withReplyEvent:]")
                }
            }
        }

        // Somebody clicked a link and is waiting on a viewer. Saying nothing at
        // all is what made "the viewer never opened" a report with nothing in it.
        if !succeeded {
            var reason = browser?.lastStudyNotOpenedReason
            if (reason ?? "").isEmpty {
                reason = StudyNotOpenedReason.reasonForNoStudy()
            }
            // One line that is complete on its own: nothing matched here, so the
            // browser may never have been asked and may have logged nothing.
            NSLog("%@%@ - the link asked for image %@", StudyNotOpenedReason.logPrefix() as NSString, (reason ?? "(null)") as NSString, sopInstanceUID as NSString)
            _ = HorosAlertPanel.run(title: NSLocalizedString("Open Image", comment: ""), message: reason ?? "", defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    // MARK: - Files

    /// Files opened from the Finder or another application: a file a viewer
    /// shows brings that viewer to the front; the others, less the plugins
    /// given with --LoadPlugin, are added to the database.
    func open(files filenames: [Any]) {
        let paths = filenames.compactMap { $0 as? String }
        if waitsForTheDatabase("files " + paths.joined(separator: "\n"), { self.open(files: paths) }) { return }
        if filenames.count == 1, let first = filenames.first as? String { // for iChat Theatre... (drag & drop a DICOM file on the video chat window)
            for viewer in processGraph.viewerRegistry.displayedViewers {
                for image in (viewer.fileList() as? [Any]) ?? [] {
                    if let shown = (image as? NSObject)?.perform(NSSelectorFromString("path"))?.takeUnretainedValue() as? String, shown == first {
                        viewer.window?.makeKey()
                        return
                    }
                }
            }
        }

        // exclude --LoadPlugin arguments
        let arguments = ProcessInfo.processInfo.arguments
        let loadedPlugins = Set(zip(arguments, arguments.dropFirst()).filter { $0.0 == "--LoadPlugin" }.map(\.1))
        let passed = filenames.filter { path in !((path as? String).map(loadedPlugins.contains) ?? false) }

        browser?.addChosenFiles(passed.compactMap { $0 as? String }, inBackground: true)
    }

    // MARK: - Plugins

    /// Plugins to install, after the user agreed: a bundle that cannot be
    /// installed, a former plugin among them, is refused with its reason
    /// before anything is asked or changed.
    func installPlugins(_ paths: [Any]) {
        #if !MACAPPSTORE
        var refusals: [String] = []
        let paths: [String] = paths.compactMap { pathObject in
            guard let path = pathObject as? String else { return nil }
            guard let refusal = PluginManager.pluginInstallRefusal(atPath: path) else { return path }
            refusals.append((path as NSString).lastPathComponent + ": " + refusal)
            return nil
        }
        if !refusals.isEmpty {
            HorosAlertPanel.runCritical(title: NSLocalizedString("Plugins Installation", comment: ""),
                                        message: String(format: NSLocalizedString("The plugin cannot be installed. The existing installation was preserved. %@", comment: ""), refusals.joined(separator: "\n\n") as NSString),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
        if paths.isEmpty { return }

        let replacing = NSLocalizedString(" will be replaced by ", comment: "")
        let strVersion = NSLocalizedString(" version ", comment: "")
        var replacingPlugins = ""

        /// -appendString: of the former code: a nil or non-string argument raises, as it did.
        func appendToReplacingPlugins(_ value: Any?) {
            guard let value = value as? String else {
                NSException(name: .invalidArgumentException, reason: "-[__NSCFString appendString:]: nil argument", userInfo: nil).raise()
                return
            }
            replacingPlugins += value
        }

        for path in paths {
            let pluginBundleName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension

            let bundleURL = URL(fileURLWithPath: (path as NSString).resolvingAlias())
            // As the plugins list, which gives the version of the installed one.
            let pluginBundleVersion = PluginBundleVersion.declared(byBundleAt: bundleURL) ?? ""

            for case let plug as [String: Any] in PluginManager.pluginsList() ?? []
                where (plug["entryPath"] as? String).map(SameNamePlugins.nameKey) == SameNamePlugins.nameKey(path) {
                appendToReplacingPlugins(plug["name"])
                appendToReplacingPlugins(strVersion)
                appendToReplacingPlugins(plug["version"])
                appendToReplacingPlugins(replacing)
                appendToReplacingPlugins(pluginBundleName)
                appendToReplacingPlugins(strVersion)
                appendToReplacingPlugins(pluginBundleVersion)
                appendToReplacingPlugins(".\n\n")
            }
        }

        let pluginNames = paths.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }.joined(separator: ", ")
        if !replacingPlugins.isEmpty { replacingPlugins = String(replacingPlugins.utf16.dropLast(2)) ?? replacingPlugins }

        let areYouSure = NSLocalizedString("Are you sure you want to install", comment: "")
        var message = paths.count == 1
            ? String(format: NSLocalizedString("%@ the plugin named : %@ ?", comment: ""), areYouSure as NSString, pluginNames as NSString)
            : String(format: NSLocalizedString("%@ the following plugins : %@ ?", comment: ""), areYouSure as NSString, pluginNames as NSString)
        if !replacingPlugins.isEmpty {
            message = message + "\n\n" + replacingPlugins
        }

        let answer = HorosAlertPanel.run(title: NSLocalizedString("Plugins Installation", comment: ""), message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil)

        if answer != 0 {
            // A new plugin loads now, as one from the catalog does. One that takes
            // the place of a plugin of this session loads at the next launch, and
            // one that goes to a folder of disabled plugins stays disabled.
            var needsRestart = false
            var notLoaded: [String] = []
            for path in paths {
                guard let installation = PluginManager.installPlugin(at: path), installation.isActive else { continue }
                if installation.needsRestart {
                    needsRestart = true
                    continue
                }
                PluginManager.loadPlugin(atPath: installation.path)
                let outcome = PluginManagerCAPILoadOutcome((installation.path as NSString).resolvingAlias(), true)
                if outcome["loadState"] as? String != NSLocalizedString("Loaded", comment: "") {
                    notLoaded.append((installation.path as NSString).lastPathComponent + "\n" + (outcome["loadReason"] as? String ?? ""))
                }
            }

            controller.installPluginMenus()

            // refresh the plugin manager window (if open)
            for window in NSApp.windows {
                (window.windowController as? PluginManagerController)?.refreshPluginList()
            }

            if !notLoaded.isEmpty {
                HorosAlertPanel.run(title: NSLocalizedString("Plugins Not Loaded", comment: ""),
                                    message: NSLocalizedString("These plugins could not be loaded. They stay in the plugins folder, and Plugins Manager lists them under Loading Details.", comment: "")
                                        + "\n\n" + notLoaded.joined(separator: "\n\n"),
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
            if needsRestart { PluginManager.askForRestartAfterPluginChanges() }
        }
        #endif
    }
}
