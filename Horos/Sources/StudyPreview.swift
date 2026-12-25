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
import CoreData
import IsiXDatabase
import IsiXPreferences
import IsiXImaging

/// One independent preview for the database outline. It never writes the
/// selection or borrows the fixed preview pane's mutable frame list.
@MainActor
final class StudyPreview: NSViewController, NSPopoverDelegate {
    private static var current: StudyPreview?
    private weak var outline: MyOutlineView?
    private weak var browser: BrowserController?
    private weak var database: DicomDatabase?
    private weak var study: DicomStudy?
    private let popover = NSPopover()
    private var eventMonitor: Any?
    private var hovering = false
    private var row = -1
    private var objectID: NSManagedObjectID?
    private var series: [DicomSeries] = []
    private var seriesIndex = 0
    private var images: [DicomImage] = []
    private var stack = PreviewStack(count: 0)
    private var shown: Int?
    private struct Picture: Sendable {
        let pixels: CGImage
        let size: NSSize
    }
    private var frames: [Int: (identity: PreviewFrame, picture: Picture)] = [:]
    private var prefetch: [Int] = []
    private let picture = NSImageView()
    private let placeholder = NSTextField(labelWithString: NSLocalizedString("No local preview available", comment: "No local pixels"))
    private let seriesLabel = NSTextField(labelWithString: "")
    private let imageLabel = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private var imageRequest: Task<Void, Never>?
    private var privacy: Bool { PreferencesSource.process.preferences[DatabasePreferences.hidesPatientName] }
    private var hidden = false

    static func dismiss(in list: MyOutlineView) {
        list.cancelPendingPreview()
        if let current, current.outline === list { current.popover.close() }
    }

    static func isShowing(in list: MyOutlineView, at row: Int) -> Bool {
        current?.outline === list && current?.row == row
    }

    static func leaveRow(in list: MyOutlineView) {
        guard let current, current.outline === list, current.hovering else { return }
        // Allow the pointer to cross the gap between the two windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak current] in
            guard let current, let window = current.view.window, let list = current.outline,
                  !window.frame.contains(NSEvent.mouseLocation) else { return }
            if let parent = list.window {
                let point = list.convert(parent.mouseLocationOutsideOfEventStream, from: nil)
                if list.previewRow(at: point, flags: NSEvent.modifierFlags) == current.row { return }
            }
            current.popover.close()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if let outline { Self.leaveRow(in: outline) }
    }

