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
import IsiXDICOMNetwork
import IsiXPreferences
import Synchronization

/// `static volatile int sendControllerObjects`: the SendController instances
/// alive, which BrowserController asks before quitting, with the sends they
/// queued. Atomic: a controller may be released after the main thread's pool.
private let liveSendControllers = Atomic<Int32>(0)

/// What %@ printed for an object: its description, or (null).
private func describe(_ object: Any?) -> String {
    guard let object = object else { return "(null)" }
    return (object as AnyObject).description
}

/// -intValue of an NSNumber or NSString; 0 for nil, as a message to nil.
private func intValue(_ object: Any?) -> Int32 {
    if let number = object as? NSNumber { return number.int32Value }
    if let string = object as? NSString { return string.intValue }
    return 0
}

/// Window Controller for DICOM Send (Send.xib): the sheet that chooses the
/// destination and what to send, and the request it makes of that choice.
/// The send itself is `DICOMSendQueue`'s, on threads the Activity window
/// lists (`ActivitySendTransport`).
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/SendController.h> are those of the former class, the File's Owner of
/// Send.xib.
///
/// Whoever makes a controller does not release it, as under the former
/// manual retain/release: the controller gives that reference back once its
/// send is queued, or when the sheet is cancelled or nothing is left to send.
@objc(SendController)
public final class SendController: NSWindowController {
    /// The process's preferences and send queue, from whoever made the controller.
    let processGraph: ProcessGraph

    // Ivars of the former class.
    private var _files: [Any] = []
    /// The images among the files, each once, with what a send reads of them,
    /// read as they were chosen. The index of a shared database is replaced
    /// every two minutes: under an open sheet, or while the files were
    /// downloaded, its images lose their path, their series and their patient.
    private var _chosen: [Chosen] = []
    /// Where the ROIs, annotations and reports of the studies of those images
    /// are read, once the sheet opened, and those read since "Include ROIs,
    /// Comments, Reports" was on: for the number of files of the sheet, and for
    /// a send whose images lost their data since. Nil until they were read.
    private var _companionsSource: SendCompanionsSource?
    private var _companions: [DICOMSendSelection.Companion]?
    /// The thread that reads them, if any.
    private var _companionsReading: Thread?
    private struct Chosen {
        let image: DicomImage
        let item: DICOMSendSelection.Item
    }
    private var _numberFiles: String?
    private var _keyImageIndex: Int = 0
    /// The destinations as the sheet lists them, and the one chosen.
    private var _destinations: SendDestinationList
    private var _destinationServer: [AnyHashable: Any]?
    /// Set by +sendFiles:toNode:usingSyntax:, whose sends take the series of
    /// the application with them whatever the setting says.
    private var _alwaysSendsAppSeries = false
    /// The transfer syntax +sendFiles:toNode:usingSyntax: was asked for; nil
    /// for a send of the sheet, which goes in the syntax the sheet shows.
    private var _askedTransferSyntax: Int?

    // Instance variables of an older header of the former Horos and OsiriX
    // plugin SDK, each exported at its field's offset for the plugins built
    // with it. sendROIs is written where a send decides whether the series
    // of the application go with it, and never read: that is decided for
    // each send from the preference and from who asked. The other two have
    // nothing behind them and stay nil, never retained: the send reports in
    // the Activity window, with no wait window, and the queue of the sends
    // makes the store of each destination on its own thread. They are typed
    // as any object: this file names neither class.
    final var sendROIs = false
    final unowned(unsafe) var _waitSendWindow: AnyObject?, storeSCU: AnyObject?

    // Outlets the xib sets: ivars of the former class.
    @IBOutlet @objc var newServerList: NSPopUpButton!
    @IBOutlet @objc var keyImageMatrix: NSMatrix!
    @IBOutlet @objc var numberImagesTextField: NSTextField!
    @IBOutlet @objc var addressAndPort: NSTextField!
    @IBOutlet @objc var syntaxListOffis: NSPopUpButton!
    @IBOutlet @objc var sendButton: NSButton!

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    public override var windowNibName: NSNib.Name? {
        return "Send"
    }

