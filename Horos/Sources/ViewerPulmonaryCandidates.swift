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
import IsiXSegmentation
import UniformTypeIdentifiers

extension ViewerMasksPanel {
    func addPulmonaryActions(to menu: NSMenu, layer: MaskLayer, viewer: ViewerController) {
        guard PulmonaryCandidates.accepts(layer) else { return }
        let action = menu.addItem(withTitle: NSLocalizedString("Review lung nodule candidates…", comment: "Masks menu"),
                                  action: #selector(reviewNodules(_:)), keyEquivalent: "")
        action.representedObject = layer.id
        action.target = self
    }

    @objc private func reviewNodules(_ sender: NSMenuItem) {
        guard let layer = selectedLayer, sender.representedObject as? UUID == layer.id, PulmonaryCandidates.accepts(layer)
        else { return }
        PulmonaryReview.open(layer: layer, in: self)
    }
}

@MainActor enum ViewerPulmonarySource {
    /// The images the layer was laid on, while the viewer shows them where
    /// they lay; none for a layer laid on slices that are not the files'.
    static func frames(layer: MaskLayer, viewer: ViewerController) -> [MaskSourceSlice]? {
        guard !viewer.windowWillClose(), let masks = ViewerMaskLayers.existing(for: viewer),
              let now = masks.hostLayer(layer.id), now.voxelRevision == layer.voxelRevision,
              now.key == layer.key, now.currentSeriesInstanceUID == layer.currentSeriesInstanceUID,
              now.trackingUIDs[2] == layer.trackingUIDs[2],
              PulmonaryCandidates.declaredAlgorithm(now) == PulmonaryCandidates.declaredAlgorithm(layer), PulmonaryCandidates.accepts(now),
              let images = now.sliceImages, let laid = masks.navigationImages(layer: layer) else { return nil }
        var sources = [MaskSourceSlice]()
        for (i, pix) in laid.images.enumerated() {
            guard pix.modalityString == "CT" else { return nil }
            var orientation = [Double](repeating: 0, count: 9)
            pix.orientationDouble(&orientation)
            sources.append(MaskSourceSlice(sopInstanceUID: images[i].sopInstanceUID, frameNumber: images[i].frameNumber,
                                           origin: SIMD3(pix.originX, pix.originY, pix.originZ),
                                           orientation: Array(orientation.prefix(6))))
        }
        return sources
    }

    /// `layer` was saved as a segmentation, and its review is now that of the
    /// file: a window open on it goes on with that one.
    static func layerSaved(_ layer: MaskLayer) { PulmonaryReview.layerSaved(layer) }
}

/// Non-destructive review of one segmentation. No classification or score is
/// inferred from the mask. A rerun has a new identity and its own decisions.
@MainActor
private final class PulmonaryReview: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static var windows: [UUID: PulmonaryReview] = [:]
    private weak var maskPanel: ViewerMasksPanel?
    private var layer: MaskLayer
    private var candidates = [PulmonaryCandidate]()
    private var session: PulmonaryReviewSession?
    private var storage: PulmonaryReviewFile?
    private var splitting: PulmonaryCandidate.ID?
    private var firstSeed: Int?
    private var byVolume = false
    private let splitButton = NSButton()
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var task: Task<Void, Never>?
    private var monitor: Any?

    static func open(layer: MaskLayer, in panel: ViewerMasksPanel) {
        if let active = windows[layer.id] {
            if active.layer.voxelRevision == layer.voxelRevision, active.maskPanel === panel,
               active.layer.currentSeriesInstanceUID == layer.currentSeriesInstanceUID,
               active.layer.trackingUIDs[2] == layer.trackingUIDs[2],
               PulmonaryCandidates.declaredAlgorithm(active.layer) == PulmonaryCandidates.declaredAlgorithm(layer) {
                // Its images were not shown, as when the layer was saved from another phase.
                if active.session == nil { active.start() }
                active.showWindow(nil)
                return
            }
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("The mask changed. Start a separate review?", comment: "Nodule review")
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Open", comment: ""))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            active.close()
        }
        let window = PulmonaryReview(layer: layer, maskPanel: panel)
        windows[layer.id] = window
        window.showWindow(nil)
        window.start()
    }