    static func present(in list: MyOutlineView, at row: Int, browser: BrowserController, hover: NSPoint? = nil) {
        guard row >= 0, row < list.numberOfRows, let item = list.item(atRow: row) as? NSManagedObject,
              !item.isDeleted, let db = browser.database, db.isLocal(), item.managedObjectContext === db.managedObjectContext,
              let study = (item as? DicomStudy) ?? (item as? DicomSeries)?.study, !study.isDeleted,
              study.managedObjectContext === db.managedObjectContext else { return }
        current?.popover.close()
        let preview = StudyPreview()
        preview.outline = list
        preview.browser = browser
        preview.database = db
        preview.row = row
        preview.study = study
        preview.objectID = item.objectID
        preview.hovering = hover != nil
        preview.hidden = preview.privacy
        current = preview
        preview.prepare(study, only: item as? DicomSeries)
        let popover = preview.popover
        popover.animates = false
        popover.delegate = preview
        popover.behavior = .transient
        popover.contentViewController = preview
        var anchor = list.rect(ofRow: row).intersection(list.visibleRect)
        if let hover {
            anchor = anchor.intersection(NSRect(x: hover.x - 12, y: anchor.minY, width: 24, height: anchor.height))
        }
        popover.show(relativeTo: anchor, of: list, preferredEdge: hover == nil ? .maxY : .maxX)
        guard popover.isShown else { preview.finish(); return }
        // The database outline can keep the keyboard while the popover is
        // visible. Handle Escape in either window for this preview only.
        preview.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak preview] event in
            let consumed = MainActor.assumeIsolated {
                guard let preview, let outline = preview.outline, let window = event.window else { return false }
                if event.type == .scrollWheel {
                    guard preview.handlesWheel(event, in: window, outline: outline) else { return false }
                    preview.scrollWheel(with: event)
                    return true
                }
                guard event.keyCode == 53, window === outline.window || window === preview.view.window else { return false }
                preview.cancelOperation(nil)
                return true
            }
            return consumed ? nil : event
        }
    }

    /// AppKit can address the wheel to the database window under a popover.
    /// Resolve the point in the popover before the list or fixed pane sees
    /// the event.
    private func handlesWheel(_ event: NSEvent, in window: NSWindow, outline: MyOutlineView) -> Bool {
        guard let panel = view.window, window === panel || window === outline.window else { return false }
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        let point = view.convert(panel.convertPoint(fromScreen: screen), from: nil)
        if view.bounds.contains(point) { return true }
        return hovering && window === outline.window
            && outline.previewRow(at: outline.convert(event.locationInWindow, from: nil), flags: event.modifierFlags) == row
    }

    private var matches: Bool {
        guard Self.current === self, let list = outline, let study, let database, let browser,
              !study.isDeleted, study.managedObjectContext === database.managedObjectContext,
              database === browser.database, privacy == hidden, list.window === browser.window,
              row >= 0, row < list.numberOfRows, let item = list.item(atRow: row) as? NSManagedObject,
              !item.isDeleted, item.objectID == objectID else { return false }
        if series.indices.contains(seriesIndex) {
            let selected = series[seriesIndex]
            guard !selected.isDeleted, selected.study === study else { return false }
        }
        return item === study || (item as? DicomSeries)?.study === study
    }

    private func prepare(_ study: DicomStudy, only selected: DicomSeries?) {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 332, height: 370))
        let title = NSTextField(labelWithString: selected == nil
            ? NSLocalizedString("Study Preview", comment: "Database study row")
            : NSLocalizedString("Series Preview", comment: "Database series row"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.frame = NSRect(x: 14, y: 337, width: 304, height: 21)
        title.lineBreakMode = .byTruncatingTail
        view.addSubview(title)
        let date = hidden ? nil : study.date?.formatted(date: .numeric, time: .omitted)
        let details = NSTextField(labelWithString: [selected?.modality ?? study.modality, date].compactMap { $0 }.joined(separator: "  ·  "))
        details.frame = NSRect(x: 14, y: 316, width: 304, height: 20)
        details.lineBreakMode = .byTruncatingTail
        view.addSubview(details)

        seriesLabel.frame = NSRect(x: 14, y: 294, width: 304, height: 20)
        seriesLabel.lineBreakMode = .byTruncatingTail
        view.addSubview(seriesLabel)
        picture.frame = NSRect(x: 14, y: 34, width: 304, height: 256)
        picture.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(picture)
        placeholder.frame = NSRect(x: 12, y: 146, width: 308, height: 32)
        placeholder.alignment = .center
        placeholder.textColor = .secondaryLabelColor
        view.addSubview(placeholder)
        imageLabel.frame = NSRect(x: 14, y: 8, width: 304, height: 18)
        imageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        imageLabel.alignment = .center
        view.addSubview(imageLabel)

        if !hidden {
            if let selected {
                series = [selected]
            } else {
                series = (study.imageSeriesContainingPixels(true) as? [DicomSeries] ?? []).filter {
                    !$0.isDeleted && $0.study === study && $0.images?.isEmpty == false
                }
            }
            if series.count > 1 {
                title.frame.size.width = 222
                addButton(previous, x: 244, step: -1, symbol: "chevron.backward", label: NSLocalizedString("Previous Series", comment: ""))
                addButton(next, x: 284, step: 1, symbol: "chevron.forward", label: NSLocalizedString("Next Series", comment: ""))
            }
            if !series.isEmpty { showSeries(at: 0) }
        }
        if hovering {
            view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
                                                owner: self, userInfo: nil))
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(revalidate), name: .NSManagedObjectContextObjectsDidChange, object: study.managedObjectContext)
        center.addObserver(self, selector: #selector(revalidate), name: UserDefaults.didChangeNotification, object: PreferencesSource.process.preferences)
        if let scroll = outline?.enclosingScrollView {
            center.addObserver(self, selector: #selector(scrolled), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        }
    }

    private func addButton(_ button: NSButton, x: CGFloat, step: Int, symbol: String, label: String) {
        button.frame = NSRect(x: x, y: 332, width: 36, height: 28)
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.target = self
        button.action = #selector(changeSeries(_:))
        button.tag = step
        view.addSubview(button)
    }

    @objc private func changeSeries(_ sender: NSButton) {
        guard matches else { popover.close(); return }
        showSeries(at: seriesIndex + sender.tag)
    }

    private func showSeries(at index: Int) {
        guard series.indices.contains(index) else { return }
        let selected = series[index]
        guard !selected.isDeleted, selected.study === study else { popover.close(); return }
        resetFrames()
        seriesIndex = index
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < series.count
        let count = String(format: NSLocalizedString("Series %@", comment: ""), "\(index + 1)/\(series.count)")
        seriesLabel.stringValue = [count, selected.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        seriesLabel.toolTip = seriesLabel.stringValue
        images = selected.sortedImages() as? [DicomImage] ?? []
        stack = PreviewStack(count: PreviewAnimation.frameCount(images: images.count, firstImageFrames: { images.first?.numberOfFrames }))
        placeholder.isHidden = true
        showFrame()
    }

    override func scrollWheel(with event: NSEvent) {
        guard matches else { popover.close(); return }
        let precise = event.hasPreciseScrollingDeltas
        guard stack.scroll(delta: Double(precise ? event.scrollingDeltaY : event.deltaY), precise: precise,
                           began: event.phase.contains(.began),
                           reversed: PreferencesSource.process.preferences[ViewerPreferences.scrollWheelReversed]) else { return }
        showFrame()
    }

    private func resetFrames() {
        imageRequest?.cancel()
        imageRequest = nil
        frames.removeAll()
        prefetch.removeAll()
        shown = nil
        picture.image = nil
        imageLabel.stringValue = ""
    }

    private func showFrame() {
        let position = stack.position
        prefetch = stack.neighbors
        frames = frames.filter { $0.key == position || prefetch.contains($0.key) }
        if let cached = frames[position] {
            if valid(cached.identity, at: position) {
                display(cached.picture, at: position)
            } else {
                frames[position] = nil
                if shown == position { showUnavailable() }
            }
        }
        requestNext()
    }

    /// One read at a time. Wheel events replace the destination while a read
    /// is busy. Only warm neighboring frames after displaying the destination.
    private func requestNext() {
        guard imageRequest == nil else { return }
        if shown != stack.position {
            guard let frame = identity(at: stack.position) else { showUnavailable(); return }
            load(frame, at: stack.position)
            return
        }
        guard frames[stack.position] != nil else { return }
        while !prefetch.isEmpty {
            let index = prefetch.removeFirst()
            if frames[index] == nil, let frame = identity(at: index) {
                load(frame, at: index)
                return
            }
        }
    }

    private func display(_ result: Picture, at index: Int) {
        shown = index
        placeholder.isHidden = true
        // Keep the bitmap's native pixel dimensions independent of the
        // screen scale. The stack already caches the decoded pixels.
        let bitmap = NSBitmapImageRep(cgImage: result.pixels)
        bitmap.size = result.size
        let image = NSImage(size: result.size)
        image.cacheMode = .never
        image.addRepresentation(bitmap)
        picture.image = image
        imageLabel.stringValue = NSLocalizedString("Image", comment: "") + " \(index + 1)/\(stack.count)"
    }

    private func showUnavailable() {
        shown = nil
        picture.image = nil
        imageLabel.stringValue = ""
        placeholder.isHidden = false
    }

    @objc private nonisolated func revalidate() {
        Task { @MainActor [weak self] in
            if let self, !self.matches { self.popover.close() }
        }
    }

    @objc private func scrolled() { popover.close() }

    override func cancelOperation(_ sender: Any?) {
        popover.close()
        outline?.window?.makeFirstResponder(outline)
    }

    func popoverDidClose(_ notification: Notification) { finish() }

    private func finish() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        NotificationCenter.default.removeObserver(self)
        resetFrames()
        popover.contentViewController = nil
        if Self.current === self { Self.current = nil }
    }

    private func identity(at index: Int) -> PreviewFrame? {
        guard !hidden, index >= 0, index < stack.count else { return nil }
        let image: DicomImage
        let number: Int32
        switch PreviewAnimation.sliderFrame(images: images.count, firstImageFrames: { images.first?.numberOfFrames }, position: index) {
        case .image(let row):
            image = images[row]
            number = image.frameID?.int32Value ?? 0
        case .frame(let frame, _):
            image = images[0]
            number = Int32(frame)
        case nil:
            return nil
        }
        guard !image.isDeleted, image.series === series[seriesIndex], image.series?.study === study,
              let path = image.completePathWithNoDownloadAndLocalOnly(), !path.isEmpty,
              let frame = BrowserController.horos_previewFrame(for: image, frame: number),
              frame.path == path, PreviewIdentity.isStudySample(frame) else { return nil }
        return frame
    }

    private func valid(_ frame: PreviewFrame, at index: Int) -> Bool {
        guard let current = identity(at: index), current.sopInstanceUID == frame.sopInstanceUID else { return false }
        return PreviewIdentity.refusalForReusing(current, asRequested: frame) == nil
    }

    private func load(_ frame: PreviewFrame, at index: Int) {
        let path = frame.path, number = frame.frameNumber, seriesID = frame.seriesID
        imageRequest = Task { [weak self] in
            guard !Task.isCancelled, self?.matches == true else { return }
            let worker = Task.detached(priority: .userInitiated) {
                Self.render(path: path, number: number, seriesID: seriesID)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.matches else { return }
            imageRequest = nil
            if let result, valid(frame, at: index) {
                // Keep at most seven rendered frames and never cache a large
                // projection image. The decoder's float buffer stays on the worker.
                if result.pixels.bytesPerRow * result.pixels.height <= 4 * 1024 * 1024,
                   index == stack.position || stack.neighbors.contains(index) {
                    frames[index] = (frame, result)
                }
                if index == stack.position || stack.passes(index, from: shown) {
                    display(result, at: index)
                }
            } else if index == stack.position {
                showUnavailable()
                return
            }
            requestNext()
        }
    }

    private nonisolated static func render(path: String, number: Int, seriesID: Int) -> Picture? {
        guard !Task.isCancelled, FileManager.default.isReadableFile(atPath: path) else { return nil }
        return autoreleasepool {
            guard let pix = DCMPix(path: path, 0, 0, nil, number, seriesID, isBonjour: false, imageObj: nil),
                  let bitmap = pix.image()?.representations.first as? NSBitmapImageRep,
                  let pixels = bitmap.cgImage else { return nil }
            let ratio = pix.pixelRatio
            let height = Double(pixels.height) * (ratio.isFinite && ratio > 0 ? ratio : 1)
            return Picture(pixels: pixels, size: NSSize(width: Double(pixels.width), height: height))
        }
    }
}
