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

extension ViewerMasksPanel {
    func addSpineLevels(to menu: NSMenu, layer: MaskLayer) {
        guard layer.labels.contains(where: { SpineLevels.level($0) != nil }) else { return }
        menu.addItem(withTitle: NSLocalizedString("Vertebral levels…", comment: "Masks"),
                     action: #selector(showSpineLevels), keyEquivalent: "").target = self
    }

    @objc private func showSpineLevels() {
        guard let layer = selectedLayer, let viewer else { return }
        SpineLevelsWindow.open(layer: layer, viewer: viewer, host: self)
    }
}

/// Only one numbering source at a time, even with several related series
/// displayed side by side. The layer remains the immutable original.
@MainActor
final class SpineLevelsWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var current: SpineLevelsWindow?

    static func activeLevels(for source: MaskLayer) -> SpineLevels? {
        guard let current, current.valid, current.layer.id == source.id else { return nil }
        return current.model
    }
    private let layer: MaskLayer
    private weak var viewer: ViewerController?
    private weak var host: ViewerMasksPanel?
    private var model: SpineLevels?
    private var history = [SpineLevels]()
    private var cache = [MaskSamplingPlane: [SpineLevels.Marker]]()
    private var job: Task<Void, Never>?
    private let table = NSTableView()
    private let level = NSPopUpButton()
    private let hidden = NSButton(checkboxWithTitle: NSLocalizedString("Hide", comment: ""), target: nil, action: nil)
    private let undoButton = NSButton(title: NSLocalizedString("Undo", comment: ""), target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")

    static func open(layer: MaskLayer, viewer: ViewerController, host: ViewerMasksPanel) {
        if let current, current.layer.id == layer.id && current.valid {
            current.showWindow(nil)
            return
        }
        current?.close()
        let made = SpineLevelsWindow(layer: layer, viewer: viewer, host: host)
        current = made
        made.showWindow(nil)
        made.start()
    }

    private init(layer: MaskLayer, viewer: ViewerController, host: ViewerMasksPanel) {
        self.layer = layer
        self.viewer = viewer
        self.host = host
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 416, height: 420),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = NSLocalizedString("Vertebral levels", comment: "Masks") + " · " + layer.name
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.delegate = self
        let titles = [NSLocalizedString("Original", comment: ""), NSLocalizedString("Level", comment: ""),
                      NSLocalizedString("Disc interval", comment: "Masks")]
        for (i, title) in titles.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = title
            column.width = 120
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(locate)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        level.addItems(withTitles: ["?"] + SpineLevels.names)
        level.target = self
        level.action = #selector(revise)
        hidden.target = self
        hidden.action = #selector(revise)
        undoButton.target = self
        undoButton.action = #selector(revert)
        let controls = NSStackView(views: [level, hidden, undoButton])
        let stack = NSStackView(views: [scroll, controls, message])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        let content = panel.contentView!
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 112),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        panel.center()
        setControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    private var valid: Bool {
        guard let viewer, let source = ViewerMaskLayers.existing(for: viewer)?.hostLayer(layer.id) else { return false }
        return source.voxelRevision == layer.voxelRevision && source.key == layer.key &&
            source.labels.map(SpineLevels.level) == layer.labels.map(SpineLevels.level)
    }

    private func start() {
        message.stringValue = NSLocalizedString("Analyzing mask…", comment: "")
        let work = Task.detached(priority: .userInitiated) { [layer] in try SpineLevels(layer: layer) }
        job = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            guard self.valid else { self.close(); return }
            guard let model = try? result.get() else {
                self.message.stringValue = NSLocalizedString("Cannot measure this mask. Check the source grid and segmentation.", comment: "")
                return
            }
            self.model = model
            self.message.stringValue = NSLocalizedString("Only identified levels are shown. ? means uncertain. Double-click to locate.", comment: "Masks")
            NotificationCenter.default.addObserver(self, selector: #selector(self.draw(_:)), name: .HorosDrawObjectsCanvas, object: nil)
            self.refresh(0)
        }
    }

    static func invalidateIfNeeded() {
        if let current, !current.valid { current.close() }
    }

