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
import IsiXPluginLoading
import IsiXPreferences
@_spi(IsiXHost) import IsiXPluginKit

/// The application's side of the plugin API version 1: it loads `.isixplugin`
/// bundles that IsiXPluginLoading accepted, keeps their runtimes, puts their
/// commands in the plugin menus, forwards viewer, ROI and database
/// notifications to them as events, and reaches viewers, the database and
/// the network through adapters, so that no class of the application reaches
/// a plugin.
///
/// Everything runs on the main thread, where the plugin manager loads plugins
/// and builds the menus.
@MainActor
@objc(IsiXPluginHost)
// IsiXNetworkBackend is implemented in IsiXNetworkAdapter.swift; it is
// declared here, where the class is, because it requires Sendable.
final class IsiXPluginHost: NSObject, IsiXHostBackend, IsiXNetworkBackend {
    @objc static let shared = IsiXPluginHost()

    let identities = IsiXObjectIdentities()
    let mpr = PluginMPRWindows()
    private(set) var runtimes: [IsiXPluginRuntime] = []
    private var planarCommands: [String: (id: String, symbol: String)] = [:]
    /// The events the plugins already answered, one of each kind (`takesViewerInput`).
    var answeredInputs: [IsiXViewerInput.Kind: AnsweredViewerInput] = [:]
    private var observers: [NSObjectProtocol] = []
    private weak var filtersMenu: NSMenu?
    private weak var roisMenu: NSMenu?
    private weak var othersMenu: NSMenu?
    private weak var databaseMenu: NSMenu?
    private var menusBuilt = false
    private var menuRebuildScheduled = false
    /// The tasks of the plugins that Activity lists, each with the signal
    /// that ends its row: kept from their start until their operation ends,
    /// whoever else let go of them.
    private var listedTasks: [ObjectIdentifier: (task: IsiXTask, ended: DispatchSemaphore)] = [:]
    /// The studies images are arriving for, while a plugin asks to be told when they stop.
    let studyArrivals = StudyArrivalWatch()

    private override init() {
        super.init()
    }

    // MARK: loading

    /// The outcome of loading one bundle, for the plugin manager's record.
    struct Outcome {
        /// `duplicate`: a bundle with nothing wrong, left out because
        /// another one with its identifier is loaded.
        enum State { case loaded, incompatible, duplicate, failed }
        var state: State
        var reason: String
    }

