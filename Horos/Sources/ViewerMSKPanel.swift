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

private final class MSKClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// One palette per viewer. Its identity includes the time point's actual
/// image list and first frame so replacing a series cannot retarget clicks.
@MainActor final class ViewerMSKPanel: NSWindowController, NSWindowDelegate {
    typealias Session = MSKROILink.Session
    private weak var viewer: ViewerController?
    private weak var imageListIdentity: AnyObject?
    private weak var firstImage: DCMPix?
    let movie: Int
    private(set) var session: Session
    private(set) var placing = false
    private var previousTool: ToolMode?
    private let region = NSPopUpButton()
    private let measure = NSPopUpButton()
    private let variants = NSSegmentedControl()
    private let saved = NSPopUpButton()
    private let illustration = MSKSketch()
    private let instruction = NSTextField(wrappingLabelWithString: "")
    private let steps = NSTextField(wrappingLabelWithString: "")
    private let method = NSTextField(wrappingLabelWithString: "")
    private let source = NSTextField(wrappingLabelWithString: "")
    private let value = NSTextField(wrappingLabelWithString: "")
    private let start = NSButton(), back = NSButton(), clear = NSButton(), copyResult = NSButton()
    private let stack = NSStackView()
    private var sessions: [Session] = []
    private var choices: [MSKMeasurement] = []
    private var alternatives: [MSKMeasurement] = []
    private let regions = MSKMeasurement.all.reduce(into: [String]()) { list, info in
        if !list.contains(info.region) { list.append(info.region) }
    }
    private var spine: MSKSpineSuggestions?

    var isCurrent: Bool {
        guard let viewer, !viewer.windowWillClose(), Int(viewer.horos_curMovieIndex) == movie,
              let images = viewer.horos_pixList(at: movie), images === imageListIdentity,
              let firstImage else { return false }
        // The stack may have been turned end for end since, to make a volume.
        return images.firstObject as? DCMPix === firstImage || images.lastObject as? DCMPix === firstImage
    }

    var model: ViewerMSKConstruction? {
        guard isCurrent, let viewer else { return nil }
        return ViewerMSKConstruction(viewer, movie: movie, session: session)
    }

