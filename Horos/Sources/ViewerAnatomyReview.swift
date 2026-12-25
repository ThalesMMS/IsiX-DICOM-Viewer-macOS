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
import IsiXPluginKit
import IsiXSegmentation
import simd

extension ViewerMaskLayers {
    /// The images a liver review of `layer` is bound to. A change of plane and
    /// back leaves a stack whose images all have the record of the first of
    /// the series: the layer keeps those it was laid on, and only one that
    /// knows none takes them from the stack.
    static func reviewFrames(of layer: MaskLayer, in viewer: ViewerController) -> [MaskSourceSlice]? {
        layer.sourceSlices(shown: shownSlices(for: layer, in: viewer))
    }

    /// The images of the stack at the layer's phase, when they are of its size.
    private static func shownSlices(for layer: MaskLayer, in viewer: ViewerController) -> [MaskSourceSlice]? {
        guard let target = try? segmentationTarget(viewer: viewer, phase: layer.key.phase),
              target.columns == layer.volume.columns, target.rows == layer.volume.rows,
              target.slices.count == layer.volume.slices else { return nil }
        return target.slices
    }

    nonisolated static func liverTargets(in layer: MaskLayer, frames: [MaskSourceSlice]) -> [ReviewedMaskTarget] {
        guard let review = layer.anatomyReview else { return [] }
        return review.hepaticTargets(in: layer, frames: frames).map { target in
            ReviewedMaskTarget(organ: "liver", component: target.component, label: target.label,
                z: target.slice, x: target.columns.lowerBound, y: target.rows.lowerBound,
                width: target.columns.count, height: target.rows.count, volumeMM3: target.volumeMM3,
                contrast: review.contrast.rawValue, segmentsMM3: target.segmentsMM3)
        }
    }
}

extension ViewerMasksPanel {
    func addHepaticAndSpineActions(to menu: NSMenu, layer: MaskLayer, viewer: ViewerController) {
        guard let store = ViewerMaskLayers.existing(for: viewer),
              store.navigationImages(layer: layer)?.images.first?.modalityString == "CT" else { return }
        for label in layer.labels {
            guard let kind = AnatomyMaskReview.kind(of: label) else { continue }
            let contexts = store.hostLayers.filter { AnatomyMaskReview.compatible($0, with: layer, kind: kind) }
            let name = kind == .liver ? NSLocalizedString("Review liver lesions…", comment: "Masks menu")
                                      : NSLocalizedString("Vertebral morphometry…", comment: "Masks menu")
            // Never choose between two compatible maps on the operator's behalf.
            for context in contexts.isEmpty ? [nil] : contexts.map(Optional.some) {
                var title = name
                if layer.labels.count > 1 { title += " · " + label.name }
                if let context { title += " · " + context.name }
                let item = menu.addItem(withTitle: title, action: #selector(reviewAnatomyMask(_:)), keyEquivalent: "")
                item.representedObject = AnatomySelection(source: layer.id, label: label.value, context: context?.id)
                item.target = self
            }
        }
    }

    @objc private func reviewAnatomyMask(_ item: NSMenuItem) {
        guard let option = item.representedObject as? AnatomySelection, let viewer,
              let store = ViewerMaskLayers.existing(for: viewer), let source = selectedLayer,
              source.id == option.source, let label = source.labels.first(where: { $0.value == option.label }),
              let kind = AnatomyMaskReview.kind(of: label) else { return }
        let context = option.context.flatMap { store.hostLayer($0) }
        guard context?.id == option.context else { return }
        AnatomyReviewWindow.open(hostPanel: self, layer: source, label: label, context: context, kind: kind)
    }
}

private struct AnatomySelection {
    let source: UUID
    let label: Int
    let context: UUID?
}

/// A private working copy. Even the final Apply creates a separate layer.
/// The existing Masks panel handles explicit SEG persistence and reopening.
@MainActor
final class AnatomyReviewWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var active: [UUID: AnatomyReviewWindow] = [:]
    /// Kept with its window closed: it still takes the viewer to a region.
    private let hostPanel: ViewerMasksPanel
    private weak var viewer: ViewerController?
    private let layer: MaskLayer
    private let label: MaskLabel
    private let context: MaskLayer?
    private let liver: Bool
    private let compression: ViewerVertebralReview?
    private var model: AnatomyMaskReview?
    private var history = [AnatomyMaskReview]()
    private var job: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var changing = false
    private var currentSlice: Int?
    private var liverFrames: [MaskSourceSlice]?
    private let project = NSButton(checkboxWithTitle: NSLocalizedString("Volume Rendering", comment: ""),
                                   target: nil, action: nil)
    private let projection = LiverReviewProjection()
    private let table = NSTableView()
    private let tools = NSPopUpButton()
    private let level = NSPopUpButton()
    private let limitation = NSPopUpButton()
    private let contrast = NSPopUpButton()
    private let follow = NSButton(title: NSLocalizedString("Create and follow up", comment: "Masks"),
                                  target: nil, action: nil)
    private let axial = AnatomyPreview()
    private let sagittal = AnatomyPreview()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let apply = NSButton(title: NSLocalizedString("Create reviewed layer", comment: "Masks"), target: nil, action: nil)
    /// What the review said when the viewer left its phase; nil unless it is suspended.
    private var heldMessage: String?
    /// The controls a suspended review does not take, but those updateActions() and the vertebral review rule.
    private var editing = [NSControl]()