    /// The controllers alive and the sends queued or running.
    @objc(sendControllerObjects)
    public class func sendControllerObjects() -> Int32 {
        let sends = Int32(truncatingIfNeeded: ProcessGraph.process.dicomSendQueue.pendingSends)
        return liveSendControllers.load(ordering: .relaxed) &+ sends
    }

    /// The destinations the sheet lists: the DIMSE nodes that send, then the
    /// DICOMweb nodes with Send on, which STOW-RS sends to. The DIMSE
    /// nodes come first so that `lastSendServer` keeps naming the same one.
    static func destinations() -> [[String: Any]] {
        let dimse = DICOMNodeService.dicomNodes(sendOnly: true, queryRetrieveOnly: false)
        return dimse.map(\.propertyList) + DICOMwebSources.sendDestinations()
    }

    @objc(sendFiles:toNode:)
    public class func sendFiles(_ files: [Any]!, toNode node: [AnyHashable: Any]!) {
        return SendController.sendFiles(files, toNode: node, usingSyntax: Int32(SendExplicitLittleEndian.rawValue))
    }

    @objc(sendFiles:toNode:usingSyntax:)
    public class func sendFiles(_ files: [Any]!, toNode node: [AnyHashable: Any]!, usingSyntax syntax: Int32) {
        let sendController = SendController(files: files)
        // A send asked this way takes the ROIs and the other series of the
        // application with it, in the syntax asked, whatever the Send sheet
        // shows: the send is told both, and the sheet's settings are not
        // written. The syntax was once stored for the send to read, and left
        // there as the one the sheet showed next.
        sendController._alwaysSendsAppSeries = true
        sendController._askedTransferSyntax = Int(syntax)

        _ = Unmanaged.passRetained(sendController) // given back once the send is queued
        sendController.sendToNode(node)
    }

    @objc(sendFiles:)
    public class func sendFiles(_ files: [Any]!) {
        if PreferencesSource.process.preferences[NetworkPreferences.dicomSendAllowed] == false {
            HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send", comment: ""), message: NSLocalizedString("DICOM Sending is not activated. Contact your PACS manager for more information about DICOM Send.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return
        }