    init?(viewer: ViewerController) {
        let movie = Int(viewer.horos_curMovieIndex)
        guard let owner = viewer.window, let images = viewer.horos_pixList(at: movie),
              let firstImage = images.firstObject as? DCMPix, let first = MSKMeasurement.all.first else { return nil }
        self.viewer = viewer
        self.movie = movie
        self.imageListIdentity = images
        self.firstImage = firstImage
        self.session = Session(protocolID: first.id)
        let frame = NSRect(x: 0, y: 0, width: 414, height: 538)
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.title = ViewerMSKMeasurements.title
        panel.contentMinSize = NSSize(width: frame.width, height: 365)
        super.init(window: panel)
        panel.delegate = self
        let suggestions = MSKSpineSuggestions(viewer: viewer) { [weak self] protocolID, points, replacing in
            guard let self, self.session.protocolID == protocolID, let model = self.model,
                  model.apply(points, replacing: replacing) else { return false }
            self.stop()
            self.model?.refresh()
            self.update()
            return true
        }
        spine = suggestions
        build(in: panel, suggestions: suggestions)
        let host = owner.frame
        panel.setFrameOrigin(NSPoint(x: max(host.minX, host.maxX - panel.frame.width - 18),
                                     y: max(host.minY, host.maxY - panel.frame.height - 55)))
        if let screen = owner.screen { panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false) }
        owner.addChildWindow(panel, ordered: .above)
        NotificationCenter.default.addObserver(self, selector: #selector(ownerClosed),
                                               name: NSWindow.willCloseNotification, object: owner)
        NotificationCenter.default.addObserver(self, selector: #selector(numbersChanged), name: ShownSliceNumber.changed, object: nil)
        reloadSessions(preferSelected: true)
        displayProtocol()
        if sessions.contains(session) { model?.refresh() }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func build(in panel: NSPanel, suggestions: MSKSpineSuggestions) {
        guard let content = panel.contentView else { return }
        let scroll = NSScrollView()
        scroll.contentView = MSKClipView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        func row(_ control: NSView) {
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentCompressionResistancePriority(.required, for: .vertical)
            stack.addArrangedSubview(control)
            control.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true
        }
        func wire(_ control: NSControl, _ identifier: String, _ action: Selector, _ description: String) {
            control.identifier = NSUserInterfaceItemIdentifier("MSK." + identifier)
            control.setAccessibilityLabel(description)
            control.target = self
            control.action = action
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        wire(saved, "sessions", #selector(recall), NSLocalizedString("Saved measurements", comment: ""))
        row(saved)
        wire(region, "region", #selector(changeRegion), NSLocalizedString("Region", comment: ""))
        region.addItems(withTitles: regions.map { NSLocalizedString($0, comment: "") })
        wire(measure, "protocol", #selector(changeProtocol), NSLocalizedString("Measurement", comment: ""))
        let selectors = NSStackView(views: [region, measure])
        selectors.spacing = 8
        region.widthAnchor.constraint(equalTo: selectors.widthAnchor, multiplier: 0.3).isActive = true
        row(selectors)
        wire(variants, "variant", #selector(changeVariant), NSLocalizedString("Modality", comment: ""))
        variants.trackingMode = .selectOne
        row(variants)
        instruction.font = .systemFont(ofSize: 13, weight: .medium)
        row(instruction)
        let guidance = NSStackView(views: [illustration, steps])
        guidance.alignment = .centerY
        guidance.spacing = 12
        illustration.widthAnchor.constraint(equalToConstant: 132).isActive = true
        illustration.heightAnchor.constraint(equalToConstant: 132).isActive = true
        steps.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        steps.setContentCompressionResistancePriority(.required, for: .vertical)
        row(guidance)
        row(suggestions.view)
        value.identifier = NSUserInterfaceItemIdentifier("MSK.result")
        value.font = .systemFont(ofSize: 15, weight: .semibold)
        value.isSelectable = true
        row(value)
        let actions = NSStackView()
        actions.spacing = 6
        let controls: [(NSButton, String, Selector, String)] = [
            (start, "start", #selector(toggle), NSLocalizedString("Start marking", comment: "Start placing anatomical landmarks")),
            (back, "back", #selector(goBack), NSLocalizedString("Back", comment: "")),
            (clear, "clear", #selector(clearCurrent), NSLocalizedString("Clear", comment: "")),
            (copyResult, "copy", #selector(copyMeasurement), NSLocalizedString("Copy", comment: "")),
        ]
        for (button, id, action, name) in controls {
            wire(button, id, action, name)
            button.bezelStyle = .rounded
            button.title = name
            actions.addArrangedSubview(button)
        }
        row(actions)
        // The result and copy action refer to committed landmarks. Keep them
        // separate from the editable proposal until it is accepted or discarded.
        suggestions.onReviewChange = { [weak self, weak actions] reviewing in
            guard let self else { return }
            self.value.isHidden = reviewing
            actions?.isHidden = reviewing
            if reviewing && self.placing {
                self.stop()
                self.update()
            }
        }
        method.isSelectable = true
        source.font = .systemFont(ofSize: 11)
        source.textColor = .secondaryLabelColor
        source.isSelectable = true
        row(method)
        row(source)
    }

    private func reloadSessions(preferSelected: Bool = false) {
        guard let viewer, let lists = ViewerROISlices(viewer, movie: movie) else { return }
        var found = [Session]()
        var titles = [String]()
        var selected: Session?
        for slice in 0..<lists.count {
            for roi in lists.rois(at: slice) {
                guard let link = roi.mskLink, let info = MSKMeasurement.named(link.session.protocolID) else { continue }
                if ROISelection.isSelected(roi.roImode) { selected = link.session }
                if !found.contains(link.session) {
                    found.append(link.session)
                    titles.append("\(found.count) · \(info.displayName) · #\(ShownSliceNumber.of(slice, among: lists.count, in: viewer))")
                }
            }
        }
        if preferSelected, let restored = selected ?? found.last { session = restored }
        sessions = found
        saved.removeAllItems()
        saved.addItem(withTitle: NSLocalizedString("New measurement", comment: ""))
        saved.addItems(withTitles: titles)
        saved.selectItem(at: found.firstIndex(of: session).map { $0 + 1 } ?? 0)
        saved.isHidden = found.isEmpty
    }

    private func displayProtocol() {
        guard let info = MSKMeasurement.named(session.protocolID) else { return }
        region.selectItem(at: regions.firstIndex(of: info.region) ?? 0)
        var titles = Set<String>()
        choices = MSKMeasurement.all.filter { $0.region == info.region && titles.insert($0.title).inserted }
        measure.removeAllItems()
        measure.addItems(withTitles: choices.map { NSLocalizedString($0.title, comment: "") })
        measure.selectItem(at: choices.firstIndex(where: { $0.title == info.title }) ?? 0)
        alternatives = MSKMeasurement.all.filter { $0.region == info.region && $0.title == info.title }
        variants.segmentCount = alternatives.count
        for (index, option) in alternatives.enumerated() {
            variants.setLabel(NSLocalizedString(option.variant ?? option.title, comment: ""), forSegment: index)
        }
        variants.selectedSegment = alternatives.firstIndex(where: { $0.id == info.id }) ?? 0
        variants.isHidden = alternatives.count < 2
        instruction.stringValue = NSLocalizedString(info.view, comment: "")
        method.stringValue = NSLocalizedString(info.method, comment: "")
        source.stringValue = info.source
    }

    func update() {
        guard let model else { close(); return }
        let info = model.protocolInfo
        let present = Set(model.landmarks.map(\.link.index))
        let list = NSMutableAttributedString()
        for (index, text) in info.steps.enumerated() {
            let active = model.next == index
            let style: [NSAttributedString.Key: Any] = [
                .foregroundColor: active ? NSColor.controlAccentColor : (present.contains(index) ? NSColor.labelColor : NSColor.secondaryLabelColor),
                .font: NSFont.systemFont(ofSize: 12, weight: active ? .semibold : .regular)
            ]
            let letter = ViewerMSKConstruction.letter(index)
            let line = (index == 0 ? "" : "\n") + letter + "   " + NSLocalizedString(text, comment: "")
            list.append(NSAttributedString(string: line, attributes: style))
        }
        steps.attributedStringValue = list
        illustration.show(info, next: model.next, marked: present)
        if model.ambiguous {
            value.stringValue = NSLocalizedString("Duplicate landmarks. Review the points.", comment: "")
        } else if let label = model.label {
            value.stringValue = label
        } else if let next = model.next {
            value.stringValue = placing ? NSLocalizedString(info.steps[next], comment: "") :
                NSLocalizedString("Start to place landmarks on the image.", comment: "")
        } else {
            value.stringValue = NSLocalizedString("Check landmark positions, scale and reference frame.", comment: "")
        }
        if model.next == nil || model.ambiguous { placing = false }
        reloadSessions()
        back.isEnabled = model.canClear && model.hasPoints
        clear.isEnabled = model.canClear
        copyResult.isEnabled = !model.ambiguous && model.label != nil
        start.title = placing ? NSLocalizedString("Pause", comment: "") :
            (model.next == nil || model.ambiguous ? NSLocalizedString("New", comment: "") : NSLocalizedString("Start marking", comment: "Start placing anatomical landmarks"))
        start.setAccessibilityLabel(start.title)
        spine?.update(protocolID: session.protocolID, hasManualPoints: model.hasPoints)
    }

    private func choose(_ next: Session) {
        stop()
        spine?.cancel()
        session = next
        displayProtocol()
        if sessions.contains(next) { model?.refresh() }
        update()
    }

    @objc private func changeRegion() {
        guard regions.indices.contains(region.indexOfSelectedItem),
              let first = MSKMeasurement.all.first(where: { $0.region == regions[region.indexOfSelectedItem] }) else { return }
        choose(Session(protocolID: first.id))
    }

    @objc private func changeProtocol() {
        guard choices.indices.contains(measure.indexOfSelectedItem) else { return }
        choose(Session(protocolID: choices[measure.indexOfSelectedItem].id))
    }

    @objc private func changeVariant() {
        guard alternatives.indices.contains(variants.selectedSegment) else { return }
        choose(Session(protocolID: alternatives[variants.selectedSegment].id))
    }

    @objc private func recall() {
        let index = saved.indexOfSelectedItem - 1
        choose(sessions.indices.contains(index) ? sessions[index] : Session(protocolID: session.protocolID))
    }

    @objc private func toggle() {
        if placing { stop(); update(); return }
        guard let viewer, let model else { close(); return }
        if model.next == nil || model.ambiguous {
            choose(Session(protocolID: session.protocolID))
        }
        spine?.cancel()
        if previousTool == nil { previousTool = viewer.horos_imageView?.currentTool }
        viewer.showROIToolInPalette(.t2DPoint)
        viewer.horos_imageView?.currentTool = .t2DPoint
        placing = true
        update()
    }

    func pause() {
        placing = false
        previousTool = nil
        spine?.cancel()
        update()
    }

    private func stop() {
        placing = false
        if let previousTool, isCurrent, let viewer, viewer.horos_imageView?.currentTool == .t2DPoint {
            if ViewerToolbarItemFactory.isROIPaletteTool(previousTool) {
                viewer.showROIToolInPalette(previousTool)
            } else {
                viewer.horos_toolsMatrix?.selectCell(withTag: Int(previousTool.rawValue))
            }
            viewer.horos_imageView?.currentTool = previousTool
        }
        previousTool = nil
    }

    @objc private func goBack() {
        spine?.cancel()
        model?.clear(lastOnly: true)
        update()
    }

    @objc private func clearCurrent() {
        spine?.cancel()
        stop()
        model?.clear(lastOnly: false)
        update()
    }

    @objc private func copyMeasurement() {
        guard let model else { close(); return }
        // An edit or calibration may still be queued for the next main loop.
        if model.label != value.stringValue {
            model.refresh()
            update()
        }
        guard let label = model.label, label == value.stringValue else { return }
        let info = model.protocolInfo
        let text = [label, NSLocalizedString(info.view, comment: ""), NSLocalizedString(info.method, comment: ""), info.source]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func ownerClosed() { close() }

    /// The viewer numbers its images from the other end. Its stack may still
    /// be changing as it says so.
    @objc private func numbersChanged() {
        Task { [weak self] in
            guard let self, isCurrent else { return }
            reloadSessions()
        }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        spine?.cancel()
        stop()
        if let window { window.parent?.removeChildWindow(window) }
        ViewerMSKMeasurements.shared.closed(self)
    }
}

/// The sketch uses the same geometry as the click sequence, with example
/// points in a unit square. It contains no clinical classification.
@MainActor private final class MSKSketch: NSView {
    private var info: MSKMeasurement?
    private var next: Int?
    private var marked = Set<Int>()
    override var isFlipped: Bool { true }

    func show(_ info: MSKMeasurement, next: Int?, marked: Set<Int>) {
        self.info = info
        self.next = next
        self.marked = marked
        setAccessibilityElement(false)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let info else { return }
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        let side = min(bounds.width, bounds.height) - 18
        let landmarks = info.sketch.map {
            MSKLandmark(point: SIMD3(Double($0.x), Double($0.y), 0), normal: SIMD3(0, 0, 1), calibrated: true)
        }
        func pixel(_ position: SIMD3<Double>) -> NSPoint {
            NSPoint(x: 9 + side * position.x, y: 9 + side * position.y)
        }
        func letter(_ title: String, at point: NSPoint, color: NSColor) {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: color]
            let text = title as NSString, size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), withAttributes: attributes)
        }
        NSColor.secondaryLabelColor.setStroke()
        for primitive in info.compute(landmarks)?.primitives ?? [] {
            let a = pixel(primitive.a), b = pixel(primitive.b)
            let path = NSBezierPath()
            path.lineWidth = 1.3
            if primitive.kind == .circle {
                let r = hypot(b.x - a.x, b.y - a.y)
                path.appendOval(in: NSRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r))
                letter("O", at: a, color: .secondaryLabelColor)
            } else {
                path.move(to: a)
                path.line(to: b)
            }
            path.stroke()
        }
        for (index, landmark) in landmarks.enumerated() {
            let point = pixel(landmark.point)
            let color: NSColor = next == index ? .controlAccentColor : (marked.contains(index) ? .labelColor : .secondaryLabelColor)
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)).fill()
            letter(ViewerMSKConstruction.letter(index), at: point, color: .controlBackgroundColor)
        }
    }
}