    /// Inspects the bundle, and loads, resolves and activates it only if the
    /// inspection found nothing wrong. The caller has checked protected mode
    /// and the signature, and marks the bundle as loading for crash recovery.
    func loadPlugin(at url: URL) -> Outcome {
        let inspection = PluginInspector().inspect(bundleAt: url)
        guard inspection.isLoadable, let manifest = inspection.manifest else {
            return Outcome(state: .incompatible, reason: inspection.summary)
        }
        if runtimes.contains(where: { $0.info.identifier == manifest.identifier }) {
            return Outcome(state: .duplicate,
                           reason: String(format: NSLocalizedString("Another plugin with the identifier %@ is already loaded. Remove the duplicate and restart IsiX DICOM Viewer.", comment: "The bundle identifier of the plugin"),
                                          manifest.identifier as NSString))
        }
        guard let bundle = Bundle(url: url) else {
            return Outcome(state: .incompatible, reason: NSLocalizedString("The plugin bundle could not be opened. Reinstall a complete compatible copy from its author.", comment: ""))
        }
        var loadError: NSError?
        guard PluginManagerCAPILoadBundle(bundle, &loadError) else {
            // The description alone says only that the bundle could not be
            // loaded; what dyld missed is in the error's debug description.
            if let loadError { NSLog("IsiX plugin %@ did not load: %@", manifest.identifier, loadError.userInfo[NSDebugDescriptionErrorKey] as? String ?? loadError.localizedDescription) }
            let newerKit = NSLocalizedString("The plugin was made with a newer plugin SDK than this application has. Update the application, or obtain a version of the plugin made for this one. (%@)", comment: "What the loader of the system did not find, in its own words")
            return Outcome(state: .failed, reason: loadError.map { LegacyPluginLoadFailure($0).version1Reason(description: $0.localizedDescription, newerKitFormat: newerKit) }
                                                   ?? NSLocalizedString("The bundle loader refused the plugin.", comment: ""))
        }
        let executable = url.appendingPathComponent("Contents/MacOS", isDirectory: true).appendingPathComponent(manifest.executableName)
        let entry: any IsiXPlugin.Type
        do {
            entry = try IsiXPluginRuntime.resolveEntry(named: manifest.principalClass, executableURL: executable)
        } catch {
            return Outcome(state: .incompatible, reason: error.message)
        }
        let info = IsiXPluginInfo(identifier: manifest.identifier, name: manifest.name, version: manifest.version,
                                  bundleURL: url, capabilities: Set(manifest.capabilities.map(IsiXCapability.init(rawValue:))))
        let runtime = IsiXPluginRuntime(info: info, bundle: bundle, entry: entry, host: self)
        // At the same boundary as the commands: an exception that escapes the
        // plugin's activation fails the plugin, which is not loaded.
        switch runtime.activateGuarded() {
        case .ran:
            break
        case .failed(let error):
            NSLog("IsiX plugin %@ refused to activate: %@", manifest.identifier, String(describing: error))
            return Outcome(state: .failed, reason: String(format: NSLocalizedString("The plugin failed to start: %@ Obtain an updated plugin from its author.", comment: "What the plugin reported, a sentence"),
                                                          IsiXUserMessage(for: error) as NSString))
        case .raised(let exception):
            NSLog("IsiX plugin %@ raised %@ while activating; the application caught it", manifest.identifier, exception.description)
            return Outcome(state: .failed, reason: String(format: NSLocalizedString("The plugin stopped with %@ while starting, and was not loaded. Obtain an updated plugin from its author.", comment: "The exception the plugin raised"),
                                                          exception.description as NSString))
        }
        runtimes.append(runtime)
        if let id = bundle.object(forInfoDictionaryKey: "IsiXPlanarToolbarCommand") as? String {
            let symbol = bundle.object(forInfoDictionaryKey: "IsiXPlanarToolbarSymbol") as? String
            planarCommands[manifest.identifier] = (id, symbol ?? "puzzlepiece.extension")
        }
        installObservers()
        NSLog("Registering IsiX plugin %@ %@ (API %ld) from %@", manifest.identifier, manifest.version, manifest.apiVersion, url.path)
        return Outcome(state: .loaded, reason: "")
    }

    /// Deactivates every plugin, once, before the application quits.
    func deactivateAll() {
        for runtime in runtimes { runtime.deactivate() }
        planarCommands.removeAll()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    func runtime(identifier: String) -> IsiXPluginRuntime? {
        runtimes.first { $0.info.identifier == identifier }
    }

    // MARK: menus

    // A bundle may offer one registered viewer command in the planar toolbar.
    // Resolve it again at dispatch so an inactive plugin never receives a click.
    private struct PlanarCommand {
        let runtime: IsiXPluginRuntime
        let command: IsiXCommand
        let symbol: String
        let identifier: String
    }

    private var planarItems: [PlanarCommand] {
        runtimes.compactMap { runtime in
            guard runtime.state == .active, let entry = planarCommands[runtime.info.identifier],
                  let command = runtime.commands.first(where: { $0.id == entry.id && $0.requirement == .viewer })
            else { return nil }
            return PlanarCommand(runtime: runtime, command: command, symbol: entry.symbol,
                                 identifier: "IsiX.Planar." + runtime.info.identifier)
        }
    }

    var planarIdentifiers: [String] { planarItems.map(\.identifier) }

    private final class PlanarItem: NSToolbarItem {
        weak var viewer: ViewerController?
    }

    func planarItem(_ identifier: String, in viewer: ViewerController) -> NSToolbarItem? {
        guard identifier.hasPrefix("IsiX.Planar."),
              let entry = planarItems.first(where: { $0.identifier == identifier }) else { return nil }
        let item = PlanarItem(itemIdentifier: NSToolbarItem.Identifier(identifier))
        item.viewer = viewer
        item.label = entry.command.title
        item.paletteLabel = item.label
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: item.label)
            ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(runPlanarCommand(_:))
        return item
    }

