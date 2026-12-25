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
import IsiXROI
import IsiXSegmentation

/// Uses only the viewer's local, labelled mask layers. The suggestion remains a
/// transient annotation until the user explicitly applies it to the measurement.
@MainActor final class MSKSpineSuggestions: NSObject {
    private typealias Spine = MSKSpineLandmarks
    private struct Choice: Equatable {
        let layerID: UUID
        let target: Spine.Target
    }
    private struct Source: Equatable {
        let choice: Choice
        let key: MaskVolumeKey
        let revision: Int
        let placement: MaskPlacement?
        let selection: SpineLevels.LandmarkSelection
        let images: [ObjectIdentifier]
    }
    private struct Preview {
        let source: Source
        /// The slice of the layer, which `stackIndex(of:)` finds in the stack.
        let slice: Int
        var points: [NSPoint]
    }

    private static weak var active: MSKSpineSuggestions?
    static func cancelInactiveRequests(keeping viewer: ViewerController) {
        if active?.viewer !== viewer { active?.cancel() }
    }

    static func levelsChanged(for layer: MaskLayer) {
        guard let active, active.selected?.layerID == layer.id else { return }
        active.cancel()
        active.refreshChoices()
    }

    private weak var viewer: ViewerController?
    typealias Apply = (String, [(slice: Int, point: NSPoint)], _ replacing: Bool) -> Bool
    private let apply: Apply
    private var measurement = ""
    private var hasManualPoints = false
    private var choices = [Choice]()
    private var request: Task<Void, Never>?
    private var preview: Preview?
    private var generation = 0
    private let level = NSPopUpButton()
    private let suggestButton = NSButton()
    private let discardButton = NSButton()
    private let point = NSPopUpButton()
    private let nudge = NSStackView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let stack = NSStackView()
    var view: NSView { stack }
    var onReviewChange: ((Bool) -> Void)?

