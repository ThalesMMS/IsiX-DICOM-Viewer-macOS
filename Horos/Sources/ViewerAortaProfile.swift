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
    func addAortaAction(to menu: NSMenu, layer: MaskLayer) {
        guard let viewer, let masks = ViewerMaskLayers.existing(for: viewer),
              masks.navigationImages(layer: layer)?.images.first?.modalityString == "CT" else { return }
        let labels = layer.labels.filter(AortaProfile.matches)
        for label in labels {
            let title = NSLocalizedString("Thoracic aorta profile…", comment: "Masks")
            let item = menu.addItem(withTitle: labels.count == 1 ? title : title + " · " + label.name,
                                    action: #selector(openAorta(_:)), keyEquivalent: "")
            item.target = self
            item.tag = label.value
            item.representedObject = layer.id
        }
    }

    @objc private func openAorta(_ item: NSMenuItem) {
        guard let layer = selectedLayer, item.representedObject as? UUID == layer.id else { return }
        AortaProfileWindow.open(self, layer: layer, label: item.tag)
    }
}

@MainActor
final class AortaProfileWindow: NSWindowController, NSWindowDelegate, NSTableViewDelegate, NSTableViewDataSource {
    private static var current: AortaProfileWindow?
    private weak var panel: ViewerMasksPanel?
    private let layer: MaskLayer
    private let label: Int
    private var review: AortaProfile?
    private var previous: AortaProfile?
    private var task: Task<Void,Never>?
    private let table = NSTableView()
    private let preview = AortaSectionView()
    private let chart = AortaChart()
    private let convention = NSPopUpButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let coverage = NSTextField(labelWithString: "")
    private var actions = [NSButton]()
    private let applyButton = NSButton(title: NSLocalizedString("Apply", comment: ""), target: nil, action: nil)
    private let undoButton = NSButton(title: NSLocalizedString("Undo", comment: ""), target: nil, action: nil)
    private let cancelButton = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: nil, action: nil)
    private var selected: Int { table.selectedRow }
    private var names: [String] {
        [NSLocalizedString("Ascending", comment: "Aorta"), NSLocalizedString("Arch", comment: "Aorta"),
         NSLocalizedString("Descending", comment: "Aorta")]
    }
    private var headers: [String] {
        [NSLocalizedString("Segment", comment: ""), "s (mm)", "D₁ (mm)", "D₂ (mm)", "mm²", "Dₑ (mm)", "Δ (mm)"]
    }

    static func open(_ panel: ViewerMasksPanel, layer: MaskLayer, label: Int) {
        if let current, current.layer.id == layer.id, current.label == label,
           current.review != nil || current.task != nil, current.source != nil {
            current.showWindow(nil)
            return
        }
        current?.close()
        let made = AortaProfileWindow(panel, layer: layer, label: label)
        current = made
        made.showWindow(nil)
        made.calculate { try AortaProfile(layer: layer, label: label) }
    }

    static func invalidateIfNeeded() {
        if let current, current.source == nil { current.close() }
    }

    // A ruler can change spacing in place without replacing the layer or
    // moving any slice origin. Use the same grid check before starting,
    // accepting a background result and using a completed review.
    private var source: ViewerMaskLayers? {
        guard let viewer = panel?.viewer, !viewer.windowWillClose(),
              let masks = ViewerMaskLayers.existing(for: viewer), let layerNow = masks.hostLayer(layer.id),
              layerNow.key == layer.key, layerNow.voxelRevision == layer.voxelRevision,
              layerNow.placement == layer.placement,
              layerNow.labels.contains(where: { $0.value == label && AortaProfile.matches($0) }),
              let grid = layer.grid, let laid = masks.navigationImages(layer: layer),
              laid.images.allSatisfy({ pix in
                  pix.modalityString == "CT" && !pix.isRGB && pix.pixelSpacingX == grid.columnSpacing &&
                      pix.pixelSpacingY == grid.rowSpacing
              }) else { return nil }
        return masks
    }

    private init(_ panel: ViewerMasksPanel, layer: MaskLayer, label: Int) {
        self.panel = panel
        self.layer = layer
        self.label = label
        let window = NSPanel(contentRect: .init(x: 0, y: 0, width: 990, height: 622),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: window)
        window.isFloatingPanel = true
        window.isReleasedWhenClosed = false
        window.title = NSLocalizedString("Thoracic aorta profile…", comment: "Masks") + " · " + layer.name
        window.delegate = self
        setUp(window.contentView!)
        window.center()
        if let viewer = panel.viewer {
            NotificationCenter.default.addObserver(self, selector: #selector(recalibrated(_:)),
                                                   name: .OsirixRecomputeROI, object: viewer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    @objc private func recalibrated(_ notification: Notification) {
        if source == nil { close() }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .OsirixRecomputeROI, object: nil)
        task?.cancel()
        task = nil
        review = nil
        previous = nil
        table.reloadData()
        updateButtons()
        if Self.current === self { Self.current = nil }
    }

    private func setUp(_ content: NSView) {
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            actions.append(b)
            return b
        }
        applyButton.target = self
        applyButton.action = #selector(apply)
        undoButton.target = self
        undoButton.action = #selector(undoReview)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        convention.addItems(withTitles: [NSLocalizedString("Mask boundary", comment: "Aorta"),
                                          NSLocalizedString("Confirmed lumen", comment: "Aorta"),
                                          NSLocalizedString("Confirmed outer wall", comment: "Aorta")])
        convention.target = self
        convention.action = #selector(changeBoundary)
        let top = NSStackView(views: [convention,
            button(NSLocalizedString("Arch start", comment: "Aorta"), #selector(setStart)),
            button(NSLocalizedString("Arch end", comment: "Aorta"), #selector(setEnd)),
            button(NSLocalizedString("Reverse direction", comment: "Aorta"), #selector(reverseDirection)),
            button(NSLocalizedString("Reference", comment: ""), #selector(reference)),
            button(NSLocalizedString("Exclude / restore", comment: "Aorta"), #selector(toggle))])
        let bottom = NSStackView(views: [
            button(NSLocalizedString("Maximum", comment: ""), #selector(peak)),
            button(NSLocalizedString("Show in viewer", comment: ""), #selector(locate)),
            button(NSLocalizedString("Copy", comment: ""), #selector(copyReview)),
            undoButton,applyButton,cancelButton])
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(locate)
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.style = .plain
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for (index, head) in headers.enumerated() {
            let column = NSTableColumn(identifier: .init(String(index)))
            column.title = head
            column.minWidth = index == 0 ? 93 : 57
            column.width = index == 0 ? 106 : 60
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        let body = NSStackView(views: [scroll,preview])
        body.alignment = .centerY
        let stack = NSStackView(views: [top,chart,coverage,body,summary,status,bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        status.maximumNumberOfLines = 3
        coverage.font = .systemFont(ofSize: 12, weight: .medium)
        coverage.textColor = .secondaryLabelColor
        summary.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        summary.lineBreakMode = .byTruncatingTail
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
            chart.widthAnchor.constraint(equalTo: stack.widthAnchor),
            chart.heightAnchor.constraint(equalToConstant: 82),
            coverage.widthAnchor.constraint(equalTo: stack.widthAnchor),
            summary.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 35),
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 540),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 285),
            preview.widthAnchor.constraint(equalTo: body.widthAnchor, multiplier: 0.38),
            preview.heightAnchor.constraint(equalTo: scroll.heightAnchor)
        ])
        chart.picked = { [weak self] row in self?.select(row) }
        preview.changed = { [weak self] in self?.updateButtons() }
    }

    private func calculate(_ build: @escaping @Sendable () throws -> AortaProfile) {
        guard task == nil else { return }
        guard source != nil else {
            if review != nil { close(); return }
            status.stringValue = unavailable
            updateButtons()
            return
        }
        status.stringValue = NSLocalizedString("Analyzing mask…", comment: "")
        let work = Task.detached(priority: .userInitiated) { try build() }
        task = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            guard self.source != nil else { self.close(); return }
            switch result {
            case .success(let updated):
                let row = self.review == nil ? updated.peak ?? updated.sections.count/2 : self.selected
                self.previous = self.review
                self.review = updated
                self.refresh(row)
            case .failure:
                self.status.stringValue = self.unavailable
                self.updateButtons()
            }
        }
        updateButtons()
    }

    private var unavailable: String {
        NSLocalizedString("Cannot measure this mask. Check the source grid and segmentation.", comment: "")
    }

    private func updateButtons() {
        let ready = task == nil && review?.sections.indices.contains(selected) == true
        for action in actions { action.isEnabled = ready }
        undoButton.isEnabled = ready && previous != nil
        applyButton.isEnabled = ready && preview.proposal != nil
        convention.isEnabled = ready
        table.isEnabled = task == nil
        preview.active = ready
    }

    private func number(_ d: Double) -> String {
        d.formatted(.number.precision(.fractionLength(2)))
    }

    private func row(_ i: Int, in review: AortaProfile) -> [String] {
        let section = review.sections[i]
        let segment = review.segment(at: i).map { names[$0.rawValue] } ?? "—"
        let excluded = review.rejected.contains(i)
        let mark = excluded ? "× " : section.needsReview ? "⚠ " : review.reference == i ? "◆ " : ""
        let measures = [section.longMM,section.orthogonalMM,section.areaMM2,section.equivalentMM]
        return [mark + segment,number(section.distanceMM)] +
            measures.map { section.needsReview || excluded ? "—" : number($0) } +
            [review.differenceMM(at: i).map(number) ?? "—"]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { review?.sections.count ?? 0 }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let review, review.sections.indices.contains(row),
              let id = tableColumn?.identifier.rawValue, let index = Int(id) else { return nil }
        return self.row(row, in: review)[index]
    }

    func tableViewSelectionDidChange(_ notification: Notification) { present() }

    private func select(_ index: Int) {
        guard task == nil, review?.sections.indices.contains(index) == true else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func refresh(_ index: Int) {
        if let review {
            coverage.stringValue = names.enumerated().map { id, name in
                let assigned = review.sections.indices.filter { review.segment(at: $0)?.rawValue == id }
                let valid = assigned.filter { !review.sections[$0].needsReview && !review.rejected.contains($0) }
                return name + "  " + (valid.isEmpty ? "—" : "\(valid.count)/\(assigned.count)")
            }.joined(separator: "      ·      ")
        }
        table.reloadData()
        select(index)
        present()
    }

    private func present() {
        guard let review, review.sections.indices.contains(selected), let source else { return }
        let section = review.sections[selected]
        convention.selectItem(at: review.boundary.rawValue)
        chart.values = review.sections.indices.map { i in
            let s = review.sections[i]
            return (s.distanceMM, s.needsReview || review.rejected.contains(i) ? nil : s.equivalentMM)
        }
        chart.selected = selected
        let width = max(52, section.longMM*1.65)
        let imageView = panel?.viewer?.imageView()
        let ww = Double(imageView?.curWW ?? 0), wl = Double(imageView?.curWL ?? 0)
        let side = 256
        let images = source.navigationImages(layer: layer)?.images ?? []
        let picture = review.image(at: selected, side: side, widthMM: width, level: ww > 1 ? wl : 250,
                                   window: ww > 1 ? ww : 800) { [layer] z in
            images.indices.contains(z) ? ViewerMaskLayers.samples(of: images[z], layer: layer)?.pixels : nil
        }
        preview.show(section, image: picture, pixels: side, widthMM: width)
        let axis = section.centre
        let position = [axis.x,axis.y,axis.z].map(number).joined(separator: ", ")
        let result = row(selected, in: review)
        summary.stringValue = "LPS (mm)  " + position + "      D₁ × D₂  " + result[2] + " × " + result[3] +
            " mm      Dₑ  " + result[5] + " mm      Δ  " + result[6] + " mm"
        status.stringValue = picture == nil ? unavailable :
            NSLocalizedString("Review only. Confirm arch limits and boundary. Click the section to move the axis. ⚠ Check branch, coverage or contour. — Not evaluated.", comment: "Aorta")
        updateButtons()
    }

    @objc private func peak() {
        if let index = review?.peak { select(index) } else { status.stringValue = unavailable }
    }

    @objc private func locate() {
        guard let review, review.sections.indices.contains(selected), source != nil else { return }
        let p = review.sections[selected].native
        if panel?.locate(layer: layer, column: Int(p.x.rounded()), row: Int(p.y.rounded()), slice: Int(p.z.rounded())) != true {
            status.stringValue = unavailable
        }
    }

    private func revise(_ change: (inout AortaProfile) -> Void) {
        guard var next = review, next.sections.indices.contains(selected), task == nil, source != nil else { return }
        change(&next)
        previous = review
        show(next)
    }

    /// Put `next` in place of the review with the same section selected,
    /// which has another row when the direction changes.
    private func show(_ next: AortaProfile) {
        let row = next.isReversed == review?.isReversed ? selected : next.sections.count - 1 - selected
        review = next
        refresh(row)
    }

    @objc private func changeBoundary() {
        guard let mode = AortaProfile.Boundary(rawValue: convention.indexOfSelectedItem) else { return }
        revise { $0.setBoundary(mode) }
    }

    @objc private func setStart() {
        revise { $0.setArch(selected...max(selected,$0.arch?.upperBound ?? selected)) }
    }

    @objc private func setEnd() {
        revise { $0.setArch(min(selected,$0.arch?.lowerBound ?? selected)...selected) }
    }

    @objc private func reverseDirection() { revise { $0.reverse() } }

    @objc private func reference() {
        guard let review, review.boundary != .unspecified, review.segment(at: selected) != nil,
              !review.sections[selected].needsReview, !review.rejected.contains(selected) else {
            status.stringValue = NSLocalizedString("Confirm boundary and segment on a valid section first.", comment: "Aorta")
            return
        }
        revise { $0.setReference(selected) }
    }

    @objc private func toggle() { revise { $0.toggleRejection(selected) } }

    @objc private func undoReview() {
        guard let previous else { return }
        self.previous = nil
        show(previous)
    }

    @objc private func apply() {
        guard let snapshot = review, let delta = preview.proposal else { return }
        let row = selected
        calculate { try snapshot.correcting(row, offset: delta) }
    }

    @objc private func cancel() {
        task?.cancel()
        task = nil
        if review == nil { close() } else { present() }
    }

    @objc private func copyReview() {
        guard let review, source != nil, let boundary = convention.titleOfSelectedItem else { return }
        let axes = ["D₁a","D₁b","D₂a","D₂b"].flatMap { point in ["L","P","S"].map { point + " " + $0 } }
        var lines = [[boundary,"LPS (mm)","φ " + String(layer.key.phase),coverage.stringValue],
                     headers + ["L","P","S","nx","ny","nz"] + axes]
        for i in review.sections.indices {
            let s = review.sections[i]
            let plane = [s.centre.x,s.centre.y,s.centre.z,s.normal.x,s.normal.y,s.normal.z].map(number)
            let ends = s.calipers.map(s.location).flatMap { [$0.x,$0.y,$0.z] }
            let valid = !review.rejected.contains(i) && !s.needsReview && ends.count == axes.count
            let points = valid ? ends.map(number) : Array(repeating: "—", count: axes.count)
            lines.append(row(i, in: review) + plane + points)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.map { $0.joined(separator: "\t") }.joined(separator: "\n"), forType: .string)
    }
}

@MainActor
private final class AortaSectionView: NSView {
    override var isFlipped: Bool { true }
    private var picture: NSImage?
    private var section: AortaProfile.Section?
    private var widthMM: Double = 1
    var active = false
    var changed: (() -> Void)?
    private(set) var proposal: SIMD2<Double>?
    private var side: CGFloat { max(1, min(bounds.width,bounds.height)-12) }

    func show(_ section: AortaProfile.Section, image: Data?, pixels: Int, widthMM: Double) {
        self.section = section
        self.widthMM = widthMM
        proposal = nil
        picture = nil
        if let image, let provider = CGDataProvider(data: image as CFData),
           let output = CGImage(width: pixels, height: pixels, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: pixels,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                                decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            picture = NSImage(cgImage: output, size: .init(width: pixels, height: pixels))
        }
        needsDisplay = true
    }

    private func screen(_ p: SIMD2<Double>) -> NSPoint {
        NSPoint(x: bounds.midX + CGFloat(p.x/widthMM)*side, y: bounds.midY + CGFloat(p.y/widthMM)*side)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard let section else { return }
        let rect = NSRect(x: bounds.midX-side/2, y: bounds.midY-side/2, width: side, height: side)
        picture?.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let path = NSBezierPath()
        if let first = section.outline.first {
            path.move(to: screen(first))
            for p in section.outline.dropFirst() { path.line(to: screen(p)) }
            path.close()
            (section.needsReview ? NSColor.systemOrange : NSColor.systemTeal).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if !section.needsReview, section.calipers.count == 4 {
            for pair in [0,2] {
                (pair == 0 ? NSColor.systemYellow : NSColor.white).setStroke()
                NSBezierPath.strokeLine(from: screen(section.calipers[pair]), to: screen(section.calipers[pair+1]))
            }
        }
        let centre = screen(proposal ?? .zero)
        (proposal == nil ? NSColor.systemRed : NSColor.systemGreen).setFill()
        NSBezierPath(ovalIn: .init(x: centre.x-3, y: centre.y-3, width: 6, height: 6)).fill()
        NSColor.white.setStroke()
        let x = rect.minX + 8, y = rect.maxY - 10
        NSBezierPath.strokeLine(from: .init(x: x, y: y), to: .init(x: x + 10 * side/widthMM, y: y))
        ("10 mm" as NSString).draw(at: .init(x: x, y: y-18), withAttributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11)
        ])
    }

    override func mouseDown(with event: NSEvent) {
        guard active, picture != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let delta = SIMD2(Double(p.x-bounds.midX),Double(p.y-bounds.midY)) * (widthMM/side)
        guard abs(delta.x) <= widthMM/2, abs(delta.y) <= widthMM/2 else { return }
        proposal = delta
        needsDisplay = true
        changed?()
    }
}

@MainActor
private final class AortaChart: NSView {
    var values = [(Double,Double?)]()
    var selected = 0 { didSet { needsDisplay = true } }
    var picked: ((Int) -> Void)?
    private var area: NSRect { NSRect(x: 78, y: 8, width: max(1,bounds.width-90), height: max(1,bounds.height-16)) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        guard let span = values.last?.0, span > 0, let maximum = values.compactMap({ $0.1 }).max(), maximum > 0 else { return }
        let scale = maximum.rounded(.up)
        let text = ["Dₑ (mm)",String(Int(scale)),"0"]
        for (i,y) in [area.midY-7,area.maxY-13,area.minY].enumerated() {
            (text[i] as NSString).draw(at: .init(x: 10, y: y),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11),.foregroundColor: NSColor.secondaryLabelColor])
        }
        let curve = NSBezierPath()
        var connected = false
        for (index, item) in values.enumerated() {
            let x = area.minX + area.width*item.0/span
            if index == selected || item.1 == nil {
                (index == selected ? NSColor.controlAccentColor : NSColor.systemOrange.withAlphaComponent(0.55)).setStroke()
                NSBezierPath.strokeLine(from: .init(x: x, y: area.minY), to: .init(x: x, y: area.maxY))
            }
            guard let d = item.1 else { connected = false; continue }
            let point = NSPoint(x: x, y: area.minY + area.height*d/scale)
            if connected { curve.line(to: point) } else { curve.move(to: point) }
            connected = true
        }
        NSColor.systemTeal.setStroke()
        curve.lineWidth = 2.5
        curve.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard let span = values.last?.0 else { return }
        let d = (convert(event.locationInWindow, from: nil).x-area.minX)/area.width*span
        if let nearest = values.indices.min(by: { abs(values[$0].0-d) < abs(values[$1].0-d) }) { picked?(nearest) }
    }
}