    @objc private func runPlanarCommand(_ item: NSToolbarItem) {
        guard let viewer = (item as? PlanarItem)?.viewer,
              let entry = planarItems.first(where: { $0.identifier == item.itemIdentifier.rawValue })
        else { return }
        viewer.window?.makeKeyAndOrderFront(nil)
        guard ViewerController.frontMostDisplayed2DViewer() === viewer,
              entry.runtime.canRun(commandID: entry.command.id, frontmostViewerOpen: true) else { return }
        run(runtime: entry.runtime, commandID: entry.command.id)
    }

    /// Adds the commands of the active plugins to the menus the plugin
    /// manager builds, and remembers the menus to rebuild them when a plugin
    /// adds or removes a command later.
    /// `report` is nil when the menus are not the application's own, which
    /// have one: its commands go with the others then.
    func addMenuItems(filters: NSMenu?, rois: NSMenu?, others: NSMenu?, database: NSMenu?, report: NSMenu?) {
        filtersMenu = filters
        roisMenu = rois
        othersMenu = others
        databaseMenu = database
        menusBuilt = true
        for runtime in runtimes where runtime.state == .active {
            for command in runtime.commands {
                let item = NSMenuItem(title: command.title, action: #selector(runCommand(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [runtime.info.identifier, command.id] as NSArray
                let menu: NSMenu?
                switch command.placement {
                case .imageFilters: menu = filters
                case .roiTools: menu = rois
                case .database: menu = database
                case .report: menu = report ?? others
                case .other: menu = others
                // A placement of a kit newer than this application.
                @unknown default: menu = others
                }
                menu?.addItem(item)
                // The item gets its keys with the others, when the plugin
                // manager applies the shortcuts of the panel to these menus.
                if let shortcut = command.shortcut { offer(shortcut, to: command, of: runtime) }
            }
        }
    }

    /// Offers a command the shortcut its plugin suggests for it, through the
    /// catalogue of the shortcuts panel and once: keys that are free become
    /// the command's shortcut there, as if the user had typed them, and keys
    /// another command or a shortcut of the user has are refused, as the
    /// panel refuses them. A plugin takes nobody's
    /// keys; the user changes or removes the shortcut in the panel.
    private func offer(_ shortcut: IsiXKeyboardShortcut, to command: IsiXCommand, of runtime: IsiXPluginRuntime) {
        // Without the main menu nobody can say which keys are taken: left
        // for the next time the menus are built.
        guard let mainMenu = NSApp?.mainMenu else { return }
        var flags: UInt = 0
        if shortcut.modifiers.contains(.command) { flags |= MenuShortcut.command }
        if shortcut.modifiers.contains(.shift) { flags |= MenuShortcut.shift }
        if shortcut.modifiers.contains(.option) { flags |= MenuShortcut.option }
        if shortcut.modifiers.contains(.control) { flags |= MenuShortcut.control }
        let preferences = PreferencesSource.process.preferences
        let refusal = MenuShortcutCatalog.offerSuggested(
            keyEquivalent: shortcut.key, modifierFlags: flags,
            toCommand: MenuShortcutCatalog.kitCommandID(plugin: runtime.info.identifier, command: command.id),
            // The menus are built once every plugin has loaded, so the
            // commands of a plugin further on are among the existing ones.
            defaults: preferences, existingCommands: MenuShortcutCatalog.existingCommandIDs(listed: assignableCommands(), in: mainMenu),
            occupiedMenuShortcuts: MenuShortcutCatalog.occupiedShortcuts(in: mainMenu),
            viewerHotKeys: preferences[ViewerPreferences.hotKeys]?.mapValues(\.object) ?? [:])
        if let refusal {
            NSLog("IsiX plugin %@: the shortcut %@ suggested for the command %@ is taken by %@ and was not assigned; the user can give the command another in the shortcuts panel",
                  runtime.info.identifier, MenuShortcutCatalog.displayString(keyEquivalent: shortcut.key, modifierFlags: flags),
                  command.id, refusal["title"] as? String ?? "")
        }
    }

    /// Every command a shortcut can be given to, as the shortcuts panel lists
    /// them: the commands of the 2D viewer, the reconstructions, the titles of
    /// the former plugins, then the commands of the plugins of the current API.
    func assignableCommands() -> [[String: Any]] {
        let formerPlugins = MenuShortcutCatalog.pluginDescriptors(fromPluginDictionary: PluginManager.pluginsDict() as? [AnyHashable: Any])
        return MenuShortcutCatalog.viewerCommands() + MenuShortcutCatalog.assignableCommands(pluginDescriptors: formerPlugins) + shortcutCommands()
    }

    /// The commands of the active plugins, as the shortcuts panel lists them.
    private func shortcutCommands() -> [[String: Any]] {
        runtimes.filter { $0.state == .active }.flatMap { runtime in
            runtime.commands.map {
                MenuShortcutCatalog.kitCommand(plugin: runtime.info.identifier, pluginName: runtime.info.name, command: $0.id,
                                               title: $0.title)
            }
        }
    }

    private func command(of item: NSMenuItem) -> (IsiXPluginRuntime, String)? {
        guard let pair = item.representedObject as? [String], pair.count == 2,
              let runtime = runtime(identifier: pair[0]) else { return nil }
        return (runtime, pair[1])
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let (runtime, id) = command(of: item) else { return false }
        return runtime.canRun(commandID: id, frontmostViewerOpen: frontmostViewer() != nil)
    }

    @objc(runCommand:) func runCommand(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let (runtime, id) = command(of: item) else { return }
        run(runtime: runtime, commandID: id)
    }

    /// Runs a command; a thrown error is shown to the user and logged, and so
    /// is an exception that escaped the plugin, which is also recorded in the
    /// plugin manager's loading details. The plugin stays loaded, as it did
    /// when the former plugin manager caught an exception of a filter.
    @discardableResult
    func run(runtime: IsiXPluginRuntime, commandID: String) -> Error? {
        let error: any Error
        let message: String
        switch perform(runtime: runtime, commandID: commandID) {
        case .ran:
            return nil
        case .failed(let failure):
            error = failure
            message = IsiXUserMessage(for: failure)
        case .raised(let exception):
            error = exception
            message = Self.exceptionMessage(exception, command: runtime.title(ofCommand: commandID))
        }
        HorosAlertPanel.runCritical(title: NSLocalizedString("Plugins", comment: ""),
                                    message: "\(runtime.info.name): \(message)",
                                    defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        return error
    }

    /// Runs a command at the boundary with the plugin's code, logs a failure,
    /// and records an exception in the plugin manager's loading details. What
    /// it changes in the ROIs of a viewer is one step to undo.
    private func perform(runtime: IsiXPluginRuntime, commandID: String) -> IsiXCommandOutcome {
        let outcome = PluginROIUndo.duringCommand { runtime.runGuarded(commandID: commandID) }
        switch outcome {
        case .ran:
            break
        case .failed(let error):
            NSLog("IsiX plugin %@ command %@ failed: %@", runtime.info.identifier, commandID, String(describing: error))
        case .raised(let exception):
            NSLog("IsiX plugin %@ command %@ raised %@; the application caught it", runtime.info.identifier, commandID,
                  exception.description)
            PluginManagerCAPIRecordLoad(runtime.info.bundleURL.path, NSLocalizedString("Command failed", comment: ""),
                                        Self.exceptionMessage(exception, command: runtime.title(ofCommand: commandID)))
        }
        return outcome
    }

    /// What the plugins list says of a command that raised an exception, in
    /// the user's language; the exception is the plugin's own text.
    private static func exceptionMessage(_ exception: IsiXPluginException, command: String) -> String {
        String(format: NSLocalizedString("The command “%1$@” stopped with %2$@. The application caught it and the plugin stays loaded, but what the command left undone is lost. Report this to the plugin's author.", comment: "The title of the command of a plugin, then the exception it raised"),
               command as NSString, exception.description as NSString)
    }

    func commandsDidChange() {
        // Commands registered while the plugins load go in when the menus are
        // first built; a change after that rebuilds them once.
        guard menusBuilt, !menuRebuildScheduled else { return }
        menuRebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.menuRebuildScheduled = false
                PluginManager.setMenus(self.filtersMenu, self.roisMenu, self.othersMenu, self.databaseMenu)
            }
        }
    }