        if (files?.count ?? 0) > 0 {
            if SendController.destinations().count > 0 {
                let sendController = SendController(files: files)
                _ = Unmanaged.passRetained(sendController) // given back once the send is queued
                sendController.readCompanions()

                if let sheet = sendController.window {
                    if let parent = NSApp.mainWindow {
                        parent.beginSheet(sheet) { response in
                            sendController.sheetDidEnd(sheet, returnCode: Int32(response.rawValue), contextInfo: nil)
                        }
                    } else {
                        sheet.makeKeyAndOrderFront(sendController)
                    }
                }
            } else {
                HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send", comment: ""), message: NSLocalizedString("No DICOM destinations available. See Preferences to add DICOM locations.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        } else {
            HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send", comment: ""), message: NSLocalizedString("No files are selected...", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }

    /// Send.xib enables the "Only key images" radio with `self.hasKeyImages`.
    @objc(hasKeyImages)
    public func hasKeyImages() -> Bool {
        return _chosen.contains { $0.item.isKeyImage }
    }

    /// Send.xib enables the "Only Secondary Captures" radio with
    /// `self.hasSecondaryCapturesImages`.
    @objc(hasSecondaryCapturesImages)
    public func hasSecondaryCapturesImages() -> Bool {
        return _chosen.contains { $0.item.isSecondaryCapture }
    }

    @objc(initWithFiles:)
    public convenience init(files: [Any]!) {
        self.init(files: files, processGraph: ProcessGraph.process)
    }

    init(files: [Any]!, processGraph: ProcessGraph) {
        self.processGraph = processGraph
        _destinations = SendDestinationList(SendController.destinations(),
                                            choosing: processGraph.preferences[NetworkPreferences.lastSendServer])
        super.init(window: nil)

        NSLog("SendController initWithFiles: %d files", Int32(truncatingIfNeeded: files?.count ?? 0))

        liveSendControllers.wrappingAdd(1, ordering: .relaxed)

        _files = files ?? []
        _chosen = Self.read(_files)
        // The browser's copies of the files and, below, of the sheet and of
        // the destination of a send, for a plugin built with an older header
        // of the former SDK, when the browser itself showed the sheet. The
        // files leave the browser when the sheet ends or the send is queued.
        BrowserOlderInstanceVariables.send(files: _files, of: processGraph.browserWindow)

        showNumberOfFiles()

        _keyImageIndex = SendWhatFilter.resolvedIndex(processGraph.preferences[NetworkPreferences.lastSendWhat],
                                                      hasKeyImages: self.hasKeyImages(),
                                                      hasSecondaryCaptures: self.hasSecondaryCapturesImages())

        NSUserDefaultsController.shared.addObserver(self, forValuesKey: NetworkPreferences.dicomNodes.name, options: .initial, context: nil)
        NSUserDefaultsController.shared.addObserver(self, forValuesKey: NetworkPreferences.dicomwebNodes.name, options: [], context: nil)
        NSUserDefaultsController.shared.addObserver(self, forValuesKey: NetworkPreferences.sendControllerConcurrentThreads.name, options: .initial, context: nil)
        NSUserDefaultsController.shared.addObserver(self, forValuesKey: NetworkPreferences.sendsROIs.name, options: [], context: nil)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(updateDestinationPopup(_:)),
                                               name: NSNotification.Name("DCMNetServicesDidChange"),
                                               object: nil)
    }

    /// The images among `files`, each once, as values.
    private static func read(_ files: [Any]) -> [Chosen] {
        var seen = Set<ObjectIdentifier>()
        let images = files.compactMap { $0 as? DicomImage }.filter { seen.insert(ObjectIdentifier($0)).inserted }
        var items: [DICOMSendSelection.Item] = []
        if !readsDatabase({ items = DICOMSendSelection.items(of: images) }) {
            // One image has no file; the others are sent.
            items = images.map { image in
                var item = DICOMSendSelection.Item(patientUID: nil, patientName: nil, path: nil)
                readsDatabase { item = DICOMSendSelection.items(of: [image])[0] }
                return item
            }
        }
        return zip(images, items).map(Chosen.init)
    }

    /// Whether `work` went through: Core Data raises for an image deleted
    /// since it was chosen, which is logged.
    @discardableResult private static func readsDatabase(_ work: () -> Void) -> Bool {
        do {
            try HorosObjCException.perform { work() }
            return true
        } catch {
            NSLog("***** SendController exception: %@", LogText.error(error))
            return false
        }
    }

    /// Reads what the sheet's "Include ROIs, Comments, Reports" adds to the
    /// images, which may be one series of a study, or one image, from now on
    /// and only while it is on. In a shared database they are files to
    /// download: the sheet does not wait for them, and shows how many files
    /// there are with them once they came.
    func readCompanions() {
        _companionsSource = SendCompanionsSource(images: _chosen.map(\.image))
        readCompanionsIfIncluded()
    }

    private func readCompanionsIfIncluded() {
        showNumberOfFiles()
        guard processGraph.preferences[NetworkPreferences.sendsROIs] else { return stopReadingCompanions() }
        guard let source = _companionsSource, _companions == nil, _companionsReading == nil else { return }
        _companionsReading = ActivityThread.startUnlisted(name: "DICOM Send: ROIs, annotations and reports") { [weak self] _ in
            let companions = source.read(), reading = ObjectIdentifier(Thread.current)
            onMainActor { [weak self] in
                guard let self, let current = self._companionsReading, ObjectIdentifier(current) == reading else { return }
                self._companionsReading = nil
                self._companions = companions
                self.showNumberOfFiles()
            }
        }
    }

    private func stopReadingCompanions() {
        _companionsReading?.cancel()
        _companionsReading = nil
    }

    /// The files of the images, each once, and those that go with them when
    /// the sheet includes them; the images without a file count as one more.
    private func showNumberOfFiles() {
        var items = _chosen.map(\.item)
        if let _companions, processGraph.preferences[NetworkPreferences.sendsROIs] {
            items = DICOMSendSelection.completing(items, with: _companions)
        }
        setNumberFiles(String(format: "%d", Int32(truncatingIfNeeded: Set(items.map(\.path)).count)))
    }

    public required init?(coder: NSCoder) {
        processGraph = ProcessGraph.process
        _destinations = SendDestinationList([], choosing: 0)
        super.init(coder: coder)
    }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if (object as AnyObject?) === NSUserDefaultsController.shared {
            // The shared defaults controller notifies on the thread that wrote
            // the default.
            onMainActor { self.defaultsDidChange(keyPath) }
        }
    }

