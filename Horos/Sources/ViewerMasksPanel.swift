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
import IsiXDICOMFile
@_spi(IsiXHost) import IsiXPluginKit
import IsiXSegmentation
import IsiXImaging
import IsiXVolumeRendering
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
final class ViewerMasksPanel: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private static var panels: [ObjectIdentifier: ViewerMasksPanel] = [:]

    /// Shows the panel of `viewer`, made on the first request.
    static func show(for viewer: ViewerController, volume: VRView? = nil, layerID: UUID? = nil, label: Int? = nil) {
        let key = ObjectIdentifier(viewer)
        // The panel of a closed viewer may still be saving a layer.
        let panel = panels[key].flatMap { $0.viewer === viewer ? $0 : nil } ?? ViewerMasksPanel(viewer: viewer)
        panels[key] = panel
        panel.closed = false
        panel.volume = volume
        if let layerID {
            panel.selectedLayerID = layerID
            panel.searchField.stringValue = ""
            panel.groupPopUp.selectItem(at: 0)
        }
        panel.attach()
        panel.showWindow(nil)
        if let label, let row = panel.shownLabels.firstIndex(where: { $0.value == label }) {
            panel.labelsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            panel.labelsTable.scrollRowToVisible(row)
        }
    }

    private enum Column {
        static let layer = "layer"
        static let label = "label"
        static let description = "description"
        static let type = "type"
        static let segments = "segments"
        static let date = "date"
    }

    private(set) weak var viewer: ViewerController?
    private let viewerKey: ObjectIdentifier
    private let masks: ViewerMaskLayers

    private var layers: [MaskLayer] = []
    private var selectedLayerID: UUID?
    private var shownLabels: [MaskLabel] = []
    private var segmentationRows: [MaskSegmentationListing.Row] = []
    /// The series the segmentation rows refer to.
    private var listedSeries: String?
    private weak var listedOwner: DicomSeries?
    /// Counts the listings asked for: only the last one asked is shown.
    private var listings = 0
    /// The listing that waits for the 4D player to stay on a phase.
    private var phaseListing: Task<Void, Never>?
    /// While the panel changes the layers itself, what the change tells it
    /// is only taken in: the control the user moves stays as it is.
    private var applying = false
    /// While the tables are filled, their selection is the panel's own.
    private var reloading = false
    /// The panel was closed and not opened again. It is kept until its job ends.
    private var closed = false
    private var job: MaskPanelJob?
    private var jobTask: Task<Void, Never>?
    private var navigation: MaskLabelNavigation?
    private var lookup: Task<Void, Never>?
    private var ventricularProfile: VentricularProfile?
    private var ventricularVolumes: VentricularProfile.Measurements?
    private var ventricularTask: Task<Void, Never>?
    private let ventricularSummary = NSTextField(wrappingLabelWithString: "")
    private weak var marker: MaskLocationMarker?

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
    private let labelsTable = MaskLabelTable()
    private weak var volume: VRView?
    private let volumeControls = NSStackView()
    /// Which visible layers the 3D window does not draw.
    private let volumeNotice = NSTextField(wrappingLabelWithString: "")
    private let isolate = NSButton(title: NSLocalizedString("Isolate", comment: "Show just the selected structure or group"), target: nil, action: nil)
    private let restore = NSButton(title: NSLocalizedString("Restore", comment: ""), target: nil, action: nil)
    private let brightness = NSSlider(value: 0, minValue: -1, maxValue: 1, target: nil, action: nil)
    private let contrast = NSSlider(value: 1, minValue: 0, maxValue: 2, target: nil, action: nil)
    private let hue = NSSlider(value: 0, minValue: -180, maxValue: 180, target: nil, action: nil)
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
        masks.phaseHandler = { [weak self] in self?.phaseShown() }
        refreshSegmentations()
        reloadAll()
    }

    private func masksChanged(closing: Bool) {
        cancelLocation()
        if closing {
            close()
            return
        }
        if applying {
            layers = masks.hostLayers
            shownLabels = currentLabels()
            updateVolumeNotice()
            return
        }
        reloadAll()
    }

    /// The viewer shows another phase, which may be another series: the title
    /// and the segmentation series listed are those of the phase shown. The
    /// layers stay, and so do the labels and the one being located, which may
    /// be what changed the phase.
    ///
    /// The 4D player changes the phase many times a second, and each listing
    /// reads the database on the main thread and the headers off it: it lists
    /// a phase that stays a moment, and shows no series of another meanwhile.
    private func phaseShown() {
        updateTitle()
        phaseListing?.cancel()
        phaseListing = nil
        guard let viewer, viewer.currentImage()?.series !== listedOwner else { return }
        guard viewer.isPlaying4D() else { return refreshSegmentations() }
        (listedSeries, listedOwner) = (nil, nil)
        if !segmentationRows.isEmpty { showSegmentations([]) }
        phaseListing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.refreshSegmentations()
        }
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        cancelLocation()
        phaseListing?.cancel()
        masks.phaseHandler = nil
        ventricularTask?.cancel()
        ventricularProfile = nil
        ventricularVolumes = nil
        ventricularSummary.isHidden = true
        masks.changeHandler = nil
        MaskPresentationStore.saveNow()
        // Once the window has closed.
        Task { [weak self] in self?.letGo() }
    }

    /// Lets the panel go, unless it was opened again or its job goes on: opened
    /// meanwhile, it shows that job and starts no other.
    private func letGo() {
        guard closed, job == nil, Self.panels[viewerKey] === self else { return }
        Self.panels[viewerKey] = nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // A plugin may have saved a segmentation meanwhile.
        if job == nil { refreshSegmentations() }
    }

    // MARK: what is shown

    var selectedLayer: MaskLayer? {
        guard let id = selectedLayerID else { return nil }
        return layers.first { $0.id == id }
    }

    private var selectedGroup: String? { groupPopUp.selectedItem?.representedObject as? String }

    private func currentLabels() -> [MaskLabel] {
        guard let layer = selectedLayer else { return [] }
        if let profile = ventricularProfile, let group = selectedGroup {
            let labels = layer.labels.filter { profile.side(of: $0.value).map(Self.sideName) == group }
            return MaskLabelBrowsing.labels(labels, matching: searchField.stringValue)
        }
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
        if masks.shownSeriesInstanceUID != listedSeries || viewer?.currentImage()?.series !== listedOwner {
            refreshSegmentations()
        } else {
            markLoadedSeries()
        }
        updateTitle()
        updateButtons()
    }

    private func reloadGroups() {
        let chosen = selectedGroup
        updateVentricularProfile()
        let groups = ventricularProfile?.sides.map(Self.sideName)
            ?? selectedLayer.map { MaskLabelBrowsing.groups(of: $0.labels) } ?? []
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
        cancelLocation()
        shownLabels = currentLabels()
        labelsTable.deselectAll(nil)
        labelsTable.reloadData()
        searchField.isEnabled = selectedLayer != nil
        showButton.isEnabled = !shownLabels.isEmpty
        hideButton.isEnabled = !shownLabels.isEmpty
        updateVolumeControls()
    }

    private var selectedStructure: MaskLabel? {
        let row = labelsTable.selectedRow
        return shownLabels.indices.contains(row) ? shownLabels[row] : nil
    }

    private func updateVolumeNotice() {
        let leftOut = volume?.window?.isVisible == true ? volume?.structuresLeftOut ?? [] : []
        volumeNotice.isHidden = leftOut.isEmpty
        guard !leftOut.isEmpty else { return }
        volumeNotice.stringValue = String(format: NSLocalizedString("Not shown in Volume Rendering, whose volume does not match: %@", comment: "Masks panel: the names of the visible layers that the 3D window cannot place in its volume"),
                                          leftOut.map(\.name).formatted(.list(type: .and)))
    }

    private func updateVolumeControls() {
        updateVolumeNotice()
        let active = volume?.window?.isVisible == true && volume?.horosCanDrawFrame == true
        volumeControls.isHidden = !active
        isolate.isHidden = !active
        restore.isHidden = !active
        guard active, let volume else { return }
        let selected = selectedStructure
        let layer = selectedLayer
        let available = layer?.key.phase == Int(volume.controller()?.curMovieIndex() ?? -1)
        isolate.isEnabled = available && !shownLabels.isEmpty
        restore.isEnabled = available
        let style = layer.flatMap { layer in selected.map { volume.structures.style(layer: layer.id, label: $0.value) } }
            ?? VolumeStructureStyle()
        for slider in [brightness, contrast, hue] { slider.isEnabled = available && selected != nil }
        brightness.doubleValue = style.brightness
        contrast.doubleValue = style.contrast
        hue.doubleValue = style.hue
    }

    @objc private func volumeStyleChanged(_ sender: NSSlider) {
        guard let volume, volume.horosCanDrawFrame, let layer = selectedLayer, let label = selectedStructure,
              volume.controller()?.viewer() === viewer, layer.key.phase == Int(volume.controller()?.curMovieIndex() ?? -1),
              masks.hostLayer(layer.id)?.voxelKey == layer.voxelKey else { return }
        let style = VolumeStructureStyle(brightness: brightness.doubleValue, contrast: contrast.doubleValue, hue: hue.doubleValue)
        volume.structures.setStyle(style, layer: layer.id, label: label.value)
        volume.cinematic?.invalidate()
        volume.needsDisplay = true
    }

    @objc private func volumeVisibilityChanged(_ sender: NSButton) {
        guard let volume, volume.horosCanDrawFrame, let layer = selectedLayer, volume.controller()?.viewer() === viewer,
              layer.key.phase == Int(volume.controller()?.curMovieIndex() ?? -1), masks.hostLayer(layer.id)?.voxelKey == layer.voxelKey else { return }
        let chosen = selectedStructure.map { [$0] } ?? shownLabels
        let filter = sender === isolate ? Set(chosen.map(\.value)) : nil
        if apply({ try masks.isolateInVolume(layer: layer.id, labels: filter) }) {
            labelsTable.reloadData()
            layersTable.reloadData()
            Self.setEye(globalEye, visible: !masks.masksHidden, toolTip: NSLocalizedString("Show/Hide Masks", comment: ""))
            updateVolumeControls()
        }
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
        let owner = viewer?.currentImage()?.series
        if series != listedSeries || owner !== listedOwner {
            listedSeries = series
            listedOwner = owner
            showSegmentations([])
        }
        guard let series, let owner else { return }
        Task { [weak self] in
            let found: [IsiXSegmentationSummary]
            do {
                found = try await IsiXPluginHost.shared.segmentations(forSeries: series)
            } catch {
                NSLog("Masks: the segmentations of series %@ could not be listed: %@", series, String(describing: error))
                found = []
            }
            guard let self, self.listings == listing, self.masks.shownSeriesInstanceUID == series,
                  self.viewer?.currentImage()?.series === owner else { return }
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

    private func cancelLocation() {
        lookup?.cancel()
        lookup = nil
        marker?.removeFromSuperview()
    }

    @objc private func locateLabel(_ sender: Any?) {
        let row = labelsTable.clickedRow
        locateLabel(at: row)
    }

    private func locateLabel(at row: Int) {
        cancelLocation()
        guard shownLabels.indices.contains(row), let layer = selectedLayer,
              let viewer, !viewer.windowWillClose() else { NSSound.beep(); return }
        let label = shownLabels[row].value
        let phase = Int(viewer.curMovieIndex())
        let cached = navigation
        let worker = Task.detached(priority: .userInitiated) { () throws -> (MaskLabelNavigation, MaskLabelNavigation.Target?) in
            let index: MaskLabelNavigation
            if let cached, cached.matches(layer) { index = cached }
            else { index = try MaskLabelNavigation(layer: layer) }
            return (index, try index.target(label: label, layer: layer))
        }
        lookup = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self, let (index, target) = result,
                  let selectedLayer, index.matches(selectedLayer),
                  let viewer = self.viewer, Int(viewer.curMovieIndex()) == phase,
                  !viewer.windowWillClose(), self.shownLabels.contains(where: { $0.value == label }) else { return }
            self.navigation = index
            guard let target else { NSSound.beep(); return }
            if phase != layer.key.phase {
                guard (0..<Int(viewer.maxMovieIndex())).contains(layer.key.phase) else { NSSound.beep(); return }
                viewer.setMovieIndex(Int16(layer.key.phase))
            }
            if !self.locate(layer: layer, column: target.column, row: target.row, slice: target.slice) {
                NSSound.beep()
            }
        }
    }

    /// Work in native coordinates, independently of the viewer's scroll direction.
    /// The pulse is an overlay, so hidden labels stay hidden, even during the jump.
    @discardableResult
    func locate(layer: MaskLayer, column: Int, row: Int, slice: Int) -> Bool {
        guard let viewer, !viewer.windowWillClose(), let image = viewer.imageView(),
              let current = masks.hostLayer(layer.id), current.voxelRevision == layer.voxelRevision,
              current.key == layer.key, let laid = masks.navigationImages(layer: layer), laid.images.indices.contains(slice),
              case let pix = laid.images[slice], case let index = laid.indices[slice],
              (0..<pix.pwidth).contains(column), (0..<pix.pheight).contains(row) else { return false }
        let wl = image.curWL, ww = image.curWW
        ViewerSlices(viewer: viewer).show(index: image.flippedData ? laid.images.count - 1 - index : index, movingOthers: true, displays: false)
        guard let view = viewer.imageView(), view.curImage == index, view.curDCM === pix else { return false }
        if view.curWL != wl || view.curWW != ww { view.setWLWW(wl, ww) }
        let origin = ViewTransform.openingOrigin(content: CGRect(x: column, y: row, width: 1, height: 1),
                                                 width: pix.pwidth, height: pix.pheight,
                                                 scale: view.scaleValue, pixelRatio: pix.pixelRatio)
        view.setOriginX(origin.x, y: origin.y)
        ViewerFusedPair.frame(with: viewer, fresh: false, leads: true)
        if let target = layer.patientPosition(column: column, row: row, slice: slice) {
            for window in NSApp.windows where window.isVisible {
                if let mpr = window.windowController as? MPRController,
                   mpr.viewer() === viewer, Int(mpr.curMovieIndex) == layer.key.phase {
                    mpr.followMaskLocation(target)
                } else if let ortho = window.windowController as? OrthogonalMPRViewer,
                          ortho.viewer() === viewer, Int(ortho.curMovieIndex()) == layer.key.phase,
                          let controller = ortho.controller, controller.originalView()?.curDCM != nil,
                          controller.xReslicedView()?.curDCM != nil {
                    controller.move(toAbsolutePosition: [target.x, target.y, target.z].map { NSNumber(value: $0) })
                }
            }
        }
        marker?.removeFromSuperview()
        let pulse = MaskLocationMarker(frame: NSRect(x: view.bounds.midX - 18, y: view.bounds.midY - 18, width: 36, height: 36))
        view.addSubview(pulse)
        marker = pulse
        Task { [weak pulse, weak view, weak pix] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(75))
                guard let pulse, pulse.superview != nil else { return }
                if view?.curDCM !== pix || view?.origin != NSPoint(x: CGFloat(origin.x), y: CGFloat(origin.y)) { break }
            }
            pulse?.removeFromSuperview()
        }
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === layersTable.menu else { return }
        menu.removeAllItems()
        let row = layersTable.clickedRow
        if layers.indices.contains(row) {
            layersTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        guard let layer = selectedLayer, let viewer else { return }
        addPulmonaryActions(to: menu, layer: layer, viewer: viewer)
        addHepaticAndSpineActions(to: menu, layer: layer, viewer: viewer)
        addSpineLevels(to: menu, layer: layer)
        addRegionActions(to: menu, layer: layer)
        addAortaAction(to: menu, layer: layer)
    }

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
              let series = masks.shownSeriesInstanceUID, series == listedSeries,
              let owner = viewer.currentImage()?.series, owner === listedOwner else { return }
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
        guard let stack = viewer.pixList(phase) as? [DCMPix], !stack.isEmpty else { return }
        let uid = chosen.seriesInstanceUID
        run(.load, named: NSLocalizedString("Loading DICOM SEG…", comment: "Activity: a segmentation series read as mask layers of a 2D viewer"), { [self, weak viewer] job in
            // A 2D viewer can be reused without closing its window. Reject
            // stale work even if the new volume has exactly the same shape.
            // The panel may be closed meanwhile, to see the images: the layers
            // are laid over them all the same.
            @MainActor func checkedTarget() throws -> ViewerController {
                guard let viewer, !viewer.windowWillClose() else { throw CancellationError() }
                guard masks.shownSeriesInstanceUID == series, viewer.currentImage()?.series === owner,
                      Int(viewer.curMovieIndex()) == phase, let shown = viewer.pixList(phase) as? [DCMPix],
                      stack.elementsEqual(shown, by: { $0 === $1 }) else { throw MaskTargetChanged() }
                return viewer
            }
            let destination = try checkedTarget()
            let read = try await IsiXPluginHost.shared.readSegmentation(seriesInstanceUID: uid, ontoSeries: series, phase: phase,
                                                                        maximumLayers: room, job: job, viewer: destination)
            try ViewerMaskLayers.checkCancellation(job: job)
            _ = try checkedTarget()
            var first: UUID?
            for (draft,metadata) in zip(read.drafts,read.metadata) {
                let id = try masks.add(draft).id.rawValue
                masks.markRead(id, from: uid, complete: !read.incomplete && read.drafts.count == 1, metadata: metadata)
                // The labels come back as the user left them.
                if let layer = masks.hostLayer(id) {
                    let restored = MaskPresentationStore.restoring(layer.labels, of: uid)
                    if restored != layer.labels { try masks.update(id, labels: restored) }
                }
                first = first ?? id
            }
            if let first { selectedLayerID = first }
            if !closed { reloadAll() }
            var notices: [String] = []
            if read.incomplete {
                notices += [NSLocalizedString("Some segments were not loaded.", comment: "Masks panel: a segmentation needed more mask layers than the viewer had room for"),
                            NSLocalizedString("They overlap other segments, and the viewer has no room for the layers they need.", comment: "Masks panel: why segments of a segmentation were left out")]
            }
            if read.undeclared > 0 {
                notices += [NSLocalizedString("Some segments have no name in the file.", comment: "Masks panel: a segmentation holds segments it does not declare, or declares without a name"),
                            String(format: NSLocalizedString("Segments without a name: %ld. Each one is shown as “Segment” and its number.", comment: "Masks panel: %ld is how many segments of the segmentation just loaded have no name; “Segment” is written so in every language"),
                                   read.undeclared)]
            }
            if let message = notices.first { inform(message, notices.dropFirst().joined(separator: "\n")) }
        }, failed: { [self] error in
            if error is MaskTargetChanged {
                inform(NSLocalizedString("The segmentation was not loaded.", comment: "Masks panel: the viewer shows other images than when the loading started"),
                       NSLocalizedString("The images of the viewer changed while it was being read. Load it again to see it on the images shown now.", comment: "Masks panel: why a segmentation was not loaded; “it” is the segmentation"))
            } else if (error as? IsiXPluginError) == .dimensionMismatch {
                inform(NSLocalizedString("This segmentation does not lie on the images of this viewer.", comment: "Masks panel: the frames of a segmentation do not match the images of the series shown"),
                       NSLocalizedString("Its frames do not match the size or the positions of the images the viewer shows.", comment: "Masks panel: why a segmentation could not be loaded"))
            } else {
                inform(NSLocalizedString("The segmentation could not be loaded.", comment: "Masks panel: a segmentation series could not be read as mask layers"),
                       error.localizedDescription)
            }
        })
    }

    /// Keep the layer and its DICOM source links. Display smoothing and
    /// opacity apply only to the rendered report.
    func saveRegionLayer(_ id: UUID) {
        // A closed panel that is still loading takes its place again, or it would go with the load.
        if closed, let viewer { Self.show(for: viewer) }
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layersTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        guard selectedLayer?.id == id else { return }
        showWindow(nil)
        saveClicked(nil)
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
        // The panel stays until the layer is written, also when the viewer closes.
        run(.save, named: NSLocalizedString("Saving as DICOM SEG…", comment: "Activity: a mask layer written as a segmentation series of its study"), { [self] job in
            let labels = masks.hostLayer(id)?.labels
            let uid = try await masks.save(IsiXMaskLayerID(rawValue: id), as: options, job: job)
            // A label map keeps the label values: loaded again, it shows them as they are now.
            if encoding == .labelMap, let labels = masks.hostLayer(id)?.labels ?? labels {
                MaskPresentationStore.remember(labels, of: uid)
            }
            if !closed { refreshSegmentations() }
        }, failed: { [self] error in
            inform(NSLocalizedString("The mask could not be saved as DICOM SEG.", comment: "Masks panel: a mask layer could not be saved as a segmentation series"),
                   error.localizedDescription)
        })
    }

    /// Runs a load or a save, listed in Activity with its progress and a
    /// Cancel; one at a time.
    private func run(_ kind: MaskPanelWork, named name: String, _ work: @escaping @MainActor @Sendable (MaskJobProgress) async throws -> Void,
                     failed: @escaping @MainActor @Sendable (any Error) -> Void) {
        let job = MaskPanelJob()
        self.job = job
        if kind.stopsWithViewer {
            masks.closeHandler = { [weak self] in
                job.cancel()
                self?.jobTask?.cancel()
            }
        }
        spinner.startAnimation(nil)
        updateButtons()
        job.list(named: name) { [weak self] in self?.jobTask?.cancel() }
        // The panel is there until the job ends, closed or not, to tell how it did.
        jobTask = Task {
            do {
                try await work(job.progress)
            } catch is CancellationError {
                // The user's Cancel: nothing to tell.
            } catch {
                failed(error)
            }
            job.finish()
            masks.closeHandler = nil
            self.job = nil
            jobTask = nil
            spinner.stopAnimation(nil)
            updateButtons()
            letGo()
        }
    }

    /// A sheet on the panel, or on the viewer while the panel is not shown;
    /// an alert of its own once the viewer has closed.
    private func inform(_ message: String, _ information: String) {
        if window?.isVisible == true, let window {
            Self.alert(message, information).beginSheetModal(for: window, completionHandler: nil)
        } else if let viewer, !viewer.windowWillClose(), let window = viewer.window {
            Self.alert(message, information).beginSheetModal(for: window, completionHandler: nil)
        } else {
            onMainRunLoop { _ = ViewerMasksPanel.alert(message, information).runModal() }
        }
    }

    private static func alert(_ message: String, _ information: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = information
        return alert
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
        if (notification.object as? NSTableView) === labelsTable { updateVolumeControls() }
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
        if let volumes = ventricularVolumes {
            let amount = NSTextField(labelWithString: volumes.millilitres[label.value].map(Self.volumeText) ?? "—")
            amount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            return Self.cell([eye, well, name, amount, slider])
        }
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
        layersTable.menu = NSMenu()
        layersTable.menu?.delegate = self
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
        for button in [isolate, restore] {
            button.target = self
            button.action = #selector(volumeVisibilityChanged(_:))
        }
        isolate.toolTip = NSLocalizedString("Isolate the selected label or all listed labels if none is selected.", comment: "")
        let listedRow = Self.row([showButton, hideButton, isolate, restore, Self.spacer()])
        volumeControls.orientation = .horizontal
        volumeControls.spacing = 6
        volumeControls.addArrangedSubview(Self.header("VR"))
        for (slider, symbol, title) in [
            (brightness, "sun.max", NSLocalizedString("Brightness", comment: "")),
            (contrast, "circle.lefthalf.filled", NSLocalizedString("Contrast", comment: "")),
            (hue, "paintpalette", NSLocalizedString("Hue", comment: ""))
        ] {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            icon.toolTip = title
            slider.toolTip = title
            slider.setAccessibilityLabel(title)
            slider.target = self
            slider.action = #selector(volumeStyleChanged(_:))
            volumeControls.addArrangedSubview(icon)
            volumeControls.addArrangedSubview(slider)
            if slider !== brightness { slider.widthAnchor.constraint(equalTo: brightness.widthAnchor).isActive = true }
        }
        Self.setUp(labelsTable, columns: [(Column.label, nil, 380)], source: self)
        labelsTable.target = self
        labelsTable.doubleAction = #selector(locateLabel(_:))
        labelsTable.activate = { [weak self] row in self?.locateLabel(at: row) }
        labelsTable.toolTip = NSLocalizedString("Go to Slice", comment: "Masks panel")
        labelsTable.rowHeight = 24
        let labelsScroll = Self.scroll(labelsTable)
        let preferredHeight = labelsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
        labelsScroll.setContentHuggingPriority(.init(1), for: .vertical)
        ventricularSummary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ventricularSummary.setContentCompressionResistancePriority(.required, for: .vertical)
        volumeNotice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        volumeNotice.setContentCompressionResistancePriority(.required, for: .vertical)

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
            filterRow, listedRow, ventricularSummary, labelsScroll, volumeControls, volumeNotice,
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
        ventricularSummary.isHidden = true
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

// MARK: - CT ventricular volumes

private extension ViewerMasksPanel {
    static func sideName(_ side: VentricularProfile.Side) -> String {
        switch side {
        case .left: NSLocalizedString("Left lateral ventricle", comment: "Ventricular mask")
        case .right: NSLocalizedString("Right lateral ventricle", comment: "Ventricular mask")
        case .midline: NSLocalizedString("Midline ventricles", comment: "Third and fourth ventricles")
        }
    }

    static func volumeText(_ volume: Double) -> String {
        volume.formatted(.number.precision(.fractionLength(0...4))) + " mL"
    }

    func updateVentricularProfile() {
        let profile = selectedLayer.flatMap { layer in
            VentricularProfile(layer: layer, modality: masks.navigationImages(layer: layer)?.images.first?.modalityString)
        }
        guard profile != ventricularProfile else { return }
        ventricularTask?.cancel()
        ventricularVolumes = nil
        ventricularProfile = profile
        ventricularSummary.isHidden = true
        guard let profile, let layer = selectedLayer else { return }
        ventricularTask = Task.detached(priority: .userInitiated) { [weak self] in
            let volumes = try? MaskLabelStatistics.ventricles(in: layer, profile: profile)
            guard !Task.isCancelled else { return }
            await self?.displayVentricularVolumes(volumes, profile: profile)
        }
    }

    func displayVentricularVolumes(_ volumes: VentricularProfile.Measurements?, profile: VentricularProfile) {
        guard profile == ventricularProfile, !Task.isCancelled,
              let layer = selectedLayer, let live = masks.hostLayer(layer.id),
              VentricularProfile(layer: live, modality: masks.navigationImages(layer: live)?.images.first?.modalityString) == profile
        else { return }
        ventricularSummary.isHidden = false
        guard let volumes else {
            ventricularSummary.stringValue = NSLocalizedString("Check the label map and spacing before measuring.", comment: "Ventricular mask")
            return
        }
        ventricularVolumes = volumes
        var lines = [VentricularProfile.Side.allCases.compactMap { side -> String? in
            guard let amount = volumes.millilitres(for: side) else { return nil }
            return Self.sideName(side) + " " + Self.volumeText(amount)
        }.joined(separator: " · ")]
        if let difference = volumes.leftMinusRight {
            lines.append(NSLocalizedString("Left minus right", comment: "Ventricular mask, difference in volume")
                         + " " + Self.volumeText(difference))
        }
        if !volumes.missing.isEmpty {
            let numbers = volumes.missing.map(String.init).joined(separator: ", ")
            lines.append(String(format: NSLocalizedString("Partial volumes. Missing labels %@", comment: "Ventricular mask"), numbers))
        }
        if volumes.touchesBoundary {
            lines.append(NSLocalizedString("Mask at image boundary. Check head coverage.", comment: "Ventricular mask"))
        }
        if volumes.checkLaterality {
            lines.append(NSLocalizedString("Check left and right against patient orientation.", comment: "Ventricular mask"))
        }
        ventricularSummary.stringValue = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        labelsTable.reloadData()
    }
}

@MainActor private final class MaskLabelTable: NSTableView {
    var activate: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), selectedRow >= 0,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            activate?(selectedRow)
        } else { super.keyDown(with: event) }
    }
}

