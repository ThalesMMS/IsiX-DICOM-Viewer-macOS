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
@_spi(IsiXHost) import IsiXPluginKit
import IsiXSegmentation
import os

// The Masks panel of a 2D viewer: the mask layers laid over its series, each
// shown or hidden and as opaque as the user wants, the labels of the layer
// chosen with a search, their colours and opacities, the segmentation series
// of the study that refer to the series shown, loaded on request, and the
// layer chosen saved as one. Every change goes through the viewer's layers
// (ViewerMaskLayers), as a plugin's does, so the 2D images and the
// reformatting windows opened from the viewer draw it.
//
// ROI > Masks… and the Masks item of the viewer's toolbar open the panel;
// ROI > Show/Hide Masks hides or shows every layer at once. The menu items are
// made at launch; Show/Hide Masks has no key until the user gives it one in
// the shortcut preferences.

// MARK: - The commands

/// The main menu's and the toolbar's mask commands, on the active 2D viewer
/// or on the viewer whose toolbar holds the item clicked.
@MainActor
@objc(IsiXViewerMasksCommands)
final class ViewerMasksCommands: NSObject, NSMenuItemValidation {
    static let shared = ViewerMasksCommands()
    static let showPanelAction = #selector(ViewerMasksCommands.showMasksPanel(_:))
    static let toggleAction = #selector(ViewerMasksCommands.toggleMasks(_:))

    /// Adds Masks… and Show/Hide Masks to the ROI menu, after ROI Manager,
    /// once, and gives the second the key the user assigned to it.
    static func installMenuItems() {
        var owner: NSMenu?
        if ViewerROIInterchange.findItem(NSApp.mainMenu, showPanelAction, &owner) != nil { return }
        guard let anchor = ViewerROIInterchange.findItem(NSApp.mainMenu, #selector(ViewerController.roiGetManager(_:)), &owner),
              let owner else {
            NSLog("Masks: ROI Manager was not found in the ROI menu; the mask items are not installed")
            return
        }
        let panel = NSMenuItem(title: NSLocalizedString("Masks…", comment: "ROI menu: opens the Masks panel of the 2D viewer"),
                               action: showPanelAction, keyEquivalent: "")
        panel.target = shared
        let toggle = NSMenuItem(title: NSLocalizedString("Show/Hide Masks", comment: "Hides or shows every mask layer of the 2D viewer at once"),
                                action: toggleAction, keyEquivalent: "")
        toggle.target = shared
        let index = owner.index(of: anchor)
        owner.insertItem(panel, at: index + 1)
        owner.insertItem(toggle, at: index + 2)
        MenuShortcutCatalog.applyStoredAssignments(from: PreferencesSource.process.preferences, to: [owner])
    }

    @objc(showMasksPanel:)
    func showMasksPanel(_ sender: Any?) {
        guard let viewer = viewer(for: sender) else {
            NSSound.beep()
            return
        }
        ViewerMasksPanel.show(for: viewer)
    }

    /// Hides every layer of the viewer, each keeping its own visibility and
    /// its labels', or shows them again.
    @objc(toggleMasks:)
    func toggleMasks(_ sender: Any?) {
        guard let viewer = viewer(for: sender), let masks = ViewerMaskLayers.existing(for: viewer),
              masks.setMasksHidden(!masks.masksHidden) else {
            NSSound.beep()
            return
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let viewer = StudyViewers.activeViewer() else { return false }
        if menuItem.action == Self.toggleAction {
            return !(ViewerMaskLayers.existing(for: viewer)?.hostLayers.isEmpty ?? true)
        }
        return true
    }

    /// The viewer whose toolbar holds `sender`, for a toolbar item; the
    /// active 2D viewer otherwise.
    private func viewer(for sender: Any?) -> ViewerController? {
        if let toolbar = (sender as? NSToolbarItem)?.toolbar {
            let viewers = ViewerController.getDisplayed2DViewers()?.compactMap { $0 as? ViewerController } ?? []
            if let owner = viewers.first(where: { $0.window?.toolbar === toolbar }) { return owner }
        }
        return StudyViewers.activeViewer()
    }
}

// MARK: - The panel

/// The Masks panel of one 2D viewer, open while the viewer is; asked again,
/// the open one comes forward.
@MainActor
final class ViewerMasksPanel: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var panels: [ObjectIdentifier: ViewerMasksPanel] = [:]

    /// Shows the panel of `viewer`, made on the first request.
    static func show(for viewer: ViewerController) {
        let key = ObjectIdentifier(viewer)
        let panel = panels[key] ?? ViewerMasksPanel(viewer: viewer)
        panels[key] = panel
        panel.attach()
        panel.showWindow(nil)
    }

    private enum Column {
        static let layer = "layer"
        static let label = "label"
        static let description = "description"
        static let type = "type"
        static let segments = "segments"
        static let date = "date"
    }

    private weak var viewer: ViewerController?
    private let viewerKey: ObjectIdentifier
    private let masks: ViewerMaskLayers

    private var layers: [MaskLayer] = []
    private var selectedLayerID: UUID?
    private var shownLabels: [MaskLabel] = []
    private var segmentationRows: [MaskSegmentationListing.Row] = []
    /// The series the segmentation rows refer to.
    private var listedSeries: String?
    /// Counts the listings asked for: only the last one asked is shown.
    private var listings = 0
    /// While the panel changes the layers itself, what the change tells it
    /// is only taken in: the control the user moves stays as it is.
    private var applying = false
    /// While the tables are filled, their selection is the panel's own.
    private var reloading = false
    private var job: MaskPanelJob?
    private var jobTask: Task<Void, Never>?

    private let globalEye = NSButton()
    private let globalOpacity = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let layersTable = NSTableView()
    private let removeButton = NSButton(title: NSLocalizedString("Remove", comment: ""), target: nil, action: nil)
    private let saveButton = NSButton(title: NSLocalizedString("Save as DICOM SEG…", comment: "Masks panel: saves the layer chosen as a segmentation series of its study"),
                                      target: nil, action: nil)
    private let searchField = NSSearchField()
    private let groupPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let showButton = NSButton(title: NSLocalizedString("Show", comment: ""), target: nil, action: nil)
    private let hideButton = NSButton(title: NSLocalizedString("Hide", comment: ""), target: nil, action: nil)
    private let labelsTable = NSTableView()
    private let segmentationsTable = NSTableView()
    private let loadButton = NSButton(title: NSLocalizedString("Load", comment: "Masks panel: reads the segmentation series chosen as mask layers of the viewer"),
                                      target: nil, action: nil)
    private let spinner = NSProgressIndicator()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private init(viewer: ViewerController) {
        self.viewer = viewer
        viewerKey = ObjectIdentifier(viewer)
        masks = ViewerMaskLayers.of(viewer)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 700),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 400, height: 650)
        super.init(window: panel)
        panel.delegate = self
        buildViews(in: panel)
        Self.place(panel, beside: viewer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("The Masks panel is made in code.")
    }