    private func defaultsDidChange(_ keyPath: String?) {
        if keyPath == NetworkPreferences.controllerKeyPath(NetworkPreferences.dicomNodes) || keyPath == NetworkPreferences.controllerKeyPath(NetworkPreferences.dicomwebNodes) {
            updateDestinationPopup(nil)
        }

        if keyPath == NetworkPreferences.controllerKeyPath(NetworkPreferences.sendsROIs), _companionsSource != nil { readCompanionsIfIncluded() }

        // The current node keeps the thread count chosen for it. A list given
        // as an argument of the launch is not written back to the preferences.
        let store = DICOMNodeService.store
        if keyPath == NetworkPreferences.controllerKeyPath(NetworkPreferences.sendControllerConcurrentThreads) && !store.dicomNodesGivenAsArgument {
            let currentServer = self.server() as? [String: Any]
            // -isEqualToString: of a nil string, or with one, answered NO.
            func same(_ value: String?, _ key: String) -> Bool {
                guard let value, let current = currentServer?[key] as? String else { return false }
                return value == current
            }
            // The node keeps the value in the form it is stored in; the send reads it as an integer.
            let threads = processGraph.preferences[NetworkPreferences.sendControllerConcurrentThreads.reading(as: PropertyListValue?.self)]
            store.updateFirstDICOMNode(where: { same($0.address, DICOMNode.Key.address) && same($0.nodeDescription, DICOMNode.Key.description) }) {
                $0["SendControllerConcurrentThreads"] = threads
            }
        }
    }

    public override func windowDidLoad() {
        super.windowDidLoad()
        BrowserOlderInstanceVariables.sendSheetLoaded(window, keyImages: keyImageMatrix, syntaxes: syntaxListOffis, count: numberImagesTextField,
                                                      of: processGraph.browserWindow)

        if !_files.isEmpty {
            updateDestinationPopup(nil)

            _ = keyImageMatrix?.selectCell(withTag: _keyImageIndex)

            selectServer(newServerList)
        }
    }

    deinit {
        NSUserDefaultsController.shared.removeObserver(self, forValuesKey: NetworkPreferences.dicomNodes.name)
        NSUserDefaultsController.shared.removeObserver(self, forValuesKey: NetworkPreferences.dicomwebNodes.name)
        NSUserDefaultsController.shared.removeObserver(self, forValuesKey: NetworkPreferences.sendControllerConcurrentThreads.name)
        NSUserDefaultsController.shared.removeObserver(self, forValuesKey: NetworkPreferences.sendsROIs.name)

        NotificationCenter.default.removeObserver(self)

        liveSendControllers.wrappingSubtract(1, ordering: .relaxed)

        NSLog("SendController Released")
    }

    @objc(numberFiles)
    public dynamic func numberFiles() -> String! {
        return _numberFiles
    }

    @objc(setNumberFiles:)
    public dynamic func setNumberFiles(_ numberFiles: String!) {
        _numberFiles = numberFiles
    }

    /// The node of the send once it is queued, and until then the one the
    /// sheet shows; nil when that one left the list.
    @objc(server)
    public func server() -> Any! {
        return _destinationServer ?? _destinations.chosen
    }

    // MARK: Accessors functions

    @objc(serverAtIndex:)
    public func server(at index: Int32) -> Any! {
        // As listed in the menu, whose places these are.
        let serversArray = _destinations.destinations

        if index > -1 && Int(index) < serversArray.count {
            return serversArray[Int(index)]
        }

        return nil
    }