    static func layerSaved(_ layer: MaskLayer) {
        guard let active = windows[layer.id], active.layer.voxelRevision == layer.voxelRevision else { return }
        active.cancelSplit()
        active.layer = layer
        active.start()
    }

    private init(layer: MaskLayer, maskPanel: ViewerMasksPanel) {
        self.layer = layer
        self.maskPanel = maskPanel
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 390),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.title = layer.name
        super.init(window: panel)
        panel.delegate = self
        panel.center()
        let column = NSTableColumn(identifier: .init("nodule"))
        column.title = NSLocalizedString("Candidate · Largest section · Volume · External score", comment: "Nodule mask")
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(navigate)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let buttons = NSStackView(views: [
            NSButton(title: NSLocalizedString("Keep", comment: "Review"), target: self, action: #selector(keep)),
            NSButton(title: NSLocalizedString("Exclude", comment: "Review"), target: self, action: #selector(omit)),
            NSButton(title: NSLocalizedString("Undo", comment: ""), target: self, action: #selector(revert)),
            NSButton(title: NSLocalizedString("Sort by volume", comment: "Review"), target: self, action: #selector(sortRows))
        ])
        splitButton.title = NSLocalizedString("Split candidate", comment: "Nodule review")
        splitButton.target = self
        splitButton.action = #selector(split)
        splitButton.bezelStyle = .rounded
        let exchange = NSStackView(views: [
            splitButton,
            NSButton(title: NSLocalizedString("Export review…", comment: "Nodule review"), target: self, action: #selector(exportIDs)),
            NSButton(title: NSLocalizedString("Import scores…", comment: "Nodule review"), target: self, action: #selector(importScores))
        ])
        let layout = NSStackView(views: [scroll, status, buttons, exchange])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 10
        layout.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        scroll.widthAnchor.constraint(equalTo: layout.widthAnchor, constant: -24).isActive = true
        status.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        panel.contentView = layout
        panel.contentMinSize = NSSize(width: max(500, max(buttons.fittingSize.width, exchange.fittingSize.width) + 24), height: 300)
        NotificationCenter.default.addObserver(self, selector: #selector(numbersChanged), name: ShownSliceNumber.changed, object: nil)
        if let window = maskPanel.window {
            NotificationCenter.default.addObserver(self, selector: #selector(ownerClosed),
                                                   name: NSWindow.willCloseNotification, object: window)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var unavailable: String {
        NSLocalizedString("The source mask or frame is unavailable.", comment: "Nodule review")
    }

    private func frames() -> [MaskSourceSlice]? {
        guard let viewer = maskPanel?.viewer else { return nil }
        return ViewerPulmonarySource.frames(layer: layer, viewer: viewer)
    }

    private func start() {
        task?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        session = nil
        storage = nil
        guard let frames = frames() else { return clear(unavailable) }
        status.stringValue = NSLocalizedString("Analyzing mask…", comment: "Nodule review")
        let worker = Task.detached(priority: .userInitiated) { [layer] in
            var review = try PulmonaryReviewSession(layer: layer, frames: frames)
            let folder = PulmonaryReviewSession.localFolder
            let file = try? PulmonaryReviewFile(folder: folder, session: &review)
            return (review, file)
        }
        task = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                guard let self, !Task.isCancelled else { return }
                guard self.frames() == frames else { return self.clear(self.unavailable) }
                session = result.0
                storage = result.1
                listCandidates()
                table.reloadData()
                status.stringValue = storage == nil ? fileError : candidates.isEmpty ?
                    NSLocalizedString("No nodule components in this mask.", comment: "Nodule review") :
                    NSLocalizedString("Select a candidate or click its mask. Changes are saved locally.", comment: "Nodule review")
                monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                    let consumed = MainActor.assumeIsolated {
                        guard let self else { return false }
                        let intercept = self.splitting != nil && self.maskPanel?.viewer?.window === event.window
                        self.follow(event)
                        return intercept
                    }
                    return consumed ? nil : event
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.clear(NSLocalizedString("Cannot analyze this mask. Check geometry, labels and size.", comment: "Nodule review"))
            }
        }
    }

    /// Without a review there are no candidates: listed, they would all read as undecided.
    private func clear(_ reason: String) {
        candidates = []
        table.reloadData()
        status.stringValue = reason
    }

    private func follow(_ event: NSEvent) {
        guard let viewer = maskPanel?.viewer, viewer.window === event.window, let view = viewer.imageView(),
              let current = view.curDCM, let masks = ViewerMaskLayers.existing(for: viewer),
              let laid = masks.navigationImages(layer: layer), let slice = laid.slice(at: Int(view.curImage)),
              laid.images[slice] === current,
              !masks.masksHidden, let active = masks.hostLayer(layer.id), active.isVisible,
              active.palette.colour(of: 2).last != 0, active.voxelRevision == layer.voxelRevision,
              PulmonaryCandidates.accepts(active) else { return }
        let local = view.convert(event.locationInWindow, from: nil)
        guard view.bounds.contains(local) else { return }
        let point = view.convert(fromNSView2GL: local)
        guard point.x >= 0, point.y >= 0, point.x < CGFloat(layer.volume.columns), point.y < CGFloat(layer.volume.rows) else { return }
        let i = (slice * layer.volume.rows + Int(point.y)) * layer.volume.columns + Int(point.x)
        let storage = layer.volume.storage
        let touchesCandidate = storage.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            storage.bytesPerLabel == 1 ? bytes[i] == 2 : bytes.loadUnaligned(fromByteOffset: 2*i, as: UInt16.self) == 2
        }
        guard touchesCandidate, let row = candidates.firstIndex(where: { $0.component.indices.contains(i) }) else { return }
        if let id = splitting {
            guard id == candidates[row].id, frames() != nil else { NSSound.beep(); return }
            if let firstSeed {
                guard firstSeed != i else { NSSound.beep(); return }
                change { try $0.split(id, first: firstSeed, second: i) }
            } else {
                firstSeed = i
                status.stringValue = NSLocalizedString("Click inside the second part of this candidate.", comment: "Nodule review")
            }
            return
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        showDetails(candidates[row])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { candidates.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let c = candidates[row]
        let state: String = switch session?.decision(for: c.id) {
        case .keep: "✓"
        case .omit: "×"
        case nil: "·"
        }
        let volume = c.volumeMM3.formatted(.number.precision(.fractionLength(0...3)))
        let score = session?.score(for: c.id).map { "\($0.value) [\($0.minimum)…\($0.maximum)]" }
            ?? NSLocalizedString("Not available", comment: "Nodule candidate without an external score")
        let text = "\(state)  #\(c.id.seed + 1)  ·  \(ShownSliceNumber.text(shownNumber(of: c)))/\(layer.volume.slices)  ·  \(volume) mm³  ·  \(score)"
        return NSTextField(labelWithString: text + (c.touchesBoundary ? "  ⚠" : ""))
    }

    /// The number of the candidate's largest section in the viewer.
    private func shownNumber(of candidate: PulmonaryCandidate) -> Int? {
        maskPanel?.viewer.flatMap { ViewerMaskLayers.existing(for: $0) }?.shownNumber(ofSlice: candidate.slice, of: layer)
    }

    /// The viewer numbers its images from the other end. Its stack may still
    /// be changing as it says so.
    @objc private func numbersChanged() {
        Task { [weak self] in self?.table.reloadData() }
    }

    private func showDetails(_ candidate: PulmonaryCandidate) {
        let p = candidate.centerMM
        let xyz = [p.x,p.y,p.z].map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: " / ")
        let warning = candidate.touchesBoundary ? NSLocalizedString("Touches image boundary", comment: "Nodule review") : ""
        var details = "LPS \(xyz) mm" + (warning.isEmpty ? "" : "  ·  " + warning)
        if let score = session?.score(for: candidate.id) {
            details += "\n\(score.source) · \(score.version) · \(score.method)"
        }
        if let engine = layer.segmentAlgorithms[2] {
            details += "\n" + [engine.name, engine.version].compactMap { $0 }.joined(separator: " · ")
        }
        status.stringValue = details
    }

    @objc private func navigate() {
        cancelSplit()
        guard candidates.indices.contains(table.selectedRow) else { return }
        let c = candidates[table.selectedRow]
        guard let frames = frames(), c.resolve(in: layer.key, frames: frames) == c.slice,
              maskPanel?.locate(layer: layer, column: c.column, row: c.row, slice: c.slice) == true
        else { status.stringValue = unavailable; return }
        showDetails(c)
    }

    private var fileError: String {
        NSLocalizedString("Cannot save or restore this review. Reopen it and check local storage.", comment: "Nodule review")
    }

    private var selected: PulmonaryCandidate? {
        candidates.indices.contains(table.selectedRow) ? candidates[table.selectedRow] : nil
    }

    private func cancelSplit() {
        splitting = nil
        firstSeed = nil
        splitButton.title = NSLocalizedString("Split candidate", comment: "Nodule review")
    }

    @objc private func split() {
        if splitting != nil {
            cancelSplit()
            if let selected { showDetails(selected) }
            return
        }
        guard let selected, selected.component.indices.count > 1, frames() != nil, storage != nil else {
            NSSound.beep()
            return
        }
        splitting = selected.id
        splitButton.title = NSLocalizedString("Cancel", comment: "")
        status.stringValue = NSLocalizedString("Click inside the first part of this candidate.", comment: "Nodule review")
    }

    @objc private func keep() { decide(.keep) }
    @objc private func omit() { decide(.omit) }
    private func decide(_ decision: PulmonaryReviewSession.Decision) {
        guard let selected else { return }
        change { try $0.decide(decision, on: selected.id) }
    }

    @objc private func revert() {
        if splitting != nil { cancelSplit(); return }
        guard session?.canUndo == true else { return }
        change { try $0.undo() }
    }

    /// Store first, then publish both changes together. A second window cannot
    /// overwrite a newer review or leave a split visible after a failed save.
    private func change(_ perform: (inout PulmonaryReviewSession) throws -> Void) {
        let seed = selected?.id.seed
        cancelSplit()
        guard let current = frames(), var next = session else { status.stringValue = unavailable; return }
        guard var file = storage else { status.stringValue = fileError; return }
        if let selected, selected.resolve(in: layer.key, frames: current) != selected.slice {
            status.stringValue = unavailable
            return
        }
        do {
            try perform(&next)
            try file.save(next)
            session = next
            storage = file
            ViewerLesionFollowUp.pulmonaryReviewChanged(layerID: layer.id)
            refresh(selection: seed)
        } catch PulmonaryReviewSession.Failure.invalidScore {
            status.stringValue = NSLocalizedString("Check the score file, candidate IDs, source and scale.", comment: "Nodule review")
        } catch PulmonaryReviewSession.Failure.capacity {
            status.stringValue = NSLocalizedString("Cannot analyze this mask. Check geometry, labels and size.", comment: "Nodule review")
        } catch {
            status.stringValue = fileError
        }
    }

    @objc private func sortRows() {
        cancelSplit()
        byVolume = true
        refresh(selection: selected?.id.seed)
    }

    private func listCandidates() {
        candidates = session?.candidates ?? []
        if byVolume {
            candidates.sort { $0.volumeMM3 == $1.volumeMM3 ? $0.id.seed < $1.id.seed : $0.volumeMM3 > $1.volumeMM3 }
        }
    }

    private func refresh(selection seed: Int?) {
        listCandidates()
        table.reloadData()
        if let seed, let row = candidates.firstIndex(where: { $0.id.seed == seed }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
            showDetails(candidates[row])
        } else {
            table.deselectAll(nil)
            status.stringValue = NSLocalizedString("Select a candidate or click its mask. Changes are saved locally.", comment: "Nodule review")
        }
    }

    @objc private func exportIDs() {
        cancelSplit()
        let save = NSSavePanel()
        save.allowedContentTypes = [.json]
        save.nameFieldStringValue = "candidate-review.json"
        guard save.runModal() == .OK, let url = save.url else { return }
        guard let session, frames() != nil else { status.stringValue = unavailable; return }
        do { try session.exportedIDs().write(to: url, options: .atomic) }
        catch { status.stringValue = fileError }
    }

    @objc private func importScores() {
        cancelSplit()
        let open = NSOpenPanel()
        open.allowedContentTypes = [.json]
        guard open.runModal() == .OK, let url = open.url else { return }
        change { session in
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= PulmonaryReviewSession.maximumBytes
            else { throw PulmonaryReviewSession.Failure.invalidScore }
            try session.importScores(Data(contentsOf: url))
        }
    }

    @objc private func ownerClosed() { close() }
    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        NotificationCenter.default.removeObserver(self)
        Self.windows[layer.id] = nil
    }
}