    static func open(hostPanel: ViewerMasksPanel, layer: MaskLayer, label: MaskLabel,
                     context: MaskLayer?, kind: AnatomyMaskReview.Kind) {
        if let old = active[layer.id] {
            if old.label != label || old.context?.id != context?.id {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Discard this mask review?", comment: "Masks")
                alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
                alert.addButton(withTitle: NSLocalizedString("Discard", comment: ""))
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                old.close()
            } else {
                old.showWindow(nil)
                return
            }
        }
        let controller = AnatomyReviewWindow(hostPanel: hostPanel, layer: layer, label: label, context: context, liver: kind == .liver)
        active[layer.id] = controller
        controller.showWindow(nil)
        controller.start()
    }

    static func levelsChanged(_ levels: SpineLevels, for layer: MaskLayer) {
        for window in active.values where window.context?.id == layer.id {
            window.compression?.updateLevels(levels)
        }
    }

    private init(hostPanel: ViewerMasksPanel, layer: MaskLayer, label: MaskLabel, context: MaskLayer?, liver: Bool) {
        self.hostPanel = hostPanel
        viewer = hostPanel.viewer
        self.layer = layer
        self.label = label
        self.context = context
        self.liver = liver
        compression = liver ? nil : ViewerVertebralReview(context: context)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: liver ? 680 : 820, height: liver ? 670 : 704),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = liver ? NSLocalizedString("Indeterminate liver lesions", comment: "Masks")
                            : NSLocalizedString("Vertebral morphometry", comment: "Masks")
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.delegate = self
        build(panel)
        panel.center()
        NotificationCenter.default.addObserver(self, selector: #selector(numbersChanged), name: ShownSliceNumber.changed, object: nil)
    }