    // MARK: tasks

    /// Lists the task in Activity, on a thread that does none of its work:
    /// the row is that thread, as every row there is one. It shows what the
    /// task last reported (PluginTaskActivity), hands the user's Cancel to
    /// the plugin, and ends when the operation does.
    func taskDidStart(_ task: IsiXTask, of plugin: IsiXPluginInfo) {
        let ended = DispatchSemaphore(value: 0)
        let key = ObjectIdentifier(task)
        listedTasks[key] = (task, ended)
        let progress = task.progress
        let pluginName = plugin.name, taskName = task.name
        let first = PluginTaskActivity(plugin: pluginName, task: taskName, fraction: progress.fractionCompleted,
                                       isIndeterminate: progress.isIndeterminate, message: progress.message)
        let host = self
        ActivityThread.startListed(name: first.title, configure: { thread in
            thread.status = first.status
            thread.progress = CGFloat(first.progress)
        }, {
            let thread = Thread.current
            var shown = first
            var cancelDelivered = false
            // The list redraws its bars twice a second: what the task
            // reports is on its row by the next redraw.
            while ended.wait(timeout: .now() + .milliseconds(125)) == .timedOut {
                let row = PluginTaskActivity(plugin: pluginName, task: taskName, fraction: progress.fractionCompleted,
                                             isIndeterminate: progress.isIndeterminate, message: progress.message)
                if row.status != shown.status { thread.status = row.status }
                if row.progress != shown.progress { thread.progress = CGFloat(row.progress) }
                shown = row
                if PluginTaskActivity.deliversCancel(rowCancelled: thread.isCancelled, alreadyDelivered: cancelDelivered) {
                    cancelDelivered = true
                    onMainActor { host.cancelListedTask(key) }
                }
            }
        })
    }