@MainActor private final class MaskLocationMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        NSColor.black.setStroke()
        ring.lineWidth = 5
        ring.stroke()
        NSColor.systemYellow.setStroke()
        ring.lineWidth = 2.5
        ring.stroke()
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

// MARK: - Structured report findings

extension ViewerMasksPanel {
    /// A report page is a rasterized document. Its contextual menu keeps
    /// the original group order and does not change the document or the page.
    static func addFindings(to menu: NSMenu, report: DCMView) {
        guard report.is2DViewer(), let page = report.curDCM else { return }
        guard DICOMSOPClass.isStructuredReport(page.sopClassUID) else { return }
        guard let image = page.imageObj(), let study = image.series?.study?.studyInstanceUID, !study.isEmpty,
              let instance = image.sopInstanceUID(), !instance.isEmpty, let path = page.srcFile else { return }
        let findings = ReportSegmentReference.findings(at: URL(fileURLWithPath: path), study: study, instance: instance)
        guard !findings.isEmpty else { return }
        let title = NSLocalizedString("Show referenced segment", comment: "")
        let submenu = NSMenu(title: title)
        for finding in findings {
            let action = ReportSegmentAction(report: report, page: page, finding: finding)
            let item = submenu.addItem(withTitle: finding.title, action: #selector(ReportSegmentAction.show(_:)), keyEquivalent: "")
            item.target = action
            item.representedObject = action
        }
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(withTitle: title, action: nil, keyEquivalent: "", at: 0).submenu = submenu
    }

    fileprivate static func reveal(_ label: Int, in layer: MaskLayer, at target: MaskLabelNavigation.Target,
                                   viewer: ViewerController) throws {
        show(for: viewer)
        guard let panel = panels[ObjectIdentifier(viewer)] else { throw ReportSegmentAction.Failure.changed }
        panel.selectedLayerID = layer.id
        panel.searchField.stringValue = ""
        panel.groupPopUp.selectItem(at: 0)
        panel.reloadAll()
        guard let row = panel.shownLabels.firstIndex(where: { $0.value == label }),
              panel.locate(layer: layer, column: target.column, row: target.row, slice: target.slice)
        else { throw ReportSegmentAction.Failure.changed }
        panel.labelsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        panel.labelsTable.scrollRowToVisible(row)
    }
}

@MainActor
private final class ReportSegmentAction: NSObject {
    enum Failure: Error { case missing, changed, noRoom }
    private weak var report: DCMView?
    private weak var page: DCMPix?
    private let finding: ReportSegmentReference.Finding
    private static var generation = 0