    /// The viewer numbers its images from the other end. Its stack may still
    /// be changing as it says so. Another viewer, as one that opens a series
    /// flipped, changes no number here, and the draft offered stays good.
    @objc private func numbersChanged(_ notification: Notification) {
        guard let viewer, notification.object as? SeriesView === viewer.seriesView() else { return }
        Task { [weak self] in
            self?.table.reloadData()
            self?.compression?.numbersChanged()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    private func build(_ panel: NSPanel) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("component"))
        column.title = liver ? NSLocalizedString("Lesion • slice • volume • sphere-equivalent diameter", comment: "Masks")
                             : NSLocalizedString("Level • slice • anterior / middle / posterior heights", comment: "Masks")
        column.width = liver ? 620 : 425
        table.addTableColumn(column)
        if !liver {
            let suggestion = NSTableColumn(identifier: .init("compression"))
            suggestion.title = NSLocalizedString("Compression review", comment: "Spine")
            suggestion.width = 320
            suggestion.minWidth = 210
            table.addTableColumn(suggestion)
            table.allowsEmptySelection = false
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = liver
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 115).isActive = true
        let preview = NSStackView(views: liver ? [axial] : [axial, sagittal])
        preview.distribution = .fillEqually
        preview.heightAnchor.constraint(equalToConstant: 245).isActive = true
        for view in [axial, sagittal] { view.clipsToBounds = true }
        axial.edit = { [weak self] x, y in self?.draw(x, y) }
        func button(_ text: String, _ action: Selector) -> NSButton {
            NSButton(title: text, target: self, action: action)
        }
        tools.addItems(withTitles: [NSLocalizedString("Inspect", comment: "Masks"),
                                    NSLocalizedString("Brush +", comment: "Masks"), NSLocalizedString("Brush −", comment: "Masks")])
        if liver { tools.addItem(withTitle: NSLocalizedString("Split at column", comment: "Masks")) }
        var actions: [NSView] = [tools]
        if liver {
            actions.append(button(NSLocalizedString("Merge", comment: ""), #selector(mergeSelected)))
        } else {
            level.addItems(withTitles: ["?"] + AnatomyMaskReview.levels)
            level.target = self
            level.action = #selector(changeLevel)
            actions.append(level)
            limitation.addItems(withTitles: [NSLocalizedString("Review limitations", comment: "Masks"),
                                               NSLocalizedString("Implant", comment: "Masks"),
                                               NSLocalizedString("Prior deformity", comment: "Masks"),
                                               NSLocalizedString("Unclear endplates", comment: "Masks"),
                                               NSLocalizedString("Uncertain level", comment: "Masks")])
            limitation.target = self
            limitation.action = #selector(changeLimitation)
        }
        actions.append(button(NSLocalizedString("Remove", comment: ""), #selector(drop)))
        actions.append(button(NSLocalizedString("Undo", comment: ""), #selector(revert)))
        actions.append(button(NSLocalizedString("Accept", comment: ""), #selector(approve)))
        editing = actions.compactMap { $0 as? NSControl } + [table, limitation, project]
        let row = NSStackView(views: actions)
        apply.target = self
        apply.action = #selector(createLayer)
        apply.isEnabled = false
        let heading = NSTextField(wrappingLabelWithString: layer.name + " · " + label.name + " · " +
            NSLocalizedString("Phase", comment: "") + " \(layer.key.phase + 1)" + (context.map { " · " + $0.name } ?? ""))
        heading.maximumNumberOfLines = 2
        let warning = NSTextField(wrappingLabelWithString: liver
            ? NSLocalizedString("Research only. A lesion mask does not determine histology.", comment: "Masks")
            : NSLocalizedString("Research only. Suggestions cannot confirm or rule out a fracture. Check levels, endplates, implants and prior deformity.", comment: "Masks"))
        warning.textColor = .secondaryLabelColor
        for label in [warning, details, message, heading] { label.preferredMaxLayoutWidth = 620 }
        details.maximumNumberOfLines = 4
        let footer = NSStackView(views: [apply])
        let stack = NSStackView(views: [heading, scroll, preview, details, row, warning, message, footer])
        if liver {
            follow.target = self
            follow.action = #selector(createAndFollow)
            follow.isEnabled = false
            follow.toolTip = NSLocalizedString("Follow-up requires a known contrast phase and accepted regions fully inside the segment map and scan.", comment: "Masks")
            footer.addArrangedSubview(follow)
            contrast.addItems(withTitles: [
                NSLocalizedString("Phase unknown", comment: "Masks"),
                NSLocalizedString("Unenhanced", comment: "Masks"),
                NSLocalizedString("Arterial phase", comment: "Masks"),
                NSLocalizedString("Portal venous phase", comment: "Masks"),
                NSLocalizedString("Delayed phase", comment: "Masks")
            ])
            contrast.target = self
            contrast.action = #selector(updateActions)
            let prompt = NSTextField(labelWithString: NSLocalizedString("Contrast phase (reader)", comment: "Masks"))
            project.target = self
            project.action = #selector(toggleProjection)
            project.toolTip = NSLocalizedString("Show/Hide 3D points", comment: "")
            stack.insertArrangedSubview(NSStackView(views: [prompt, contrast, project]), at: 5)
        } else if let compression {
            compression.decision.target = self
            compression.decision.action = #selector(changeDecision)
            compression.next.target = self
            compression.next.action = #selector(nextCandidate)
            compression.draft.target = self
            compression.draft.action = #selector(propose)
            stack.insertArrangedSubview(NSStackView(views: [limitation, compression.decision, compression.next]), at: 5)
            footer.addArrangedSubview(compression.draft)
            footer.addArrangedSubview(button(NSLocalizedString("Cancel", comment: ""), #selector(cancelReview)))
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = panel.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 15),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -15),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 600),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            preview.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private var standing: AnatomyReviewStanding {
        guard let viewer, !viewer.windowWillClose(), let masks = ViewerMaskLayers.existing(for: viewer) else { return .ended(.viewerClosed) }
        return AnatomyReviewStanding(source: layer, context: context, shownPhase: Int(viewer.curMovieIndex()),
                                     liveSource: masks.hostLayer(layer.id), liveContext: context.flatMap { masks.hostLayer($0.id) },
                                     isLaid: masks.navigationImages(layer: layer) != nil)
    }

    /// The viewer's layers while the review can work on them.
    private var store: ViewerMaskLayers? {
        guard standing == .current, let viewer else { return nil }
        return ViewerMaskLayers.existing(for: viewer)
    }

    /// The same, once the viewer shows the phase of the review again.
    private func storeInItsPhase() async -> ViewerMaskLayers? {
        while !Task.isCancelled, standing == .suspended { try? await Task.sleep(for: .milliseconds(300)) }
        let masks = store
        if masks != nil { resume() }
        return masks
    }

    /// Follows the viewer out of the phase of the review and back; false once the review has ended.
    private func keepsStanding() -> Bool {
        switch standing {
        case .current: resume()
        case .suspended: suspend()
        case .ended(let reason):
            discard(reason)
            return false
        }
        return true
    }

    /// The layer could not be used as the review needs it: suspended when only
    /// the phase is another, at an end otherwise.
    private func endOutOfStep() {
        if keepsStanding(), heldMessage == nil { discard(.sourceChanged) }
    }

    private func suspend() {
        guard heldMessage == nil else { return }
        heldMessage = message.stringValue
        message.stringValue = String(format: NSLocalizedString("The viewer shows another phase. Go back to phase %ld to continue this review.", comment: "Masks: %ld is the number of the phase"),
                                     layer.key.phase + 1)
        updateEditing()
        if project.state == .on { refreshProjection() }
    }

    private func resume() {
        guard let heldMessage else { return }
        self.heldMessage = nil
        message.stringValue = heldMessage
        // An item chosen as the phase changed has no picture: the slice shown is followed anew.
        currentSlice = nil
        table.reloadData()
        updateEditing()
        compression?.select(selected)
    }

    private func updateEditing() {
        for control in editing { control.isEnabled = heldMessage == nil }
        if heldMessage != nil { compression?.decision.isEnabled = false }
        updateActions()
    }

    /// Ends the review whose source is gone, and says so when corrections go with it.
    private func discard(_ reason: AnatomyReviewStanding.End) {
        guard Self.active[layer.id] === self else { return }
        let hadWork = !history.isEmpty || model?.pieces.contains(where: \.accepted) == true
        close()
        if hadWork { Self.tellDiscarded(reason, layer: layer.name, over: viewer) }
    }

    private static func tellDiscarded(_ reason: AnatomyReviewStanding.End, layer name: String, over viewer: ViewerController?) {
        // Quitting closes the viewers and then waits: an alert would hold it.
        guard !ImageDrawingPause.isOn else { return }
        let title = NSLocalizedString("The mask review was discarded", comment: "Masks")
        let information = switch reason {
        case .viewerClosed:
            String(format: NSLocalizedString("The viewer of “%@” was closed before the reviewed layer was created.", comment: "Masks: %@ is a mask layer"), name)
        case .sourceChanged:
            String(format: NSLocalizedString("“%@”, its map or the images under it changed or were removed. The corrections made in the review no longer apply.", comment: "Masks: %@ is a mask layer"), name)
        }
        if let viewer, !viewer.windowWillClose(), let window = viewer.window {
            alert(title, information).beginSheetModal(for: window, completionHandler: nil)
        } else {
            onMainRunLoop { _ = AnatomyReviewWindow.alert(title, information).runModal() }
        }
    }

    private static func alert(_ title: String, _ information: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = information
        return alert
    }

    private var currentLiverFrames: [MaskSourceSlice]? {
        guard liver, let viewer else { return nil }
        return ViewerMaskLayers.reviewFrames(of: layer, in: viewer)
    }

    private func aligned(_ masks: ViewerMaskLayers) -> Bool {
        if liver, liverFrames != currentLiverFrames { return false }
        guard let laid = masks.navigationImages(layer: layer) else { return false }
        return laid.images.allSatisfy { pix in
            pix.modalityString == "CT" && !pix.isRGB &&
                pix.pixelSpacingX == layer.placement?.columnSpacing && pix.pixelSpacingY == layer.placement?.rowSpacing
        }
    }

    private var unavailable: String {
        NSLocalizedString("Cannot measure this mask. Check the source grid and segmentation.", comment: "Masks")
    }

    private func start() {
        liverFrames = currentLiverFrames
        guard let masks = store, aligned(masks) else { message.stringValue = unavailable; return }
        message.stringValue = NSLocalizedString("Analyzing mask…", comment: "")
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(self?.project.state == .on ? 100 : 300))
                guard !Task.isCancelled, let self else { return }
                guard self.keepsStanding() else { return }
                guard let masks = self.store else { continue }
                if self.job == nil, let compression = self.compression, var model = self.model,
                   compression.numberingChanged {
                    do {
                        try compression.assess(&model, masks: masks)
                        self.model = model
                        self.refresh(self.table.selectedRow)
                    } catch { self.discard(.sourceChanged); return }
                }
                self.followViewer(masks)
                if self.project.state == .on { self.refreshProjection() }
            }
        }
        let worker = Task.detached(priority: .userInitiated) { [layer, label, context] in
            try AnatomyMaskReview(source: layer, label: label, context: context)
        }
        job = Task { [weak self] in
            let outcome = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self else { return }
            let store = await self.storeInItsPhase()
            guard !Task.isCancelled else { return }
            guard let masks = store, self.aligned(masks) else { self.endOutOfStep(); return }
            self.job = nil
            do {
                var model = try outcome.get()
                try self.compression?.assess(&model, masks: masks)
                self.model = model
                self.refresh(model.nextCandidate(after: -1) ?? 0)
            } catch { self.message.stringValue = self.unavailable }
        }
    }

    func windowWillClose(_ notification: Notification) {
        job?.cancel()
        watch?.cancel()
        NotificationCenter.default.removeObserver(self, name: ShownSliceNumber.changed, object: nil)
        projection.removeFromSuperview()
        if Self.active[layer.id] === self { Self.active[layer.id] = nil }
    }

    @objc private func cancelReview() { close() }

    func numberOfRows(in tableView: NSTableView) -> Int { model?.pieces.count ?? 0 }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)))
    }

    private var missingMap: String {
        NSLocalizedString("No segment map", comment: "Hepatic segment territories")
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let model, model.pieces.indices.contains(row) else { return nil }
        let part = model.pieces[row]
        if tableColumn?.identifier.rawValue == "compression", let compression {
            if let reason = part.limitation { return "⚠ " + limitation.itemTitle(at: reason.rawValue) }
            return compression.status(part)
        }
        var values = ["#\(part.id)" + (part.edited ? "*" : "") + (part.accepted ? " ✓" : "")]
        if !liver { values.append(part.level ?? "?") }
        values.append("z " + ShownSliceNumber.text(store?.shownNumber(ofSlice: part.component.representativeIndex / model.plane, of: layer)))
        if liver {
            values.append(number(part.volumeMM3 / 1000) + " mL")
            values.append("Ø " + number(part.equivalentDiameterMM) + " mm")
            switch part.coverage {
            case .unavailable: values.append("⚠ " + missingMap)
            case .outside: values.append("⚠ " + NSLocalizedString("Outside segment map", comment: "Masks"))
            case .partial:
                if let mapped = part.mappedMM3 {
                    values.append("⚠ " + NSLocalizedString("Overlap", comment: "Masks") +
                                  " " + number(mapped * 100 / part.volumeMM3) + "%")
                }
            case .contained: break
            }
        } else if let profile = part.vertebra, part.limitation == nil {
            let h = profile.heights
            values.append([h.x, h.y, h.z].map(number).joined(separator: " / ") + " mm")
        } else { values.append(NSLocalizedString("Not measurable", comment: "Masks")) }
        if liver && part.touchesBoundary { values.append("⚠ " + NSLocalizedString("Partial coverage", comment: "Masks")) }
        return values.joined(separator: "    ")
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !changing { selectPart() }
    }

    private func refresh(_ row: Int) {
        guard let model else { return }
        changing = true
        table.reloadData()
        let i = max(0, min(row, model.pieces.count - 1))
        if !model.pieces.isEmpty { table.selectRowIndexes([i], byExtendingSelection: false); table.scrollRowToVisible(i) }
        changing = false
        updateActions()
        var totals = ["\(model.pieces.count)", "✓ \(model.pieces.filter(\.accepted).count)"]
        if let compression { totals.append(compression.totals(model)) }
        if liver {
            totals.append(NSLocalizedString("Candidate masks", comment: "Masks") + " " + number(model.unionMM3 / 1000) + " mL")
            if let overlap = model.mappedUnionMM3 {
                totals.append(NSLocalizedString("Overlap", comment: "Masks") + " " + number(overlap / 1000) + " mL")
            } else { totals.append("⚠ " + missingMap) }
        }
        message.stringValue = model.pieces.isEmpty ? NSLocalizedString("No components in this mask.", comment: "Masks")
            : totals.joined(separator: " · ")
        selectPart()
    }

    private var selected: AnatomyMaskReview.Piece? {
        guard let model, model.pieces.indices.contains(table.selectedRow) else { return nil }
        return model.pieces[table.selectedRow]
    }

    private func selectPart(onViewerSlice: Int? = nil) {
        if project.state == .on { refreshProjection() }
        compression?.select(selected)
        guard let model, let piece = selected else {
            details.stringValue = ""
            axial.clear()
            sagittal.clear()
            return
        }
        level.selectItem(withTitle: piece.level ?? "?")
        if !liver { limitation.selectItem(at: piece.limitation?.rawValue ?? 0) }
        let names = liver ? AnatomyMaskReview.segments : AnatomyMaskReview.levels
        var fragments = (names + ["?"]).compactMap { name -> String? in
            guard let mm3 = piece.distributionMM3[name] else { return nil }
            let key = name == "?" ? NSLocalizedString("Unassigned", comment: "Masks") : name
            return "\(key)  \(number(mm3)) mm³ (\(number(100 * mm3 / piece.volumeMM3))%)"
        }
        if let v = piece.vertebra, piece.limitation == nil {
            fragments.append("A/P \(number(v.anteriorToPosterior))  M/P \(number(v.middleToPosterior))  Δ ≤ \(number(v.spread.max())) mm")
        }
        details.stringValue = fragments.joined(separator: " · ")
        details.toolTip = details.stringValue
        if let onViewerSlice {
            render(piece, at: onViewerSlice)
            return
        }
        let i = piece.component.representativeIndex
        let w = layer.volume.columns
        let z = i / model.plane
        guard hostPanel.locate(layer: layer, column: i % w, row: i % model.plane / w, slice: z) else {
            endOutOfStep()
            return
        }
        currentSlice = z
        render(piece, at: z)
    }

    @objc private func toggleProjection() {
        if project.state == .on {
            for other in Self.active.values where other !== self && other.viewer === viewer {
                other.project.state = .off
                other.projection.removeFromSuperview()
            }
        }
        refreshProjection()
    }

    /// Display temporary navigation points in the same patient's world
    /// coordinates as the rendered mask. Never create a persistent point ROI.
    private func refreshProjection() {
        guard liver, project.state == .on, window?.isVisible == true, let model, job == nil,
              let viewer, let masks = store, !masks.masksHidden,
              let live = masks.hostLayer(layer.id), live.isVisible, live.palette.colour(of: label.value).last != 0,
              let images = viewer.pixList(layer.key.phase), masks.navigationImages(layer: layer) != nil,
              let vr = NSApp.windows.lazy.compactMap({ window -> VRView? in
                  guard window.isVisible, let controller = window.windowController as? VRController,
                        !controller.windowWillClose(), controller.viewer() === viewer,
                        Int(controller.curMovieIndex()) == self.layer.key.phase, controller.curPixList() === images,
                        let view = controller.volumeView, view.window === window, view.horosCanDrawFrame,
                        view.horos_vtkIfAny != nil, view.horosStereoMode() == 0, !view.horosHasBlendingVolume,
                        view.horosVTKScene(fused: false).hasCamera else { return nil }
                  return view
              }).first else {
            projection.removeFromSuperview()
            return
        }
        let w = layer.volume.columns
        let targets = model.pieces.compactMap { piece -> LiverReviewProjection.Point? in
            let i = piece.component.representativeIndex, z = i / model.plane
            return layer.patientPosition(column: i % w, row: i % model.plane / w, slice: z).map { .init(id: piece.id, position: $0) }
        }
        projection.show(in: vr, targets: targets, selected: selected?.id) { [weak self] view, point, id in
            guard let self else { return }
            self.refreshProjection()
            guard self.projection.superview === view, self.projection.singleHit(at: point) == id,
                  let masks = self.store, self.aligned(masks),
                  let row = self.model?.pieces.firstIndex(where: { $0.id == id }) else { return }
            self.changing = true
            self.table.selectRowIndexes([row], byExtendingSelection: false)
            self.table.scrollRowToVisible(row)
            self.changing = false
            self.selectPart()
        }
    }

    /// The slice of the mask on the viewer's image, wherever the stack has it.
    private func sliceShown(_ masks: ViewerMaskLayers) -> Int? {
        guard let index = viewer?.imageView()?.curImage else { return nil }
        return masks.navigationImages(layer: layer)?.slice(at: index)
    }

    private func followViewer(_ masks: ViewerMaskLayers) {
        guard let model, let z = sliceShown(masks), z != currentSlice else { return }
        currentSlice = z
        let matches = model.pieces.indices.filter { i in model.pieces[i].component.indices.contains { $0 / model.plane == z } }
        if matches.count == 1, let first = matches.first, first != table.selectedRow {
            changing = true
            table.selectRowIndexes([first], byExtendingSelection: false)
            table.scrollRowToVisible(first)
            changing = false
            selectPart(onViewerSlice: z)
        } else if let selected { render(selected, at: z) }
    }

    private func revise(_ edit: AnatomyMaskReview.Edit) {
        guard let previous = model, let part = selected, job == nil, let masks = store else { return }
        do {
            var edited = previous
            try edited.revise(part.id, edit)
            try compression?.assess(&edited, masks: masks)
            history.append(previous)
            if history.count > 8 { history.removeFirst() }
            model = edited
            refresh(edited.pieces.firstIndex { $0.id == part.id } ?? table.selectedRow)
        } catch { compression?.select(selected); NSSound.beep() }
    }

    @objc private func changeDecision() { revise(.reviewCompression(compression?.choice)) }

    @objc private func nextCandidate() {
        guard let row = model?.nextCandidate(after: table.selectedRow) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func propose() {
        guard let compression, let model, job == nil, !compression.numberingChanged, let masks = store else { return }
        let opened = compression.present(model, masks: masks, valid: { [weak self] in
            guard let self, self.window?.isVisible == true, self.job == nil, let masks = self.store,
                  self.compression?.numberingChanged == false else { return false }
            return self.aligned(masks)
        }, finished: { [weak self] _ in self?.updateActions() })
        if !opened {
            message.stringValue = NSLocalizedString("Insertion declined. Check the study and reopen the preview.", comment: "")
        }
        updateActions()
    }

    @objc private func approve() { if let selected { revise(.accept(!selected.accepted)) } }
    @objc private func changeLimitation() {
        revise(.limitation(AnatomyMaskReview.Limitation(rawValue: limitation.indexOfSelectedItem)))
    }
    @objc private func drop() { revise(.remove) }
    @objc private func changeLevel() {
        guard let name = level.titleOfSelectedItem else { return }
        revise(.level(name))
        level.selectItem(withTitle: selected?.level ?? "?")
    }
    @objc private func mergeSelected() {
        guard let model, table.selectedRowIndexes.count == 2, let selected,
              let other = table.selectedRowIndexes.first(where: { model.pieces[$0].id != selected.id }) else {
            NSSound.beep()
            return
        }
        revise(.merge(model.pieces[other].id))
    }
    @objc private func revert() {
        guard job == nil, var last = history.last, let masks = store else { return }
        do { try compression?.assess(&last, masks: masks) } catch { return }
        history.removeLast()
        model = last
        refresh(table.selectedRow)
    }

    private func draw(_ x: Int, _ y: Int) {
        guard let z = currentSlice, let model, let masks = store, sliceShown(masks) == z else { return }
        let width = layer.volume.columns, height = layer.volume.rows
        switch tools.indexOfSelectedItem {
        case 0:
            let i = z * model.plane + y * width + x
            if let row = model.pieces.firstIndex(where: { $0.component.indices.contains(i) }) {
                table.selectRowIndexes([row], byExtendingSelection: false)
            }
        case 1, 2:
            var paint = Set<Int>()
            for dy in -2...2 where (0..<height).contains(y + dy) {
                for dx in -2...2 where dx * dx + dy * dy <= 4 && (0..<width).contains(x + dx) {
                    paint.insert(z * model.plane + (y + dy) * width + x + dx)
                }
            }
            revise(.paint(indices: paint, adding: tools.indexOfSelectedItem == 1))
        case 3: revise(.splitAtColumn(x))
        default: break
        }
    }

    private func render(_ part: AnatomyMaskReview.Piece, at slice: Int) {
        axial.clear()
        sagittal.clear()
        guard let view = viewer?.imageView(), let model, let laid = store?.navigationImages(layer: layer),
              let (frame, pixels) = ViewerMaskLayers.samples(of: laid.images[slice], layer: layer) else { return }
        let window = max(view.curWW, 1)
        let low = view.curWL - window / 2
        func shade(_ value: Float) -> UInt8 {
            guard value.isFinite else { return 0 }
            return UInt8(clamping: Int(min(255, max(0, (value - low) / window * 255))))
        }
        let w = layer.volume.columns, h = layer.volume.rows, n = model.plane
        let here = part.component.representativeIndex
        let middleX = here % w, middleY = here % n / w
        let width = min(w, 256), height = min(h, 256)
        let x0 = min(max(0, middleX - width / 2), w - width)
        let y0 = min(max(0, middleY - height / 2), h - height)
        let indices = Set(part.component.indices)
        axial.paint(width: width, height: height, x0: x0, y0: y0,
                    aspect: frame.pixelSpacingX / frame.pixelSpacingY) { x, y in
            let i = (y + y0) * w + x + x0, gray = shade(pixels[i])
            return indices.contains(slice * n + i) ? (gray / 2, 160 + gray / 3, 130 + gray / 3) : (gray, gray, gray)
        }
        guard let v = part.vertebra, part.limitation == nil else { return }
        let plane = v.plane
        var data = [UInt8](repeating: 0, count: v.indices.count)
        // Retain no image pointers. Access the matching source slices one at
        // a time, without assuming that the data is resident.
        let positions = Dictionary(grouping: v.indices.indices.filter { v.indices[$0] >= 0 }) { v.indices[$0] / n }
        for (z, indices) in positions {
            guard let (_, buffer) = ViewerMaskLayers.samples(of: laid.images[z], layer: layer) else { return }
            for j in indices { data[j] = shade(buffer[v.indices[j] % n]) }
        }
        var marker = Set<Int>()
        for line in v.lines {
            let x = Int(simd_dot(line.superior - plane.origin, plane.rowDirection) / plane.columnSpacing + 0.5)
            let start = Int(simd_dot(line.superior - plane.origin, plane.columnDirection) / plane.rowSpacing + 0.5)
            let stop = Int(simd_dot(line.inferior - plane.origin, plane.columnDirection) / plane.rowSpacing + 0.5)
            for y in start..<stop { marker.insert(y * plane.width + x) }
        }
        sagittal.paint(width: plane.width, height: plane.height, x0: 0, y0: 0) { x, y in
            let i = y * plane.width + x, gray = data[i]
            if marker.contains(i) { return (255, 194, 26) }
            if indices.contains(v.indices[i]) { return (gray / 2, 160 + gray / 3, 130 + gray / 3) }
            return (gray, gray, gray)
        }
    }

    private var selectedContrast: AnatomyContrast {
        let values = AnatomyContrast.allCases
        return values.indices.contains(contrast.indexOfSelectedItem) ? values[contrast.indexOfSelectedItem] : .unknown
    }

    @objc private func updateActions() {
        let accepted = model?.pieces.filter(\.accepted) ?? []
        let busy = job != nil || heldMessage != nil
        if let model { compression?.update(model, busy: busy) }
        contrast.isEnabled = !busy
        apply.isEnabled = !busy && !accepted.isEmpty
        follow.isEnabled = apply.isEnabled && liver && selectedContrast != .unknown &&
            accepted.allSatisfy { !$0.touchesBoundary && $0.coverage == .contained }
    }

    /// Says that the viewer holds as many layers as it can; nil while it has
    /// room for the reviewed one. The masks under review have to stay: the
    /// review closes, and its corrections go, with either of them.
    private func noRoom(in masks: ViewerMaskLayers) -> String? {
        guard masks.hostLayers.count >= MaskLayerStore.maximumLayers else { return nil }
        return String(format: NSLocalizedString("A viewer shows at most %ld mask layers. Remove one that this review does not use, then create the reviewed layer.", comment: "Masks: %ld is the most mask layers a viewer holds"),
                      MaskLayerStore.maximumLayers)
    }

    @objc private func createLayer() { create(followUp: false) }
    @objc private func createAndFollow() { create(followUp: true) }

    private func create(followUp: Bool) {
        guard let model, job == nil, let store, aligned(store), compression?.numberingChanged != true else { return }
        if followUp && !follow.isEnabled { return }
        if let full = noRoom(in: store) { message.stringValue = full; return }
        apply.isEnabled = false
        follow.isEnabled = false
        contrast.isEnabled = false
        let phase = selectedContrast
        let frames = liverFrames
        let worker = Task.detached(priority: .userInitiated) { try model.output(contrast: phase, frames: frames) }
        job = Task { [weak self] in
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard let self else { return }
            let store = await self.storeInItsPhase()
            guard !Task.isCancelled else { return }
            guard let masks = store, self.aligned(masks) else { self.endOutOfStep(); return }
            self.job = nil
            do {
                guard self.compression?.numberingChanged != true else { throw AnatomyMaskReview.Failure.incompatible }
                let (volume, record) = try result.get()
                let voxels = try IsiXLabelVolume(columns: volume.columns, rows: volume.rows, slices: volume.slices,
                    storage: volume.bytesPerLabel == 1 ? .uint8(volume.storage.data) : .uint16(volume.storage.data))
                let labels = model.pieces.filter(\.accepted).enumerated().map { index, item in
                    let name = (self.liver ? "Liver lesion" : "Vertebral body " + (item.level ?? "?")) +
                        " #\(item.id)" + (item.edited ? " (edited)" : "")
                    return IsiXMaskLabel(value: index + 1, name: name, color: .init(red: 0.15, green: 0.83, blue: 0.7),
                                         category: self.label.category.map { .init(value: $0.value, scheme: $0.scheme, meaning: $0.meaning) },
                                         type: self.label.type.map { .init(value: $0.value, scheme: $0.scheme, meaning: $0.meaning) })
                }
                let name = NSLocalizedString("Reviewed", comment: "Masks") + " · " + self.layer.name
                let added = try masks.add(.init(name: name, labels: labels, volume: voxels, phase: self.layer.key.phase),
                                          review: record, of: self.layer)
                let viewer = self.viewer
                self.close()
                if followUp, let viewer { ViewerLesionFollowUp.present(viewer, preferredLayer: added.id.rawValue) }
            } catch {
                self.updateActions()
                // Another layer may have come in the meantime.
                self.message.stringValue = self.noRoom(in: masks)
                    ?? NSLocalizedString("Could not create the reviewed layer.", comment: "Masks")
            }
        }
    }
}

/// Navigation handles only. Unmarked pixels, overlapping targets and
/// modified gestures remain available to the volume viewer's own tools.
@MainActor private final class LiverReviewProjection: NSView {
    struct Point {
        let id: Int
        let position: SIMD3<Double>
    }
    private var centers = [Int: NSPoint]()
    private var highlighted: Int?
    private var choose: ((VRView, NSPoint, Int) -> Void)?

    func show(in view: VRView, targets: [Point], selected: Int?,
              choose: @escaping (VRView, NSPoint, Int) -> Void) {
        guard let vtk = view.horos_vtkIfAny else { removeFromSuperview(); return }
        let factor = Double(view.factor())
        guard factor.isFinite, factor > 0, !view.bounds.isEmpty else { removeFromSuperview(); return }
        if superview !== view {
            removeFromSuperview()
            frame = view.bounds
            view.addSubview(self)
        }
        self.choose = choose
        if frame != view.bounds { frame = view.bounds }
        var next = [Int: NSPoint]()
        var display = [Double](repeating: 0, count: 3)
        for target in targets {
            let p = target.position * factor
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { continue }
            display[2] = .nan
            vtk.displayPoint(ofWorldX: p.x, y: p.y, z: p.z, w: 1, into: &display)
            guard display.allSatisfy(\.isFinite), (0...1).contains(display[2]) else { continue }
            let center = convert(view.convertFromBacking(NSPoint(x: display[0], y: display[1])), from: view)
            if bounds.contains(center) { next[target.id] = center }
        }
        if centers != next || selected != highlighted {
            centers = next
            highlighted = selected
            needsDisplay = true
        }
    }

    func singleHit(at point: NSPoint) -> Int? {
        let hits = centers.filter { hypot($0.value.x - point.x, $0.value.y - point.y) <= 10 }
        return hits.count == 1 ? hits.first?.key : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
              event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty,
              singleHit(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let view = superview as? VRView, let id = singleHit(at: point) { choose?(view, point, id) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (id, center) in centers {
            let color = id == highlighted ? NSColor.systemYellow : NSColor.systemTeal
            let circle = NSBezierPath(ovalIn: NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18))
            NSColor.black.setStroke()
            circle.lineWidth = 4
            circle.stroke()
            color.setStroke()
            circle.lineWidth = 2
            circle.stroke()
            ("#\(id)" as NSString).draw(at: NSPoint(x: center.x + 12, y: center.y - 6),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: color,
                                 .backgroundColor: NSColor.black.withAlphaComponent(0.8)])
        }
    }
}

/// The brush is limited to the axial preview. It changes a copy of the
/// selected component, never the source pixels or the original segmentation.
@MainActor
final class AnatomyPreview: NSView {
    var edit: ((Int, Int) -> Void)?
    private var bitmap: NSBitmapImageRep?
    private var originX = 0, originY = 0
    private var aspect: CGFloat = 1
    override var isFlipped: Bool { true }

    var snapshot: NSImage? {
        guard let bitmap else { return nil }
        let size = NSSize(width: CGFloat(bitmap.pixelsWide) * aspect, height: CGFloat(bitmap.pixelsHigh))
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    func clear() {
        bitmap = nil
        needsDisplay = true
    }

    func paint(width: Int, height: Int, x0: Int, y0: Int, aspect: CGFloat = 1,
               pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        guard aspect > 0, aspect.isFinite else { return }
        self.aspect = aspect
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4, bitsPerPixel: 32), let data = rep.bitmapData else { return }
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, rgb = pixel(x, y)
                data[i] = rgb.0
                data[i + 1] = rgb.1
                data[i + 2] = rgb.2
                data[i + 3] = 255
            }
        }
        originX = x0
        originY = y0
        bitmap = rep
        needsDisplay = true
    }

    private func destination(_ rep: NSBitmapImageRep) -> NSRect {
        let s = min(bounds.width / (CGFloat(rep.pixelsWide) * aspect), bounds.height / CGFloat(rep.pixelsHigh))
        let w = s * CGFloat(rep.pixelsWide) * aspect, h = s * CGFloat(rep.pixelsHigh)
        return NSRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        if let bitmap {
            bitmap.draw(in: destination(bitmap), from: NSRect(origin: .zero, size: bitmap.size),
                        operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let bitmap, let edit else { return }
        let point = convert(event.locationInWindow, from: nil), rect = destination(bitmap)
        guard rect.contains(point), rect.width > 0, rect.height > 0 else { return }
        let x = Int((point.x - rect.minX) / rect.width * CGFloat(bitmap.pixelsWide))
        let y = Int((point.y - rect.minY) / rect.height * CGFloat(bitmap.pixelsHigh))
        guard x < bitmap.pixelsWide, y < bitmap.pixelsHigh else { return }
        edit(originX + x, originY + y)
    }
}