    /// Listens to the viewer's layers and shows them as they are.
    private func attach() {
        masks.changeHandler = { [weak self] closing in self?.masksChanged(closing: closing) }
        refreshSegmentations()
        reloadAll()
    }

    private func masksChanged(closing: Bool) {
        if closing {
            job?.cancel()
            jobTask?.cancel()
            close()
            return
        }
        if applying {
            layers = masks.hostLayers
            shownLabels = currentLabels()
            return
        }
        reloadAll()
    }

    func windowWillClose(_ notification: Notification) {
        masks.changeHandler = nil
        MaskPresentationStore.saveNow()
        // Let go once the window has closed, unless it was opened again.
        let key = viewerKey
        Task { [weak self] in
            guard let self, Self.panels[key] === self, self.window?.isVisible != true else { return }
            Self.panels[key] = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // A plugin may have saved a segmentation meanwhile.
        if job == nil { refreshSegmentations() }
    }

    // MARK: what is shown

    private var selectedLayer: MaskLayer? {
        guard let id = selectedLayerID else { return nil }
        return layers.first { $0.id == id }
    }

    private var selectedGroup: String? { groupPopUp.selectedItem?.representedObject as? String }

    private func currentLabels() -> [MaskLabel] {
        guard let layer = selectedLayer else { return [] }
        return MaskLabelBrowsing.labels(layer.labels, matching: searchField.stringValue, group: selectedGroup)
    }

    private func reloadAll() {
        layers = masks.hostLayers
        if !layers.contains(where: { $0.id == selectedLayerID }) { selectedLayerID = layers.first?.id }
        reloading = true
        layersTable.reloadData()
        if let index = layers.firstIndex(where: { $0.id == selectedLayerID }) {
            layersTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            layersTable.deselectAll(nil)
        }
        reloading = false
        Self.setEye(globalEye, visible: !masks.masksHidden, toolTip: NSLocalizedString("Show/Hide Masks", comment: ""))
        globalEye.isEnabled = !layers.isEmpty
        globalOpacity.doubleValue = masks.globalOpacity
        globalOpacity.isEnabled = !layers.isEmpty
        reloadGroups()
        reloadLabels()
        if masks.shownSeriesInstanceUID != listedSeries {
            refreshSegmentations()
        } else {
            markLoadedSeries()
        }
        updateTitle()
        updateButtons()
    }

    private func reloadGroups() {
        let chosen = selectedGroup
        let groups = selectedLayer.map { MaskLabelBrowsing.groups(of: $0.labels) } ?? []
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: NSLocalizedString("All", comment: ""), action: nil, keyEquivalent: ""))
        for group in groups {
            let item = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            item.representedObject = group
            menu.addItem(item)
        }
        groupPopUp.menu = menu
        if let chosen, let index = groups.firstIndex(of: chosen) {
            groupPopUp.selectItem(at: index + 1)
        } else {
            groupPopUp.selectItem(at: 0)
        }
        groupPopUp.isEnabled = !groups.isEmpty
    }

    private func reloadLabels() {
        shownLabels = currentLabels()
        labelsTable.reloadData()
        searchField.isEnabled = selectedLayer != nil
        showButton.isEnabled = !shownLabels.isEmpty
        hideButton.isEnabled = !shownLabels.isEmpty
    }

    private func updateTitle() {
        let title = NSLocalizedString("Masks", comment: "The mask layers of a 2D viewer: title of their panel and of the toolbar item that opens it")
        let series = viewer?.window?.title ?? ""
        window?.title = series.isEmpty ? title : "\(title) — \(series)"
    }

    private func updateButtons() {
        let idle = job == nil
        removeButton.isEnabled = idle && selectedLayer != nil
        saveButton.isEnabled = idle && selectedLayer != nil
        let row = segmentationsTable.selectedRow
        loadButton.isEnabled = idle && segmentationRows.indices.contains(row) && !segmentationRows[row].isLoaded
    }

    // MARK: the segmentation series

    /// Lists again the segmentation series of the study that refer to the
    /// series shown: their headers only, read off the main thread.
    private func refreshSegmentations() {
        listings += 1
        let listing = listings
        let series = masks.shownSeriesInstanceUID
        listedSeries = series
        guard let series else {
            showSegmentations([])
            return
        }
        Task { [weak self] in
            let found: [IsiXSegmentationSummary]
            do {
                found = try await IsiXPluginHost.shared.segmentations(forSeries: series)
            } catch {
                NSLog("Masks: the segmentations of series %@ could not be listed: %@", series, String(describing: error))
                found = []
            }
            guard let self, self.listings == listing else { return }
            self.showSegmentations(found.map(Self.row))
        }
    }

    private func showSegmentations(_ rows: [MaskSegmentationListing.Row]) {
        let chosen = segmentationsTable.selectedRow
        let chosenUID = segmentationRows.indices.contains(chosen) ? segmentationRows[chosen].seriesInstanceUID : nil
        segmentationRows = MaskSegmentationListing.rows(rows, loaded: MaskSegmentationListing.loadedSeries(of: masks.hostLayers))
        reloading = true
        segmentationsTable.reloadData()
        if let index = segmentationRows.firstIndex(where: { $0.seriesInstanceUID == chosenUID }) {
            segmentationsTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        reloading = false
        updateButtons()
        fitDescriptions()
    }

    /// Widens the panel, within its screen, so that the description column
    /// shows the longest description listed; the other columns keep their
    /// widths, and the description, the first column, takes what the panel
    /// gains. Never narrows it: the user may have widened it.
    private func fitDescriptions() {
        guard let panel = window,
              let column = segmentationsTable.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.description))
        else { return }
        let font = Self.label("").font ?? .systemFont(ofSize: NSFont.systemFontSize)
        // The cell's margins and the text field's own, as sizeSegmentationColumns counts them.
        let needed = segmentationRows.map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) + 10 }.max() ?? 0
        guard let screen = (panel.screen ?? NSScreen.main)?.visibleFrame, needed > column.width else { return }
        let grow = min(needed - column.width, max(0, screen.width - panel.frame.width))
        guard grow > 0 else { return }
        var frame = panel.frame
        frame.size.width += grow
        frame.origin.x = max(screen.minX, min(frame.origin.x, screen.maxX - frame.width))
        panel.setFrame(frame, display: true, animate: false)
    }

    private func markLoadedSeries() { showSegmentations(segmentationRows) }

    private static func row(_ summary: IsiXSegmentationSummary) -> MaskSegmentationListing.Row {
        let kind: MaskSegmentationListing.Kind
        switch summary.kind {
        case .labelMap: kind = .labelMap
        case .binary: kind = .binary
        case .fractional: kind = .fractional
        // The kit is built for library evolution, so its enums may grow; the
        // application carries its own kit, which names no other kind today.
        @unknown default: kind = .labelMap
        }
        return MaskSegmentationListing.Row(seriesInstanceUID: summary.seriesInstanceUID, description: summary.seriesDescription,
                                           kind: kind, segmentCount: summary.segmentCount, date: summary.date)
    }

    private static func title(of kind: MaskSegmentationListing.Kind) -> String {
        switch kind {
        case .labelMap: return NSLocalizedString("Label map", comment: "A segmentation whose voxels hold the number of their label")
        case .binary: return NSLocalizedString("Binary", comment: "A segmentation with one bit-per-pixel frame for each segment")
        case .fractional: return NSLocalizedString("Fractional", comment: "A segmentation whose frames hold the fraction or probability of a segment")
        }
    }

    // MARK: changes of the layers

    /// Runs a change of the viewer's layers made by the panel; a refusal
    /// beeps and goes to the log.
    @discardableResult
    private func apply(_ change: () throws -> Void) -> Bool {
        applying = true
        defer { applying = false }
        do {
            try change()
            return true
        } catch {
            NSSound.beep()
            NSLog("Masks: %@", String(describing: error))
            return false
        }
    }

    /// Changes `labels` of `layer`; what the user set of a layer read from,
    /// or saved as, a label map series is kept for that series.
    @discardableResult
    private func change(_ layer: MaskLayer, labels: [MaskLabel], remembered: Bool = true) -> Bool {
        guard !labels.isEmpty else { return true }
        guard apply({ _ = try masks.update(layer.id, labels: labels) }) else { return false }
        if remembered, let uid = layer.segmentationSeriesInstanceUID { MaskPresentationStore.remember(labels, of: uid) }
        return true
    }

    @objc private func globalVisibilityClicked(_ sender: NSButton) {
        let hidden = !masks.masksHidden
        guard apply({ if !masks.setMasksHidden(hidden) { throw CancellationError() } }) else { return }
        Self.setEye(sender, visible: !hidden, toolTip: NSLocalizedString("Show/Hide Masks", comment: ""))
    }

    @objc private func globalOpacityChanged(_ sender: NSSlider) {
        let value = sender.doubleValue
        apply { try masks.setGlobalOpacity(value) }
    }

    @objc private func layerVisibilityClicked(_ sender: NSButton) {
        let row = layersTable.row(for: sender)
        guard layers.indices.contains(row) else { return }
        let layer = layers[row]
        guard apply({ _ = try masks.update(layer.id, isVisible: !layer.isVisible) }) else { return }
        Self.setEye(sender, visible: !layer.isVisible)
    }

    @objc private func layerOpacityChanged(_ sender: NSSlider) {
        let row = layersTable.row(for: sender)
        guard layers.indices.contains(row) else { return }
        let id = layers[row].id, value = sender.doubleValue
        apply { _ = try masks.update(id, opacity: value) }
    }

    @objc private func removeClicked(_ sender: Any?) {
        guard job == nil, let layer = selectedLayer else { return }
        do {
            try masks.remove(IsiXMaskLayerID(rawValue: layer.id))
        } catch {
            NSSound.beep()
            NSLog("Masks: %@", String(describing: error))
        }
    }

    @objc private func labelVisibilityClicked(_ sender: NSButton) {
        let row = labelsTable.row(for: sender)
        guard let layer = selectedLayer, shownLabels.indices.contains(row) else { return }
        var label = shownLabels[row]
        label.isVisible.toggle()
        guard change(layer, labels: [label]) else { return }
        Self.setEye(sender, visible: label.isVisible)
    }

    @objc private func labelOpacityChanged(_ sender: NSSlider) {
        let row = labelsTable.row(for: sender)
        guard let layer = selectedLayer, shownLabels.indices.contains(row) else { return }
        var label = shownLabels[row]
        // Fully opaque is the opacity of a label as read.
        label.opacity = sender.doubleValue >= 0.995 ? nil : sender.doubleValue
        change(layer, labels: [label])
    }

    @objc private func labelColorChanged(_ sender: NSColorWell) {
        let row = labelsTable.row(for: sender)
        guard let layer = selectedLayer, shownLabels.indices.contains(row),
              let color = sender.color.usingColorSpace(.sRGB) else { return }
        var label = shownLabels[row]
        label.red = min(max(Double(color.redComponent), 0), 1)
        label.green = min(max(Double(color.greenComponent), 0), 1)
        label.blue = min(max(Double(color.blueComponent), 0), 1)
        change(layer, labels: [label], remembered: false)
    }

    @objc private func searchChanged(_ sender: Any?) { reloadLabels() }

    @objc private func groupChanged(_ sender: Any?) { reloadLabels() }

    /// Shows, or hides, the labels the search and the group list.
    @objc private func showListed(_ sender: Any?) { setListedLabels(visible: true) }

    @objc private func hideListed(_ sender: Any?) { setListedLabels(visible: false) }

    private func setListedLabels(visible: Bool) {
        guard let layer = selectedLayer, change(layer, labels: MaskLabelBrowsing.setting(shownLabels, visible: visible)) else { return }
        labelsTable.reloadData()
    }

    // MARK: loading and saving

    @objc private func loadClicked(_ sender: Any?) {
        let row = segmentationsTable.selectedRow
        guard job == nil, segmentationRows.indices.contains(row), let viewer,
              let series = masks.shownSeriesInstanceUID else { return }
        let chosen = segmentationRows[row]
        guard !chosen.isLoaded else { return }
        let room = MaskLayerStore.maximumLayers - masks.hostLayers.count
        guard room > 0 else {
            inform(NSLocalizedString("The viewer has no room for another mask layer.", comment: "Masks panel: a segmentation is to be loaded while the viewer holds as many layers as it can"),
                   String(format: NSLocalizedString("A viewer shows at most %ld mask layers. Remove one to load this segmentation.", comment: "Masks panel: %ld is the most mask layers a viewer holds"),
                          MaskLayerStore.maximumLayers))
            return
        }
        let phase = Int(viewer.curMovieIndex())
        let uid = chosen.seriesInstanceUID
        run(NSLocalizedString("Loading DICOM SEG…", comment: "Activity: a segmentation series read as mask layers of a 2D viewer"), { [weak self] job in
            let read = try await IsiXPluginHost.shared.readSegmentation(seriesInstanceUID: uid, ontoSeries: series, phase: phase,
                                                                        maximumLayers: room, job: job)
            guard let self else { return }
            var first: UUID?
            for draft in read.drafts {
                let id = try self.masks.add(draft).id.rawValue
                self.masks.markRead(id, from: uid)
                // The labels come back as the user left them.
                if let layer = self.masks.hostLayer(id) {
                    let restored = MaskPresentationStore.restoring(layer.labels, of: uid)
                    if restored != layer.labels { try self.masks.update(id, labels: restored) }
                }
                first = first ?? id
            }
            if let first { self.selectedLayerID = first }
            self.reloadAll()
            if read.incomplete {
                self.inform(NSLocalizedString("Some segments were not loaded.", comment: "Masks panel: a segmentation needed more mask layers than the viewer had room for"),
                            NSLocalizedString("They overlap other segments, and the viewer has no room for the layers they need.", comment: "Masks panel: why segments of a segmentation were left out"))
            }
        }, failed: { [weak self] error in
            if (error as? IsiXPluginError) == .dimensionMismatch {
                self?.inform(NSLocalizedString("This segmentation does not lie on the images of this viewer.", comment: "Masks panel: the frames of a segmentation do not match the images of the series shown"),
                             NSLocalizedString("Its frames do not match the size or the positions of the images the viewer shows.", comment: "Masks panel: why a segmentation could not be loaded"))
            } else {
                self?.inform(NSLocalizedString("The segmentation could not be loaded.", comment: "Masks panel: a segmentation series could not be read as mask layers"),
                             error.localizedDescription)
            }
        })
    }

    @objc private func saveClicked(_ sender: Any?) {
        guard job == nil, let layer = selectedLayer, let window else { return }
        let form = MaskSaveForm(name: layer.name)
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Save “%@” as DICOM SEG", comment: "Masks panel: title of the sheet that saves a mask layer; %@ is the layer's name"),
                                   layer.name)
        alert.informativeText = NSLocalizedString("A label map keeps the number of each label. Binary is for software that does not read label maps.",
                                                  comment: "Masks panel: the two encodings of a saved segmentation")
        alert.addButton(withTitle: NSLocalizedString("Save", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.accessoryView = form.view
        let id = layer.id
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.save(id, encoding: form.encoding, description: form.seriesDescription)
        }
    }

    private func save(_ id: UUID, encoding: IsiXSegmentationOptions.Encoding, description: String) {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = IsiXSegmentationOptions(encoding: encoding, seriesDescription: trimmed.isEmpty ? nil : trimmed)
        run(NSLocalizedString("Saving as DICOM SEG…", comment: "Activity: a mask layer written as a segmentation series of its study"), { [weak self] job in
            guard let self else { return }
            let uid = try await self.masks.save(IsiXMaskLayerID(rawValue: id), as: options, job: job)
            // A label map keeps the label values: loaded again, it shows them as they are now.
            if encoding == .labelMap, let layer = self.masks.hostLayer(id) {
                MaskPresentationStore.remember(layer.labels, of: uid)
            }
            self.refreshSegmentations()
        }, failed: { [weak self] error in
            self?.inform(NSLocalizedString("The mask could not be saved as DICOM SEG.", comment: "Masks panel: a mask layer could not be saved as a segmentation series"),
                         error.localizedDescription)
        })
    }

    /// Runs a load or a save, listed in Activity with its progress and a
    /// Cancel; one at a time.
    private func run(_ name: String, _ work: @escaping @MainActor @Sendable (MaskJobProgress) async throws -> Void,
                     failed: @escaping @MainActor @Sendable (any Error) -> Void) {
        let job = MaskPanelJob()
        self.job = job
        spinner.startAnimation(nil)
        updateButtons()
        job.list(named: name) { [weak self] in self?.jobTask?.cancel() }
        jobTask = Task { [weak self] in
            do {
                try await work(job.progress)
            } catch is CancellationError {
                // The user's Cancel: nothing to tell.
            } catch {
                failed(error)
            }
            job.finish()
            guard let self else { return }
            self.job = nil
            self.jobTask = nil
            self.spinner.stopAnimation(nil)
            self.updateButtons()
        }
    }

    /// A sheet on the panel, or on the viewer while the panel is not shown.
    private func inform(_ message: String, _ information: String) {
        guard let host = window?.isVisible == true ? window : viewer?.window else {
            NSLog("Masks: %@ %@", message, information)
            return
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = information
        alert.beginSheetModal(for: host, completionHandler: nil)
    }

    // MARK: tables

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === layersTable { return layers.count }
        if tableView === labelsTable { return shownLabels.count }
        return segmentationRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === layersTable { return layerCell(row) }
        if tableView === labelsTable { return labelCell(row) }
        return segmentationCell(row, column: tableColumn?.identifier.rawValue ?? Column.description)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading else { return }
        if (notification.object as? NSTableView) === layersTable {
            let row = layersTable.selectedRow
            selectedLayerID = layers.indices.contains(row) ? layers[row].id : nil
            reloadGroups()
            reloadLabels()
        }
        updateButtons()
    }

    private func layerCell(_ row: Int) -> NSView? {
        guard layers.indices.contains(row) else { return nil }
        let layer = layers[row]
        let eye = eyeButton(visible: layer.isVisible, action: #selector(layerVisibilityClicked(_:)))
        let name = Self.label(layer.name)
        name.toolTip = layer.name
        let slider = opacitySlider(layer.opacity, action: #selector(layerOpacityChanged(_:)))
        return Self.cell([eye, name, slider])
    }

    private func labelCell(_ row: Int) -> NSView? {
        guard shownLabels.indices.contains(row) else { return nil }
        let label = shownLabels[row]
        let eye = eyeButton(visible: label.isVisible, action: #selector(labelVisibilityClicked(_:)))
        let well = NSColorWell(style: .minimal)
        well.color = NSColor(srgbRed: label.red, green: label.green, blue: label.blue, alpha: 1)
        well.target = self
        well.action = #selector(labelColorChanged(_:))
        well.toolTip = NSLocalizedString("Color", comment: "")
        NSLayoutConstraint.activate([well.widthAnchor.constraint(equalToConstant: 30), well.heightAnchor.constraint(equalToConstant: 16)])
        let name = Self.label("\(label.value)  \(label.name)")
        name.toolTip = label.group.map { "\(label.name) — \($0)" } ?? label.name
        let slider = opacitySlider(label.opacity ?? 1, action: #selector(labelOpacityChanged(_:)))
        return Self.cell([eye, well, name, slider])
    }

    private func segmentationCell(_ row: Int, column: String) -> NSView? {
        guard segmentationRows.indices.contains(row) else { return nil }
        let entry = segmentationRows[row]
        let text: String
        switch column {
        case Column.type: text = Self.title(of: entry.kind)
        case Column.segments: text = entry.segmentCount.formatted()
        case Column.date: text = entry.date.map { Self.dateFormatter.string(from: $0) } ?? ""
        default: text = entry.title
        }
        let field = Self.label(text)
        field.translatesAutoresizingMaskIntoConstraints = false
        // A series loaded already is shown dimmed: it cannot be loaded again.
        field.textColor = entry.isLoaded ? .secondaryLabelColor : .labelColor
        if column == Column.description { field.toolTip = entry.title }
        let cell = NSTableCellView()
        cell.textField = field
        cell.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: the views

    private func buildViews(in panel: NSPanel) {
        globalEye.isBordered = false
        globalEye.imagePosition = .imageOnly
        globalEye.target = self
        globalEye.action = #selector(globalVisibilityClicked(_:))
        globalEye.widthAnchor.constraint(equalToConstant: 22).isActive = true
        globalOpacity.isContinuous = true
        globalOpacity.target = self
        globalOpacity.action = #selector(globalOpacityChanged(_:))
        globalOpacity.toolTip = NSLocalizedString("Opacity", comment: "")
        globalOpacity.setContentHuggingPriority(.init(1), for: .horizontal)
        let globalRow = Self.row([globalEye, Self.label(NSLocalizedString("Opacity:", comment: "")), globalOpacity])

        Self.setUp(layersTable, columns: [(Column.layer, nil, 380)], source: self)
        layersTable.rowHeight = 24
        let layersScroll = Self.scroll(layersTable)
        layersScroll.heightAnchor.constraint(equalToConstant: 4 * 26 + 4).isActive = true
        removeButton.target = self
        removeButton.action = #selector(removeClicked(_:))
        saveButton.target = self
        saveButton.action = #selector(saveClicked(_:))
        let layerButtons = Self.row([removeButton, Self.spacer(), saveButton])

        searchField.placeholderString = NSLocalizedString("Search", comment: "")
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.setContentHuggingPriority(.init(1), for: .horizontal)
        groupPopUp.target = self
        groupPopUp.action = #selector(groupChanged(_:))
        groupPopUp.toolTip = NSLocalizedString("Group", comment: "")
        // A long group name is cut in the button, not in the search field.
        groupPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        groupPopUp.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        showButton.target = self
        showButton.action = #selector(showListed(_:))
        hideButton.target = self
        hideButton.action = #selector(hideListed(_:))
        let filterRow = Self.row([searchField, groupPopUp])
        let listedRow = Self.row([showButton, hideButton, Self.spacer()])
        Self.setUp(labelsTable, columns: [(Column.label, nil, 380)], source: self)
        labelsTable.rowHeight = 24
        let labelsScroll = Self.scroll(labelsTable)
        labelsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        labelsScroll.setContentHuggingPriority(.init(1), for: .vertical)

        Self.setUp(segmentationsTable, columns: [
            (Column.description, NSLocalizedString("Series Description", comment: ""), 160),
            (Column.type, NSLocalizedString("Type", comment: "Masks panel: column of the kind of each segmentation series"), 80),
            (Column.segments, NSLocalizedString("Segments", comment: "Masks panel: column of how many segments each segmentation series holds"), 70),
            (Column.date, NSLocalizedString("Date", comment: "Masks panel: column of the date of each segmentation series"), 110),
        ], source: self)
        segmentationsTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        // The panel is never narrower than the list it shows.
        let listWidth = NSScrollView.frameSize(
            forContentSize: NSSize(width: sizeSegmentationColumns(), height: 120), horizontalScrollerClass: nil,
            verticalScrollerClass: NSScroller.self, borderType: .bezelBorder, controlSize: .regular,
            scrollerStyle: NSScroller.preferredScrollerStyle).width
        let minimumWidth = max(panel.contentMinSize.width, ceil(listWidth) + 24)
        panel.contentMinSize.width = minimumWidth
        if panel.contentLayoutRect.width < minimumWidth {
            panel.setContentSize(NSSize(width: minimumWidth, height: panel.contentLayoutRect.height))
        }
        segmentationsTable.target = self
        segmentationsTable.doubleAction = #selector(loadClicked(_:))
        let segmentationsScroll = Self.scroll(segmentationsTable)
        segmentationsScroll.heightAnchor.constraint(equalToConstant: 120).isActive = true
        loadButton.target = self
        loadButton.action = #selector(loadClicked(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let loadRow = Self.row([spinner, Self.spacer(), loadButton])

        let content = NSStackView(views: [
            globalRow,
            Self.header(NSLocalizedString("Layers", comment: "Masks panel: the mask layers laid over the series")),
            layersScroll, layerButtons,
            Self.header(NSLocalizedString("Labels", comment: "Masks panel: the labels of the layer chosen")),
            filterRow, listedRow, labelsScroll,
            Self.header(NSLocalizedString("Segmentations of this series", comment: "Masks panel: the segmentation series of the study that refer to the series shown")),
            segmentationsScroll, loadRow,
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        for view in content.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -24).isActive = true
        }
        panel.contentView = content
    }

    private static func place(_ panel: NSWindow, beside viewer: ViewerController) {
        guard let frame = viewer.window?.frame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        panel.setFrameTopLeftPoint(NSPoint(x: max(frame.minX, frame.maxX - size.width - 16), y: frame.maxY - 60))
    }

    /// Each column of the segmentation list as wide as its title and as the
    /// longest text it shows in the user's language (a kind, a date, a count
    /// of segments); the description, which takes what the others leave,
    /// never narrower than its title. Returns the width the columns need.
    private func sizeSegmentationColumns() -> CGFloat {
        let font = Self.label("").font ?? .systemFont(ofSize: NSFont.systemFontSize)
        // The cell's margins and the text field's own.
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 10 }
        // A date with wide digits, as the formatter writes it.
        let wideDate = DateComponents(calendar: .current, year: 2028, month: 12, day: 28, hour: 22, minute: 58).date ?? Date()
        let contents: [String: [String]] = [
            Column.type: [MaskSegmentationListing.Kind.labelMap, .binary, .fractional].map(Self.title(of:)),
            Column.segments: [9999.formatted()],
            Column.date: [Self.dateFormatter.string(from: wideDate)],
        ]
        var total: CGFloat = 0
        for column in segmentationsTable.tableColumns {
            let title = ceil(column.headerCell.cellSize.width) + 6
            let widest = max(title, (contents[column.identifier.rawValue] ?? []).map(width).max() ?? 0)
            column.minWidth = widest
            column.width = column.identifier.rawValue == Column.description ? max(widest, 120) : widest
            total += column.width + segmentationsTable.intercellSpacing.width
        }
        return total
    }

    private static func setUp(_ table: NSTableView, columns: [(id: String, title: String?, width: CGFloat)],
                              source: NSTableViewDataSource & NSTableViewDelegate) {
        for column in columns {
            let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            made.title = column.title ?? ""
            made.width = column.width
            made.minWidth = 40
            made.resizingMask = [.autoresizingMask, .userResizingMask]
            table.addTableColumn(made)
        }
        if !columns.contains(where: { $0.title != nil }) { table.headerView = nil }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsEmptySelection = true
        table.dataSource = source
        table.delegate = source
    }

    private static func scroll(_ table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    private static func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private static func spacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        return spacer
    }

    private static func header(_ title: String) -> NSTextField {
        let header = NSTextField(labelWithString: title)
        header.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        return header
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A row of a table: its controls side by side, the text between them
    /// taking what the others leave.
    private static func cell(_ views: [NSView]) -> NSView {
        let row = row(views)
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func eyeButton(visible: Bool, action: Selector) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = action
        button.widthAnchor.constraint(equalToConstant: 20).isActive = true
        Self.setEye(button, visible: visible)
        return button
    }

    private func opacitySlider(_ value: Double, action: Selector) -> NSSlider {
        let slider = NSSlider(value: value, minValue: 0, maxValue: 1, target: self, action: action)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.toolTip = NSLocalizedString("Opacity", comment: "")
        slider.widthAnchor.constraint(equalToConstant: 80).isActive = true
        return slider
    }

    /// An eye open while shown, struck through while hidden; its tip says
    /// what a click does, unless `toolTip` says it.
    private static func setEye(_ button: NSButton, visible: Bool, toolTip: String? = nil) {
        let action = visible ? NSLocalizedString("Hide", comment: "") : NSLocalizedString("Show", comment: "")
        button.image = NSImage(systemSymbolName: visible ? "eye" : "eye.slash", accessibilityDescription: action)
        button.toolTip = toolTip ?? action
    }
}

// MARK: - The sheet of Save as DICOM SEG

/// What the sheet asks before a layer is saved: the encoding, a label map
/// unless the user chooses BINARY, and the series description, the layer's
/// name to begin with.
@MainActor
private final class MaskSaveForm: NSObject {
    let view: NSView
    private let labelMap = NSButton(radioButtonWithTitle: NSLocalizedString("Label map", comment: ""), target: nil, action: nil)
    private let binary = NSButton(radioButtonWithTitle: NSLocalizedString("Binary", comment: ""), target: nil, action: nil)
    private let field: NSTextField

    var encoding: IsiXSegmentationOptions.Encoding { binary.state == .on ? .binary : .labelMap }
    var seriesDescription: String { field.stringValue }

    init(name: String) {
        field = NSTextField(string: name)
        let radios = NSStackView(views: [labelMap, binary])
        radios.orientation = .horizontal
        radios.spacing = 16
        let caption = NSTextField(labelWithString: NSLocalizedString("Series Description", comment: ""))
        let stack = NSStackView(views: [radios, caption, field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        view = stack
        super.init()
        // Radios with one action and one superview choose one another.
        for radio in [labelMap, binary] {
            radio.target = self
            radio.action = #selector(encodingChosen(_:))
        }
        labelMap.state = .on
        stack.setFrameSize(stack.fittingSize)
    }

    @objc private func encodingChosen(_ sender: NSButton) {}
}

// MARK: - A job of the panel

/// A load or a save of the panel, listed in Activity while it runs: its row
/// shows how far the job has come, and its Cancel stops it.
private final class MaskPanelJob: Sendable {
    private struct State {
        var fraction = 0.0
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let ended = DispatchSemaphore(value: 0)

    /// What the job's work reports to, and asks whether to stop.
    var progress: MaskJobProgress {
        let state = self.state
        return MaskJobProgress(isCancelled: { state.withLock { $0.cancelled } },
                               report: { value in state.withLock { $0.fraction = min(max(value, 0), 1) } })
    }

    /// Lists the job in Activity as `name` until `finish`; the row's Cancel
    /// stops the work and calls `onCancel`.
    func list(named name: String, onCancel: @escaping @MainActor @Sendable () -> Void) {
        let state = self.state, ended = self.ended
        ActivityThread.startListed(name: name) {
            let thread = Thread.current
            var shown = -1.0
            var cancelDelivered = false
            // The list redraws its bars twice a second.
            while ended.wait(timeout: .now() + .milliseconds(125)) == .timedOut {
                let fraction = state.withLock { $0.fraction }
                if fraction != shown {
                    thread.progress = CGFloat(fraction)
                    shown = fraction
                }
                if thread.isCancelled, !cancelDelivered {
                    cancelDelivered = true
                    state.withLock { $0.cancelled = true }
                    onMainActor(onCancel)
                }
            }
        }
    }

    func cancel() { state.withLock { $0.cancelled = true } }

    func finish() { ended.signal() }
}

// MARK: - What the user set of the labels

/// What the user set of the labels of segmentation series
/// (MaskLabelPresentationMemory), kept in the preferences between launches.
@MainActor
enum MaskPresentationStore {
    private static let preferenceKey = "IsiXMaskLabelPresentation"
    private static var memory = MaskLabelPresentationMemory(
        propertyList: PreferencesSource.process.preferences.dictionary(forKey: preferenceKey))
    private static var changes = 0
    private static var saved = 0

    static func restoring(_ labels: [MaskLabel], of seriesInstanceUID: String) -> [MaskLabel] {
        memory.restoring(labels, of: seriesInstanceUID)
    }

    /// Keeps what `labels` of the series are left as. A slider dragged
    /// changes them many times a second: they are written once it rests.
    static func remember(_ labels: [MaskLabel], of seriesInstanceUID: String) {
        memory.remember(labels, of: seriesInstanceUID)
        changes += 1
        let change = changes
        Task {
            try? await Task.sleep(for: .seconds(1))
            if change == changes { saveNow() }
        }
    }

    static func saveNow() {
        guard saved != changes else { return }
        saved = changes
        PreferencesSource.process.preferences.set(memory.propertyList, forKey: preferenceKey)
    }
}