    init(report: DCMView, page: DCMPix, finding: ReportSegmentReference.Finding) {
        self.report = report
        self.page = page
        self.finding = finding
    }

    @objc func show(_ sender: NSMenuItem) {
        Self.generation &+= 1
        let generation = Self.generation
        Task {
            do {
                try await open(generation)
            } catch {
                guard generation == Self.generation, let window = report?.window else { return }
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Show referenced segment", comment: "")
                switch error as? Failure {
                case .changed:
                    alert.informativeText = NSLocalizedString("The study or source series changed. Select the finding again.", comment: "")
                case .noRoom:
                    alert.informativeText = NSLocalizedString("The viewer has no room for another mask layer.", comment: "")
                default:
                    alert.informativeText = NSLocalizedString("The segment or source image is missing or ambiguous.", comment: "")
                }
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    private func checkReport(_ generation: Int) throws {
        guard generation == Self.generation, let page, report?.curDCM === page,
              let viewer = report?.windowController() as? ViewerController, !viewer.windowWillClose(),
              page.imageObj()?.isDeleted == false else { throw Failure.changed }
        // The report can remain visible when the user activates a different
        // study while the SEG header is being read. Check this before even
        // opening the source series, as well as after decoding its masks.
        if let front = NSApp.mainWindow?.windowController as? ViewerController,
           front !== viewer, front.currentStudy() !== viewer.currentStudy() {
            throw Failure.changed
        }
    }

    private func open(_ generation: Int) async throws {
        try checkReport(generation)
        guard let link = finding.reference, let study = page?.imageObj()?.series?.study,
              let uid = study.studyInstanceUID else { throw Failure.missing }
        let series = study.series?.allObjects.compactMap { $0 as? DicomSeries } ?? []
        // A multi-frame object may have many database rows, one per frame.
        var files: [URL: String] = [:]
        for candidate in series where candidate.seriesSOPClassUID == link.segment.sopClass {
            for case let image as DicomImage in candidate.images ?? [] where image.sopInstanceUID() == link.segment.instance {
                if let path = image.completePathWithNoDownloadAndLocalOnly(), let seriesUID = candidate.seriesDICOMUID {
                    files[URL(fileURLWithPath: path)] = seriesUID
                }
            }
        }
        guard files.count == 1, let (file, segmentation) = files.first else { throw Failure.missing }
        let object = await Task.detached(priority: .userInitiated) {
            link.object(at: file, study: uid, series: segmentation)
        }.value
        try checkReport(generation)
        guard let object else { throw Failure.missing }
        let sources = series.filter { !$0.isDeleted && $0.seriesDICOMUID == object.sourceSeries }
        guard sources.count == 1, let source = sources.first, source.study === study,
              !source.images.isEmpty, link.source == nil || source.seriesSOPClassUID == link.source?.sopClass
        else { throw Failure.missing }
        let open = ViewerController.getDisplayed2DViewers()?.compactMap { $0 as? ViewerController }
            .filter { $0.currentImage()?.series === source } ?? []
        guard open.count <= 1 else { throw Failure.missing }
        let viewer: ViewerController
        if let existing = open.first {
            viewer = existing
        } else {
            guard let browser = BrowserDatabaseSource.process.processGraph.currentBrowser,
                  let images = browser.childrenArray(source), !images.isEmpty,
                  let created = browser.viewerOpener.openViewer([images], movie: false, viewer: nil, keyImagesOnly: false)
            else { throw Failure.missing }
            browser.viewerOpener.tileOrShowViewers()
            viewer = created
        }
        let start = Int(viewer.curMovieIndex())
        func checkSource() throws {
            try checkReport(generation)
            guard !viewer.windowWillClose(), !viewer.horos_requestLoadingCancel,
                  viewer.currentImage()?.series === source, Int(viewer.curMovieIndex()) == start,
                  viewer.currentStudy() === study else { throw Failure.changed }
            if let front = NSApp.mainWindow?.windowController as? ViewerController,
               front !== viewer && front !== report?.windowController() as? ViewerController { throw Failure.changed }
        }
        while !viewer.isEverythingLoaded() {
            try checkSource()
            try await Task.sleep(for: .milliseconds(60))
        }
        try checkSource()
        var candidates = [Phase]()
        for phase in 0..<max(1, Int(viewer.maxMovieIndex())) {
            guard let grid = try? Phase(viewer: viewer, index: phase, source: source, object: object) else { continue }
            candidates.append(grid)
        }
        let phases = candidates
        let matching = await Task.detached(priority: .userInitiated) {
            phases.compactMap { phase in
                link.location(in: object, slices: phase.slices, spacing: phase.spacing).map { (phase, $0) }
            }
        }.value
        try checkSource()
        guard matching.count == 1, let (phase, location) = matching.first else { throw Failure.missing }
        let masks = ViewerMaskLayers.of(viewer)
        let key = MaskVolumeKey(studyInstanceUID: uid, seriesInstanceUID: object.sourceSeries,
                                frameOfReferenceUID: object.frameOfReference, phase: phase.index)
        func loaded() -> [MaskLayer] {
            masks.hostLayers.filter { layer in
                layer.key == key && layer.segmentationInstanceUID == link.segment.instance &&
                layer.labels.contains { $0.value == link.number }
            }
        }
        let available = loaded()
        guard available.count <= 1 else { throw Failure.missing }
        let existing = available.first
        let result = try await Task.detached(priority: .userInitiated) { () throws -> (MaskLayer, MaskSegmentationLayer?, MaskLabelNavigation.Target) in
            let mask: MaskLayer
            let metadata: MaskSegmentationLayer?
            if let existing {
                mask = existing
                metadata = nil
            } else {
                let read = try MaskSegmentationStorage.read(files: [file], name: "", columns: phase.columns,
                                                            rows: phase.rows, slices: phase.slices)
                let matches = read.layers.filter { $0.instanceUID == link.segment.instance &&
                    $0.labels.contains { $0.value == link.number } }
                guard !read.overlapped, matches.count == 1, let layer = matches.first else { throw Failure.missing }
                mask = try MaskLayer(name: layer.name, key: key, volume: layer.volume, labels: layer.labels)
                metadata = layer
            }
            let navigation = try MaskLabelNavigation(layer: mask)
            guard let target = try navigation.target(label: link.number, layer: mask, slice: location.slice)
            else { throw Failure.missing }
            return (mask, metadata, target)
        }.value
        try checkSource()
        guard try Phase(viewer: viewer, index: phase.index, source: source, object: object) == phase,
              loaded().map(\.id) == available.map(\.id) else { throw Failure.changed }
        let (mask, metadata, target) = result
        let layer: MaskLayer
        if let metadata {
            guard masks.hostLayers.count < MaskLayerStore.maximumLayers else { throw Failure.noRoom }
            let draft = try ViewerMaskLayers.drafts([metadata], phase: phase.index)[0]
            let id = try masks.add(draft).id.rawValue
            masks.markRead(id, from: segmentation, complete: false, metadata: metadata)
            guard let attached = masks.hostLayer(id) else { throw Failure.changed }
            layer = attached
        } else {
            layer = mask
        }
        if phase.index != start { viewer.setMovieIndex(Int16(phase.index)) }
        viewer.window?.makeKeyAndOrderFront(nil)
        try ViewerMasksPanel.reveal(link.number, in: layer, at: target, viewer: viewer)
    }

    private struct Phase: Sendable, Equatable {
        let index: Int
        let columns: Int
        let rows: Int
        let slices: [MaskSourceSlice]
        let spacing: SIMD2<Double>

        @MainActor init(viewer: ViewerController, index: Int, source: DicomSeries,
                        object: ReportSegmentReference.Object) throws {
            let grid = try ViewerMaskLayers.segmentationTarget(viewer: viewer, phase: index)
            let pixels = (viewer.pixList(index) ?? []).compactMap { $0 as? DCMPix }
            guard let first = pixels.first, grid.columns == object.description.columns, grid.rows == object.description.rows,
                  first.pixelSpacingY > 0, first.pixelSpacingX > 0, pixels.allSatisfy({
                      $0.imageObj()?.series === source && $0.frameofReferenceUID == object.frameOfReference &&
                      $0.pwidth == grid.columns && $0.pheight == grid.rows &&
                      $0.pixelSpacingX == first.pixelSpacingX && $0.pixelSpacingY == first.pixelSpacingY
                  }) else { throw Failure.missing }
            self.index = index
            columns = grid.columns
            rows = grid.rows
            slices = grid.slices
            spacing = SIMD2(first.pixelSpacingY, first.pixelSpacingX)
        }
    }
}