    /// The user's Cancel in Activity: the operation sees `Task.isCancelled`
    /// and its progress' `isCancelled`, and the row stays until it returns.
    private func cancelListedTask(_ key: ObjectIdentifier) {
        listedTasks[key]?.task.cancel()
    }

    func taskDidFinish(_ task: IsiXTask, of plugin: IsiXPluginInfo) {
        listedTasks.removeValue(forKey: ObjectIdentifier(task))?.ended.signal()
    }

    // MARK: viewers

    private func adapter(for viewer: ViewerController) -> IsiXViewerAdapter {
        IsiXViewerAdapter(viewer: viewer, identities: identities)
    }

    private func displayedViewers() -> [ViewerController] {
        ((ViewerController.getDisplayed2DViewers() as NSArray?) ?? []).compactMap { $0 as? ViewerController }
    }

    func frontmostViewer() -> (any IsiXViewerBackend)? {
        guard let viewer = ViewerController.frontMostDisplayed2DViewer() else { return nil }
        let adapter = adapter(for: viewer)
        return adapter.isOpen ? adapter : nil
    }

    func openViewers() -> [any IsiXViewerBackend] {
        var viewers = displayedViewers()
        if let front = ViewerController.frontMostDisplayed2DViewer(), let index = viewers.firstIndex(of: front) {
            viewers.insert(viewers.remove(at: index), at: 0)
        }
        return viewers.map(adapter(for:)).filter(\.isOpen)
    }