    @IBAction @objc(selectServer:)
    public func selectServer(_ sender: Any!) {
        let index = (sender as? NSPopUpButton)?.indexOfSelectedItem ?? 0
        _destinations.choose(index)

        let preferences = processGraph.preferences
        if _destinations.index != nil { preferences.set(index, for: NetworkPreferences.lastSendServer) }

        let server = self.server() as? [AnyHashable: Any]
        if let server {
            let preferredTS = intValue(server["TransferSyntax"])

            preferences.set(Int(preferredTS), for: NetworkPreferences.sendTransferSyntax)

            if server["SendControllerConcurrentThreads"] != nil {
                preferences.set(Int(intValue(server["SendControllerConcurrentThreads"])), for: NetworkPreferences.sendControllerConcurrentThreads)
            }
        }
        showDestination()
    }

    /// The address of the destination chosen, and whether the sheet can send:
    /// not to one that left the list, until another is chosen.
    private func showDestination() {
        let server = self.server() as? [AnyHashable: Any]
        sendButton?.isEnabled = server != nil
        guard let server else {
            addressAndPort?.stringValue = NSLocalizedString("No longer available: choose a destination.",
                                                            comment: "Send sheet, in place of the address of the destination chosen, which left the list")
            syntaxListOffis?.isEnabled = false
            return
        }

        // A DICOMweb node sends in its own Send Syntax, to {address}/studies.
        if DICOMwebSources.isDICOMwebServer(server) {
            addressAndPort?.stringValue = DICOMwebSources.storeURL(forServer: server)
            syntaxListOffis?.isEnabled = false
        } else {
            addressAndPort?.stringValue = String(format: "%@ : %@", describe(server["Address"]), describe(server["Port"]))
            syntaxListOffis?.isEnabled = true
        }
    }

    /// Send.xib binds the radios' selected index to `keyImageIndex`.
    @objc(keyImageIndex)
    public dynamic func keyImageIndex() -> Int32 {
        return Int32(truncatingIfNeeded: _keyImageIndex)
    }

    @objc(setKeyImageIndex:)
    public dynamic func setKeyImageIndex(_ index: Int32) {
        _keyImageIndex = Int(index)
        processGraph.preferences.set(Int(index), for: NetworkPreferences.lastSendWhat)
    }

    // MARK: sheet functions

    @objc(sheetDidEnd:returnCode:contextInfo:)
    public func sheetDidEnd(_ sheet: NSWindow!, returnCode: Int32, contextInfo: UnsafeMutableRawPointer?) {
    }