    init(viewer: ViewerController, apply: @escaping Apply) {
        self.viewer = viewer
        self.apply = apply
        super.init()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        level.identifier = .init("MSK.spineLevel")
        point.identifier = .init("MSK.spinePoint")
        suggestButton.identifier = .init("MSK.spineSuggest")
        discardButton.identifier = .init("MSK.spineDiscard")
        message.identifier = .init("MSK.spineMessage")
        level.setAccessibilityLabel(NSLocalizedString("Level", comment: ""))
        level.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        level.setContentHuggingPriority(.defaultLow, for: .horizontal)
        level.target = self
        level.action = #selector(changedLevel)
        suggestButton.target = self
        suggestButton.action = #selector(suggestOrAccept)
        discardButton.target = self
        discardButton.action = #selector(discard)
        let actions = NSStackView(views: [level, suggestButton, discardButton])
        actions.spacing = 4
        stack.addArrangedSubview(actions)
        point.setAccessibilityLabel(NSLocalizedString("Landmark", comment: ""))
        point.target = self
        point.action = #selector(changePoint)
        nudge.addArrangedSubview(point)
        let directions = [NSLocalizedString("Left", comment: ""), NSLocalizedString("Right", comment: ""),
                          NSLocalizedString("Up", comment: ""), NSLocalizedString("Down", comment: "")]
        for (i, symbol) in ["←", "→", "↑", "↓"].enumerated() {
            let button = NSButton(title: symbol, target: self, action: #selector(movePoint(_:)))
            button.identifier = .init("MSK.spineMove\(i)")
            button.tag = i
            button.controlSize = .small
            button.setAccessibilityLabel(directions[i])
            button.toolTip = directions[i]
            nudge.addArrangedSubview(button)
        }
        stack.addArrangedSubview(nudge)
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.textColor = .secondaryLabelColor
        stack.addArrangedSubview(message)
        actions.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        message.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshChoices), name: NSPopUpButton.willPopUpNotification, object: level)
        center.addObserver(self, selector: #selector(viewerClosed), name: .OsirixCloseViewer, object: viewer)
        center.addObserver(self, selector: #selector(windowActivated(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
        center.addObserver(self, selector: #selector(draw(_:)), name: .HorosDrawObjectsCanvas, object: nil)
        cancel()
    }

    func update(protocolID: String, hasManualPoints: Bool) {
        let changed = protocolID != measurement
        measurement = protocolID
        self.hasManualPoints = hasManualPoints
        stack.isHidden = !Spine.supports(protocolID)
        if changed {
            cancel()
            if !stack.isHidden { refreshChoices() }
        }
        updateControls()
    }

    func cancel() {
        generation &+= 1
        request?.cancel()
        request = nil
        if preview != nil { viewer?.imageView()?.needsDisplay = true }
        preview = nil
        if Self.active === self { Self.active = nil }
        message.stringValue = ""
        updateControls()
    }

    private func updateControls() {
        nudge.isHidden = preview == nil
        message.isHidden = message.stringValue.isEmpty
        let reviewing = preview != nil || request != nil
        let wasReviewing = !discardButton.isHidden
        discardButton.isHidden = !reviewing
        discardButton.title = request != nil ? NSLocalizedString("Cancel", comment: "") : NSLocalizedString("Discard", comment: "")
        suggestButton.isEnabled = request == nil
        if preview == nil {
            suggestButton.title = NSLocalizedString("Suggest from mask", comment: "MSK spine")
        } else {
            suggestButton.title = hasManualPoints ? NSLocalizedString("Replace points", comment: "MSK spine")
                : NSLocalizedString("Accept", comment: "")
        }
        if wasReviewing != reviewing { onReviewChange?(reviewing) }
    }

    @objc private func viewerClosed() { cancel() }
    @objc private func windowActivated(_ notification: Notification) {
        guard Self.active === self, let window = notification.object as? NSWindow,
              let other = window.windowController as? ViewerController, other !== viewer else { return }
        cancel()
    }

    @objc private func discard() { cancel() }
    @objc private func changedLevel() { cancel() }
    @objc private func changePoint() { viewer?.imageView()?.needsDisplay = true }

    private var selected: Choice? {
        choices.indices.contains(level.indexOfSelectedItem) ? choices[level.indexOfSelectedItem] : nil
    }

    private func selection(for layer: MaskLayer) -> SpineLevels.LandmarkSelection {
        .init(layer: layer, review: SpineLevelsWindow.activeLevels(for: layer))
    }

    @objc private func refreshChoices() {
        let previous = selected
        choices = []
        level.removeAllItems()
        if let viewer, let layers = ViewerMaskLayers.existing(for: viewer)?.hostLayers {
            let phase = Int(viewer.curMovieIndex())
            for (index, layer) in layers.enumerated() where layer.key.phase == phase {
                let names = selection(for: layer).names
                for target in Spine.targets(for: measurement, levels: Set(names.values)) {
                    let suffix = layers.count == 1 ? "" : " · \(index + 1) " + layer.name
                    level.addItem(withTitle: target.title + suffix)
                    choices.append(Choice(layerID: layer.id, target: target))
                }
            }
        }
        if let previous, let index = choices.firstIndex(of: previous) {
            level.selectItem(at: index)
        } else {
            if previous != nil { cancel() }
            if choices.isEmpty { level.addItem(withTitle: NSLocalizedString("Level", comment: "")) }
            else if let index = choices.firstIndex(where: { $0.target.title == "L4–L5" }) { level.selectItem(at: index) }
        }
    }

    /// Check every image against the registered orientation, position, phase,
    /// dimensions and spacing, even when the replacement stack has the same size.
    /// The images are in the order of the layer's slices, wherever the stack
    /// has them now: `indices`.
    private func snapshot(_ choice: Choice) -> (source: Source, layer: MaskLayer, indices: [Int])? {
        guard let viewer, !viewer.windowWillClose(), let masks = ViewerMaskLayers.existing(for: viewer),
              let layer = masks.hostLayer(choice.layerID), let grid = layer.grid,
              choice.target.measurement == measurement, !layer.key.frameOfReferenceUID.isEmpty,
              let laid = masks.navigationImages(layer: layer), laid.images.allSatisfy({ pix in
                  pix.isOriginDefined && pix.frameofReferenceUID == layer.key.frameOfReferenceUID &&
                      abs(pix.pixelSpacingX - grid.columnSpacing) <= 0.0001 && abs(pix.pixelSpacingY - grid.rowSpacing) <= 0.0001
              }) else { return nil }
        return (Source(choice: choice, key: layer.key, revision: layer.voxelRevision, placement: layer.placement,
                       selection: selection(for: layer), images: laid.images.map { ObjectIdentifier($0) }), layer, laid.indices)
    }

    private func refuse() {
        cancel()
        message.stringValue = NSLocalizedString("Check the sagittal mask and level, or place points manually.", comment: "MSK spine")
        updateControls()
    }

    @objc private func suggestOrAccept() {
        if let preview {
            guard let index = stackIndex(of: preview), let viewer, viewer.imageView()?.curImage == index else {
                refuse()
                return
            }
            cancel()
            if !apply(measurement, preview.points.map { (index, $0) }, hasManualPoints) { refuse() }
            return
        }
        cancel()
        let previous = selected
        refreshChoices()
        guard let choice = selected, previous == nil || previous == choice,
              let (source, layer, _) = snapshot(choice) else { refuse(); return }
        Self.active?.cancel()
        Self.active = self
        let serial = generation
        let selection = source.selection
        let task = Task.detached(priority: .userInitiated) {
            guard let mask = try selection.mask(for: layer) else { throw Spine.Failure.insufficientMask }
            return try Spine.suggest(choice.target, in: mask)
        }
        request = Task { [weak self] in
            let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
            guard let self, !Task.isCancelled, self.generation == serial else { return }
            self.request = nil
            guard case .success(let suggestion) = result else { self.refuse(); return }
            self.show(suggestion, from: source)
        }
        message.stringValue = NSLocalizedString("Analyzing mask…", comment: "")
        updateControls()
    }

    /// Where the viewer's stack has the image of the suggestion; nil when it
    /// is no longer good.
    private func stackIndex(of pending: Preview) -> Int? {
        guard Self.active === self, selected == pending.source.choice, let now = snapshot(pending.source.choice),
              now.source == pending.source, now.indices.indices.contains(pending.slice) else { return nil }
        return now.indices[pending.slice]
    }

    private func show(_ suggestion: Spine, from source: Source) {
        let pending = Preview(source: source, slice: suggestion.slice,
                              points: suggestion.points.map { NSPoint(x: $0.x, y: $0.y) })
        guard let index = stackIndex(of: pending), let viewer, let image = viewer.imageView() else { refuse(); return }
        viewer.setImageIndex(image.flippedData ? source.images.count - 1 - index : index)
        guard stackIndex(of: pending) == index, viewer.imageView()?.curImage == index else { refuse(); return }
        preview = pending
        point.removeAllItems()
        point.addItems(withTitles: pending.points.indices.map { Self.letters[$0] })
        message.stringValue = NSLocalizedString("Review the suggested points before accepting.", comment: "MSK spine")
        updateControls()
        viewer.imageView()?.needsDisplay = true
    }

    private static let letters = ["A", "B", "C", "D"]
    @objc private func movePoint(_ sender: NSButton) {
        let i = point.indexOfSelectedItem
        guard let pending = preview, let index = stackIndex(of: pending), pending.points.indices.contains(i),
              let view = viewer?.imageView(), view.curImage == index, let pix = view.curDCM else { refuse(); return }
        var p = pending.points[i]
        switch sender.tag {
        case 0: p.x -= 1
        case 1: p.x += 1
        case 2: p.y -= 1
        case 3: p.y += 1
        default: return
        }
        guard p.x >= 0, p.y >= 0, p.x < CGFloat(pix.pwidth), p.y < CGFloat(pix.pheight) else { return }
        preview?.points[i] = p
        view.needsDisplay = true
    }

    @objc private func draw(_ note: Notification) {
        guard Thread.isMainThread, let pending = preview, let viewer, let view = note.object as? DCMView,
              view === viewer.imageView(), view.stringID == nil, let pix = view.curDCM,
              ObjectIdentifier(pix) == pending.source.images[pending.slice],
              let masks = ViewerMaskLayers.existing(for: viewer), let layer = masks.hostLayer(pending.source.choice.layerID),
              layer.voxelRevision == pending.source.revision, layer.key == pending.source.key,
              masks.navigationImages(layer: layer)?.images[pending.slice] === pix,
              let canvas = ROICanvas.current, let zoom = (note.userInfo?["scaleValue"] as? NSNumber)?.doubleValue else { return }
        let scale = view.window?.backingScaleFactor ?? 1
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let overlay = AnnotationOverlay.overlay(for: view)
        for (i, p) in pending.points.enumerated() {
            let x = (p.x - CGFloat(pix.pwidth) * 0.5) * zoom
            let y = (p.y - CGFloat(pix.pheight) * 0.5) * zoom
            let anchor = canvas.devicePoint(x: x, y: y)
            let color: NSColor = point.indexOfSelectedItem == i ? .yellow : .cyan
            guard let cross = view.horosLabelText("+", font: font),
                  let text = view.horosLabelText(Self.letters[i], font: font) else { continue }
            overlay.add(text: cross, x: anchor.x - CGFloat(cross.pixelWidth) * 0.5,
                        y: anchor.y - CGFloat(cross.pixelHeight) * 0.5, textColor: color, shadowColor: .black)
            overlay.add(text: text, x: anchor.x + 6 * scale, y: anchor.y - CGFloat(text.pixelHeight),
                        textColor: color, shadowColor: .black)
        }
    }
}