    func windowWillClose(_ notification: Notification) {
        job?.cancel()
        NotificationCenter.default.removeObserver(self)
        Self.current = nil
        MSKSpineSuggestions.levelsChanged(for: layer)
        redraw()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model?.landmarks.count ?? 0 }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let model, model.landmarks.indices.contains(row) else { return nil }
        switch tableColumn?.identifier.rawValue {
        case "0": return model.landmarks[row].original
        case "1": return model.landmarks[row].hidden ? "—" : (model.displayed(row) ?? "?")
        default: return model.interval(after: row) ?? "—"
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { setControls() }

    private func setControls() {
        let row = table.selectedRow
        let active = model?.landmarks.indices.contains(row) == true
        level.isEnabled = active
        hidden.isEnabled = active
        undoButton.isEnabled = !history.isEmpty
        if active, let landmark = model?.landmarks[row] {
            level.selectItem(withTitle: landmark.proposed ?? "?")
            hidden.state = landmark.hidden ? .on : .off
        }
    }

    @objc private func locate() {
        let row = table.selectedRow
        guard valid, let model, model.landmarks.indices.contains(row) else { return }
        let index = model.landmarks[row].location
        _ = host?.locate(layer: layer, column: index.x, row: index.y, slice: index.z)
    }

    @objc private func revise() {
        let row = table.selectedRow
        guard valid, let previous = model, previous.landmarks.indices.contains(row) else { return }
        history.append(previous)
        model?.revise(row, as: level.indexOfSelectedItem == 0 ? nil : level.titleOfSelectedItem, hidden: hidden.state == .on)
        refresh(row)
    }

    @objc private func revert() {
        guard valid, let previous = history.popLast() else { return }
        model = previous
        refresh(max(table.selectedRow, 0))
    }

    private func refresh(_ row: Int) {
        if let model { AnatomyReviewWindow.levelsChanged(model, for: layer) }
        MSKSpineSuggestions.levelsChanged(for: layer)
        cache.removeAll()
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        setControls()
        redraw()
    }

    private func redraw() {
        func invalidate(_ view: NSView) {
            if let image = view as? DCMView { image.needsDisplay = true; return }
            for subview in view.subviews { invalidate(subview) }
        }
        for window in NSApp.windows where window.isVisible {
            if let content = window.contentView { invalidate(content) }
        }
    }

    @objc private func draw(_ note: Notification) {
        guard Thread.isMainThread, let model, let view = note.object as? DCMView, view.stringID == nil,
              let (key, plane) = ViewerMaskLayers.annotationPlane(for: view), model.matches(key),
              let viewer, Int(viewer.curMovieIndex()) == layer.key.phase,
              let masks = ViewerMaskLayers.existing(for: viewer), !masks.masksHidden,
              let canvas = ROICanvas.current, let zoom = (note.userInfo?["scaleValue"] as? NSNumber)?.doubleValue else { return }
        if cache[plane] == nil {
            if cache.count >= 12 { cache.removeAll() }
            cache[plane] = model.markers(on: plane, target: key)
        }
        let scale = view.window?.backingScaleFactor ?? 1
        for marker in cache[plane] ?? [] {
            let x = (marker.point.x + 0.5 - Double(plane.width) / 2) * zoom
            let y = (marker.point.y + 0.5 - Double(plane.height) / 2) * zoom
            let anchor = canvas.devicePoint(x: x, y: y)
            let font = NSFont.systemFont(ofSize: marker.interval ? 11 : 13, weight: .semibold)
            guard let text = view.horosLabelText(marker.text, font: font) else { continue }
            AnnotationOverlay.overlay(for: view).add(text: text,
                x: marker.interval ? anchor.x + 9 * scale : anchor.x - CGFloat(text.pixelWidth) - 9 * scale,
                y: anchor.y - CGFloat(text.pixelHeight) * 0.5,
                textColor: NSColor(deviceRed: marker.interval ? 0 : 1, green: 1, blue: marker.interval ? 1 : 0, alpha: 1),
                shadowColor: .black)
        }
    }
}