    @IBAction @objc(endSelectServer:)
    public func endSelectServer(_ sender: Any!) {
        let tag = (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag ?? 0

        // The destination left the list: the sheet stays for another choice.
        guard tag == 0 || self.server() != nil else { return }

        self.window?.orderOutAndEndSheet(returnCode: NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.RawValue(tag)))
        var chosen = _chosen
        BrowserOlderInstanceVariables.send(files: nil, of: processGraph.browserWindow)
        // What a send takes is read again as it is then.
        defer { stopReadingCompanions() }

        if tag != 0 { //User clicks OK Button
            if _keyImageIndex == 1 { chosen = chosen.filter { $0.item.isKeyImage } }

            if _keyImageIndex == 2 { chosen = chosen.filter { $0.item.isSecondaryCapture } }

            if !chosen.isEmpty {
                guard IncompleteStudyMarks.shared.confirmsLeaving(chosen.map(\.image), title: NSLocalizedString("DICOM Send", comment: "")) else {
                    _ = Unmanaged.passUnretained(self).autorelease()
                    return
                }
                send(chosen, to: self.server() as? [AnyHashable: Any], withCompanions: true)
            } else {
                HorosAlertPanel.run(title: NSLocalizedString("DICOM Send", comment: ""), message: NSLocalizedString("There are no files of selected type to send.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)

                _ = Unmanaged.passUnretained(self).autorelease()
            }
        } else { // Cancel
            _ = Unmanaged.passUnretained(self).autorelease()
        }
    }

    @objc(sendToNode:)
    public func sendToNode(_ node: [AnyHashable: Any]!) {
        sendToNode(node, objects: nil)
    }

    /// Queues the send of `objects` (the controller's files when nil) to
    /// `node` (the destination the sheet shows when nil). The reference its
    /// creator never released is given back afterwards on the main thread, in
    /// an autorelease pool of its own, as the former send did when it ended.
    @objc(sendToNode:objects:)
    public func sendToNode(_ node: [AnyHashable: Any]!, objects: [Any]!) {
        send(objects.map(Self.read) ?? _chosen, to: node)
    }

    /// `withCompanions` is the sheet's: whoever asks for a send without it, a
    /// plugin or a script, chose what goes. The send is queued now, or, when
    /// companions go with it, as soon as they were read off the main thread:
    /// the controller, which quitting counts as a send, stays until then.
    private func send(_ chosen: [Chosen], to node: [AnyHashable: Any]?, withCompanions: Bool = false) {
        _destinationServer = node
        BrowserOlderInstanceVariables.send(destination: node, of: processGraph.browserWindow)
        let sendsAppSeries = _alwaysSendsAppSeries || processGraph.preferences[NetworkPreferences.sendsROIs]
        sendROIs = sendsAppSeries
        let items = itemsToSend(chosen, sendsAppSeries: sendsAppSeries)
        // With the settings of now, whatever another sheet shows meanwhile.
        let request = sendRequest(to: node, batches: [])
        guard withCompanions, sendsAppSeries else { return queue(items, request, sendsAppSeries: sendsAppSeries) }
        // As they are now, unless the index was replaced: then as the sheet read them.
        var isIndexReplaced = true
        Self.readsDatabase { isIndexReplaced = !chosen.allSatisfy { $0.image.series?.study != nil } }
        if let _companions, isIndexReplaced { return queue(DICOMSendSelection.completing(items, with: _companions), request, sendsAppSeries: true) }
        guard let source = _companionsSource ?? (isIndexReplaced ? nil : SendCompanionsSource(images: chosen.map(\.image))) else {
            return queue(items, request, sendsAppSeries: true)
        }
        ActivityThread.startListed(name: NSLocalizedString("Sending...", comment: ""), configure: {
            $0.status = NSLocalizedString("Downloading files...", comment: "")
        }) { [weak self] in
            let companions = source.read(), isCancelled = Thread.current.isCancelled
            // Queuing may open an alert.
            onMainRunLoop { [weak self] in
                guard let self else { return }
                if isCancelled {
                    self.giveBack()
                } else {
                    self.queue(DICOMSendSelection.completing(items, with: companions), request, sendsAppSeries: true)
                }
            }
        }
    }

    /// Queues the send of `items` as `request` says, and gives the controller back.
    private func queue(_ items: [DICOMSendSelection.Item], _ request: DICOMSendRequest, sendsAppSeries: Bool) {
        defer { giveBack() }
        var request = request
        request.batches = DICOMSendSelection.batches(of: items, sendsAppSeries: sendsAppSeries)
        if !request.batches.isEmpty {
            processGraph.dicomSendQueue.enqueue(request, through: ActivitySendTransport())
        }
        reportFilesMissing(DICOMSendSelection.filesMissing(in: items, sendsAppSeries: sendsAppSeries))
    }

    /// Gives back the reference that whoever made the controller never released.
    private func giveBack() {
        DispatchQueue.main.async { _ = Unmanaged.passUnretained(self).autorelease() }
    }

    /// Says how many of the images asked for stayed behind for want of a file:
    /// nothing else would, since the sends of the others end well.
    private func reportFilesMissing(_ files: (missing: Int, asked: Int)) {
        guard files.missing > 0 else { return }
        let message = files.missing == files.asked
            ? NSLocalizedString("Nothing was sent: the files of the selected images are not available. If they are in a shared database, check that it is connected, then select the images again.",
                                comment: "DICOM Send, no image of the send has a file")
            : String(format: NSLocalizedString("Images not sent because their files are not available: %ld of %ld. The others are being sent.",
                                               comment: "DICOM Send, some images of the send have no file: how many, of how many"), files.missing, files.asked)
        HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send", comment: ""), message: message, defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    // MARK: The request

    /// The images chosen, as they were read, and the reports that had to be
    /// archived for them. A file already among them goes once.
    private func itemsToSend(_ chosen: [Chosen], sendsAppSeries: Bool) -> [DICOMSendSelection.Item] {
        var items = chosen.map(\.item)
        guard sendsAppSeries else { return items }
        Self.readsDatabase {
            // The reports go as they are now, not as the last activation
            // found them: an SR there was is written over in its own file.
            let images = chosen.map(\.image)
            if let reports = processGraph.currentBrowser?.reports {
                items += DICOMSendSelection.items(of: Array(reports.archivingReports(of: images).dropFirst(images.count)))
            }
        }
        return items
    }

    /// The send of `batches` to `node`, with the settings of the preferences.
    private func sendRequest(to node: [AnyHashable: Any]?, batches: [DICOMSendRequest.Batch]) -> DICOMSendRequest {
        let preferences = processGraph.preferences

        // The destination named, or else the one the sheet shows.
        let entry = (node ?? self.server() as? [AnyHashable: Any]) as? [String: Any] ?? [:]
        let destination = DICOMNode(propertyList: entry) ?? DICOMNode(entry: entry.compactMapValues { PropertyListValue($0) })

        let route: DICOMSendRoute
        if DICOMwebSources.isDICOMwebServer(node) {
            route = .dicomweb
        } else if DirectTransferPolicy.route(server: node as? [String: Any] ?? [:], destinationChosen: node != nil,
                                             authorized: ((node?["HorosDirectTransferToken"] as? NSString)?.length ?? 0) > 0)
                    == DirectTransferPolicy.routeDirect {
            route = .directTransferFirst
        } else {
            route = .cStore
        }

        let associations = DICOMSendOptions.associationsPerBatch(
            requested: preferences[NetworkPreferences.sendControllerConcurrentThreads],
            maximum: preferences[NetworkPreferences.maximumSendControllerConcurrentThreads])
        if associations > 1 {
            NSLog("DCMTKStoreSCU threads: %d", Int32(bitPattern: associations))
        }
        let options = DICOMSendOptions(callingAETitle: UserDefaults.defaultAETitle(), associationsPerBatch: associations,
                                       mostConcurrentSends: preferences[NetworkPreferences.maximumSendGlobalControllerConcurrentThreads],
                                       retry: DICOMSendRetry(preference: preferences[NetworkPreferences.sendRetryOnFailure]))
        return DICOMSendRequest(destination: destination, batches: batches,
                                transferSyntax: _askedTransferSyntax ?? preferences[NetworkPreferences.sendTransferSyntax], compression: 1,
                                route: route, options: options)
    }

    // MARK: serversArray functions

    /// Lists the destinations as they are now, with the one chosen still
    /// chosen: the menu, the address, the syntax and the node Send goes to
    /// change together, or none does.
    @objc(updateDestinationPopup:)
    public func updateDestinationPopup(_ note: Notification!) {
        let before = _destinations, listed = SendController.destinations()
        _destinations.replace(with: listed)

        if let newServerList = newServerList {
            newServerList.removeAllItems()
            for destination in _destinations.destinations {
                var title = String(format: "%@ - %@", describe(destination["AETitle"]), describe(destination["Description"]))

                while newServerList.indexOfItem(withTitle: title) != -1 {
                    title = title + " "
                }

                newServerList.addItem(withTitle: title)
            }

            newServerList.selectItem(at: _destinations.index ?? -1)

            let preferences = processGraph.preferences
            if let index = _destinations.index, index != before.index { preferences.set(index, for: NetworkPreferences.lastSendServer) }
            // The syntax set for this send stays, unless the node's own changed.
            if let chosen = _destinations.chosen, intValue(chosen["TransferSyntax"]) != intValue(before.chosen?["TransferSyntax"]) {
                preferences.set(Int(intValue(chosen["TransferSyntax"])), for: NetworkPreferences.sendTransferSyntax)
            }
            showDestination()
        }
    }
}