    func viewer(withID id: IsiXViewerID) -> (any IsiXViewerBackend)? {
        displayedViewers().first { identities.knownID(of: $0) == id }.map(adapter(for:)).flatMap { $0.isOpen ? $0 : nil }
    }

    func parentWindow(forViewer id: IsiXViewerID?) -> NSWindow? {
        if let id, let viewer = displayedViewers().first(where: { identities.knownID(of: $0) == id }) {
            return viewer.window
        }
        return BrowserDatabaseSource.process.processGraph.currentBrowser?.window
    }

    // MARK: events

    /// Forwards the application's notifications as events. Installed when the
    /// first plugin activates: without version 1 plugins nothing is observed.
    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ handler: @escaping @MainActor (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { note in
                nonisolated(unsafe) let note = note
                if Thread.isMainThread {
                    MainActor.assumeIsolated { handler(note) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { handler(note) } }
                }
            })
        }
        observe(.OsirixViewerControllerDidLoadImages) { [weak self] note in
            guard let self, let viewer = note.object as? ViewerController else { return }
            self.deliver(.viewerOpened(self.identities.id(of: viewer)))
        }
        // The window closing, not OsirixCloseViewer: a viewer posts that one
        // too when it replaces its series and stays open.
        observe(NSWindow.didBecomeKeyNotification) { [weak self] note in
            self?.mpr.opened((note.object as? NSWindow)?.windowController)
        }
        observe(NSWindow.willCloseNotification) { [weak self] note in
            self?.mpr.closed((note.object as? NSWindow)?.windowController)
            guard let self, let viewer = (note.object as? NSWindow)?.windowController as? ViewerController else { return }
            let id = self.identities.id(of: viewer)
            guard !self.identities.isClosed(id) else { return }
            // From now on every handle of this viewer throws viewerClosed.
            self.identities.markClosed(id)
            self.deliver(.viewerWillClose(id))
        }
        observe(.OsirixDCMUpdateCurrentImage) { [weak self] note in
            guard let self, let view = note.object as? DCMView,
                  let viewer = view.windowController() as? ViewerController, viewer.imageView() === view else { return }
            let id = self.identities.id(of: viewer)
            guard !self.identities.isClosed(id) else { return }
            self.deliver(.sliceChanged(id, IsiXSlicePosition(slice: Int(view.curImage), phase: Int(viewer.curMovieIndex()))))
        }
        observe(.OsirixUpdateVolumeData) { IsiXViewerAdapter.volumeChanged($0) }
        // ROI notifications: the viewer is found by looking the ROI up in the
        // open viewers' lists, never through the ROI's view, which the ROI
        // does not retain and which can be gone.
        func roiEvent(_ name: Notification.Name, _ change: IsiXROIChange, _ roiOf: @escaping @MainActor (Notification) -> ROI?) {
            observe(name) { [weak self] note in
                guard let self, let roi = roiOf(note), let viewer = self.viewer(containing: roi) else { return }
                let viewerID = self.identities.id(of: viewer)
                guard !self.identities.isClosed(viewerID) else { return }
                self.deliver(.roiChanged(viewerID, self.identities.id(of: roi, in: viewerID), change))
            }
        }
        roiEvent(.OsirixAddROI, .added) { ($0.userInfo?["ROI"] as? ROI) }
        // ROIs a plugin added or changed many at a time are announced to the
        // application once, by a notice that names none of them: the plugins
        // are told of each here.
        identities.batchObserver = { [weak self] viewerID, ids, change in
            guard let self, !self.identities.isClosed(viewerID) else { return }
            for id in ids { self.deliver(.roiChanged(viewerID, id, change)) }
        }
        roiEvent(.OsirixROIChange, .modified) { note in
            guard let roi = note.object as? ROI, roi !== ViewerUndoQueue.announcingRestoredROI else { return nil }
            return roi
        }
        observe(ViewerUndoQueue.restoredROIs) { [weak self] note in
            guard let self, let viewer = note.object as? ViewerController,
                  let rois = note.userInfo?["rois"] as? [ROI] else { return }
            let id = self.identities.id(of: viewer)
            guard !self.identities.isClosed(id) else { return }
            let ids = rois.map { self.identities.id(of: $0, in: id) }
            self.identities.batchObserver?(id, ids, .modified)
        }
        roiEvent(.OsirixROISelected, .selected) { $0.object as? ROI }
        // A removal can come from the ROI's -dealloc: only its address is
        // read, and only a ROI a plugin was told about is reported.
        observe(.OsirixRemoveROI) { [weak self] note in
            guard let self, let object = note.object as AnyObject? else { return }
            let address = IsiXObjectIdentities.address(of: object)
            guard let (roiID, viewerID) = self.identities.owner(ofROIAt: address) else { return }
            self.identities.forgetROI(at: address)
            guard !self.identities.isClosed(viewerID) else { return }
            self.deliver(.roiChanged(viewerID, roiID, .removed))
        }
        // The plugins' overlays, drawn as a viewer draws its ROIs.
        observe(.HorosDrawObjectsCanvas) { [weak self] note in
            self?.mpr.draw(note)
            self?.drawOverlays(note)
        }
        // Images added to the database (IsiXNetworkAdapter.swift).
        observe(.OsirixAddToDB) { [weak self] note in self?.deliverImagesAdded(note, complete: false) }
        observe(.OsirixAddToDBComplete) { [weak self] note in self?.deliverImagesAdded(note, complete: true) }
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.deactivateAll() }
        })
    }

    /// The open 2D viewer whose ROI lists hold `roi`.
    private func viewer(containing roi: ROI) -> ViewerController? {
        for viewer in displayedViewers() {
            for phase in 0..<max(Int(viewer.maxMovieIndex()), 1) {
                for case let list as NSArray in (viewer.roiList(phase) as NSArray?) ?? [] where list.indexOfObjectIdentical(to: roi) != NSNotFound {
                    return viewer
                }
            }
        }
        return nil
    }

    private func deliver(_ event: IsiXEvent) {
        for runtime in runtimes { runtime.deliver(event) }
    }

    // MARK: diagnostics

    /// The active plugins, their commands and what they report, one per
    /// line, for the log and for checks run through the debugger.
    @objc func pluginsDescription() -> String {
        runtimes.map { runtime in
            "\(runtime.info.identifier) \(runtime.state) commands \(runtime.commands.map(\.id)) observations \(runtime.observationCount) "
                + "tasks \(runtime.runningTaskCount)\n" + (runtime.instance.map { String(describing: $0) } ?? "")
        }.joined(separator: "\n")
    }

    /// The object of an active plugin, for checks run through the debugger
    /// that call what a plugin offers besides its commands.
    @objc(pluginInstanceWithIdentifier:) func pluginInstance(identifier: String) -> AnyObject? {
        runtime(identifier: identifier)?.instance
    }

    /// Runs a command without the menu or alerts, at the same boundary, for
    /// checks run through the debugger.
    @objc(runCommand:ofPlugin:) func runCommand(_ commandID: String, ofPlugin identifier: String) -> String {
        guard let runtime = runtime(identifier: identifier) else { return "no plugin \(identifier)" }
        switch perform(runtime: runtime, commandID: commandID) {
        case .ran: return "ran \(commandID)"
        case .failed(let error): return "\(commandID) failed: \(IsiXUserMessage(for: error))"
        case .raised(let exception): return "\(commandID) raised \(exception)"
        }
    }
}
