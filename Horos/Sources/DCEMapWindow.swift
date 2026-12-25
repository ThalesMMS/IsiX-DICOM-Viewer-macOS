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
import IsiXImaging
import UniformTypeIdentifiers

/// A copy of one slice at every phase.
private struct DCEMapSource: Sendable {
    let width, height: Int
    let spacingRatio: Double
    let frames: [[Float]]
}

private struct DCEMapPicture: Sendable {
    let width, height, validCount: Int
    let spacingRatio: Double
    let rgb: [UInt8]
    let scale: ClosedRange<Double>

    /// PNG, the legend and the viewer use the same packed sRGB raster as DICOM.
    func image() throws -> CGImage {
        try Self.image(rgb: rgb, width: width, height: height)
    }

    static func image(rgb: [UInt8], width: Int, height: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(rgb) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: 3 * width, space: space, bitmapInfo: CGBitmapInfo(),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw DCEMapPlane.Failure.incompatibleInput }
        return image
    }
}

/// A serial executor for the expensive part of a request. No AppKit or
/// viewer-owned pointers are touched here. Check cancellation on both sides
/// of this hop so an obsolete job cannot publish its result.
private actor DCEMapWorker {
    static let shared = DCEMapWorker()

    func render(_ source: DCEMapSource, region: [UInt8]?, settings: DCEMapPlane.Settings,
                scale: ClosedRange<Double>?) throws -> DCEMapPicture {
        try Task.checkCancellation()
        let map = try DCEMapPlane(width: source.width, height: source.height, frames: source.frames,
                                  region: region, settings: settings)
        let range = scale ?? map.automaticScale
        return DCEMapPicture(width: source.width, height: source.height, validCount: map.validCount,
                             spacingRatio: source.spacingRatio, rgb: try map.rgb(scale: range), scale: range)
    }

    func backgroundCutoff(_ source: DCEMapSource, baselineCount: Int) throws -> Double {
        try Task.checkCancellation()
        return try DCEMapPlane.backgroundCutoff(frames: source.frames, baselineCount: baselineCount)
    }
}

@MainActor final class DCEMaps: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static var open: [ObjectIdentifier: DCEMaps] = [:]

    static func present(viewer: ViewerController, context: DCEContext, parameters: DCEParameters,
                        phase: Int? = nil, slice: Int? = nil) {
        let key = ObjectIdentifier(viewer)
        if let current = open[key], !current.context.isSameSeries(as: context) { current.close() }
        guard context.failure == nil, context.isCurrent(in: viewer) else { return }
        let panel = open[key] ?? DCEMaps(viewer: viewer, context: context, parameters: parameters)
        open[key] = panel
        panel.showWindow(nil)
        panel.receive(context, parameters, phase: phase, slice: slice, force: true)
    }

    static func update(viewer: ViewerController, context: DCEContext?, parameters: DCEParameters?, phase: Int? = nil) {
        guard let panel = open[ObjectIdentifier(viewer)] else { return }
        guard let context, let parameters, panel.context.isSameSeries(as: context),
              context.failure == nil, context.isCurrent(in: viewer) else {
            panel.close()
            return
        }
        panel.receive(context, parameters, phase: phase, force: false)
    }

    /// Invalidate the preview, save sheet and staged series before the chart's
    /// deferred update, even if the slice, ROIs and map settings are unchanged.
    static func pixelsChanged(in viewer: ViewerController) {
        guard let panel = open[ObjectIdentifier(viewer)] else { return }
        panel.pixelRevision &+= 1
        if panel.export == nil { panel.refresh() } else { panel.interrupt(Interruption.pixels) }
    }

    /// What an export takes at the click. The viewer can show another slice
    /// before it ends: neither the picture nor the series depends on that.
    private struct Capture {
        let slice, phase, pixelRevision: Int
        let parameters: DCEParameters
        let region: [UInt8]?
    }

    /// Why an export ended without its file or series, other than by Cancel.
    private enum Interruption {
        static var pixels: String {
            NSLocalizedString("Export interrupted: the source pixels changed.", comment: "DCE maps: why the PNG or the RGB series was not written")
        }
        static var regions: String {
            NSLocalizedString("Export interrupted: the ROIs of the mask changed.", comment: "DCE maps: why the PNG or the RGB series was not written")
        }
        static var settings: String {
            NSLocalizedString("Export interrupted: the map settings or the phase times changed.",
                              comment: "DCE maps: why the PNG or the RGB series was not written")
        }
        static var series: String {
            NSLocalizedString("Export interrupted: the series changed or its window was closed.",
                              comment: "DCE maps: why the PNG or the RGB series was not written")
        }
    }

    private weak var viewer: ViewerController?
    private var context: DCEContext
    private var parameters: DCEParameters
    private var slice = 0
    private var maskPhase = 0
    private var generation = 0
    private var work: Task<Void, Never>?
    private var output: DCEMapPicture?
    private var activeRegion: [UInt8]?
    private var pixelRevision = 0
    /// The RGB series being written, and the slice to show once it ends. Until
    /// then the window keeps the map, and the number, of the slice it had.
    private var export: Capture?
    private var awaitedSlice: Int?
    private var savePanel: NSSavePanel?
    /// How the last export ended. It stays above what the maps drawn since say.
    private var outcome = "" { didSet { tell() } }
    private var progress = "" { didSet { tell() } }
    private let metrics = DCEMetric.allCases.filter { $0 != .baseline }
    private let kind = NSPopUpButton()
    private let preview = NSImageView()
    private let legend = NSImageView()
    private let unit = NSTextField(labelWithString: "")
    private let slider = NSSlider()
    private let count = NSTextField(labelWithString: "")
    private let sigma = NSPopUpButton()
    private let smoothingValues = [0.0, 0.5, 1, 2, 3, 4]
    private let minimum = NSTextField(string: "0")
    /// The minimum baseline is estimated once, from the slice the window opens
    /// on. After that, or once the user has typed one, it stays as it is.
    private var hasCutoff = false
    private let low = NSTextField(string: "0")
    private let high = NSTextField(string: "1")
    private let automatic = NSButton(checkboxWithTitle: NSLocalizedString("Auto scale", comment: ""), target: nil, action: nil)
    private let restrict = NSButton(checkboxWithTitle: NSLocalizedString("Use current ROIs on all slices", comment: ""),
                                    target: nil, action: nil)
    private let png = NSButton(title: NSLocalizedString("Save PNG…", comment: ""), target: nil, action: nil)
    private let dicom = NSButton(title: NSLocalizedString("Add RGB series to study", comment: ""), target: nil, action: nil)
    private let cancel = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")

    private init(viewer: ViewerController, context: DCEContext, parameters: DCEParameters) {
        self.viewer = viewer
        self.context = context
        self.parameters = parameters
        slice = Int(viewer.imageView().curImage)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 620),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
        super.init(window: panel)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.title = NSLocalizedString("DCE Maps", comment: "")
        configure(panel)
        panel.center()
        NotificationCenter.default.addObserver(self, selector: #selector(viewerClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: viewer.window)
        NotificationCenter.default.addObserver(self, selector: #selector(numberSlice), name: ShownSliceNumber.changed, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ panel: NSWindow) {
        guard let content = panel.contentView else { return }
        func row(_ views: NSView...) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.alignment = .centerY
            stack.spacing = 8
            return stack
        }
        func bind(_ control: NSControl, _ id: String, _ action: Selector) {
            control.identifier = NSUserInterfaceItemIdentifier("DCEMap." + id)
            control.target = self
            control.action = action
        }
        let cutoff = NSLocalizedString("Minimum baseline", comment: "")
        let smoothing = NSLocalizedString("Smoothing (px)", comment: "")
        let label = NSLocalizedString("Slice", comment: "")
        kind.addItems(withTitles: metrics.map(\.title))
        kind.selectItem(at: metrics.firstIndex(of: .peak) ?? 0)
        kind.setAccessibilityLabel(NSLocalizedString("Map metric", comment: "DCE"))
        sigma.addItems(withTitles: smoothingValues.map { $0.formatted() })
        sigma.setAccessibilityLabel(smoothing)
        slider.minValue = 0
        slider.maxValue = Double(context.sliceCount - 1)
        slider.isEnabled = context.sliceCount > 1
        slider.setAccessibilityLabel(label)
        slider.isContinuous = true
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        count.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        automatic.state = .on
        for (field, title, id) in [(minimum, cutoff, "cutoff"), (low, NSLocalizedString("Minimum", comment: ""), "low"),
                                   (high, NSLocalizedString("Maximum", comment: ""), "high")] {
            field.delegate = self
            field.setAccessibilityLabel(title)
            field.identifier = NSUserInterfaceItemIdentifier("DCEMap." + id)
            field.widthAnchor.constraint(equalToConstant: 78).isActive = true
            field.alignment = .right
        }
        bind(slider, "slice", #selector(move(_:)))
        bind(kind, "metric", #selector(adjust(_:)))
        bind(sigma, "smoothing", #selector(adjust(_:)))
        bind(automatic, "auto", #selector(adjust(_:)))
        bind(restrict, "region", #selector(adjust(_:)))
        bind(png, "png", #selector(savePNG(_:)))
        bind(dicom, "dicom", #selector(exportDICOM(_:)))
        bind(cancel, "cancel", #selector(cancelJob(_:)))
        preview.identifier = NSUserInterfaceItemIdentifier("DCEMap.preview")
        preview.setAccessibilityLabel(NSLocalizedString("Map preview", comment: "DCE"))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.black.cgColor
        legend.imageScaling = .scaleAxesIndependently
        legend.setAccessibilityLabel(NSLocalizedString("Color scale", comment: ""))
        if let raster = try? DCEMapPicture.image(rgb: DCEMapPlane.palette, width: 256, height: 1) {
            legend.image = NSImage(cgImage: raster, size: NSSize(width: 256, height: 14))
        }
        for image in [preview, legend] {
            image.setContentHuggingPriority(.defaultLow, for: .horizontal)
            image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        }
        legend.heightAnchor.constraint(equalToConstant: 14).isActive = true
        preview.setContentHuggingPriority(.init(1), for: .vertical)
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        status.identifier = NSUserInterfaceItemIdentifier("DCEMap.status")
        status.setAccessibilityLabel(NSLocalizedString("Map status", comment: "DCE"))
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let explanation = NSTextField(wrappingLabelWithString: NSLocalizedString(
            "Black indicates unavailable pixels. DICOM stores the RGB visualization only.", comment: ""))
        explanation.textColor = .secondaryLabelColor
        explanation.font = status.font
        let navigation = row(kind, NSTextField(labelWithString: label), slider, count)
        let limits = row(automatic, low, legend, high, unit)
        limits.distribution = .fill
        let settings = row(NSTextField(labelWithString: smoothing), sigma, NSTextField(labelWithString: cutoff), minimum)
        let actions = row(png, dicom, cancel)
        let body = NSStackView(views: [navigation, preview, limits, settings, restrict, explanation, status, actions])
        body.orientation = .vertical
        body.distribution = .fill
        body.alignment = .leading
        body.spacing = 9
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            body.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            preview.widthAnchor.constraint(equalTo: body.widthAnchor),
            navigation.widthAnchor.constraint(equalTo: body.widthAnchor),
            limits.widthAnchor.constraint(equalTo: body.widthAnchor),
            status.widthAnchor.constraint(equalTo: body.widthAnchor),
            explanation.widthAnchor.constraint(equalTo: body.widthAnchor)
        ])
        panel.contentMinSize = NSSize(width: max(600, max(actions.fittingSize.width, settings.fittingSize.width) + 32), height: 470)
    }

    @objc private func viewerClosed(_ note: Notification) {
        // No window is left to say on that an export was interrupted.
        viewer = nil
        close()
    }

    func windowWillClose(_ notification: Notification) {
        let interrupted = export != nil || savePanel != nil
        invalidate()
        let panel = savePanel
        savePanel = nil
        panel?.cancel(nil)
        if interrupted { tellSeriesInterruption() }
        NotificationCenter.default.removeObserver(self)
        Self.open = Self.open.filter { $0.value !== self }
    }

    private func receive(_ new: DCEContext, _ p: DCEParameters, phase: Int?, slice chosen: Int? = nil, force: Bool) {
        guard let viewer else { return }
        let index = new.synchronized ? Int(viewer.imageView().curImage) : chosen ?? awaitedSlice ?? slice
        if new.synchronized { maskPhase = Int(viewer.horos_curMovieIndex) }
        else if let phase { maskPhase = phase }
        let changed = force || p != parameters || index != slice || restrict.state == .on
        context = new
        parameters = p
        if let export {
            // The series has every slice, with the mask and the scale already
            // taken. Another slice or phase only waits for it to end.
            if force || index != slice || awaitedSlice != nil || (restrict.state == .on && maskPhase != export.phase) {
                awaitedSlice = index
            }
            if let reason = interruption(of: export) { interrupt(reason) }
            return
        }
        slice = index
        if changed { refresh() }
    }

    @objc private func move(_ sender: NSSlider) {
        guard let viewer else { return }
        let chosen = Int(sender.doubleValue.rounded())
        if export == nil { slice = chosen } else { awaitedSlice = chosen }
        context.navigate(phase: Int(viewer.horos_curMovieIndex), slice: chosen, in: viewer)
        guard export == nil else { return }
        outcome = ""
        refresh()
    }

    @objc private func adjust(_ sender: NSControl) {
        if sender === kind { automatic.state = .on }
        if export == nil { outcome = "" }
        settingsChanged()
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === minimum { hasCutoff = true }
        settingsChanged()
    }

    private func settingsChanged() {
        if export == nil { refresh() } else { interrupt(Interruption.settings) }
    }

    private func captured() -> Capture {
        Capture(slice: slice, phase: maskPhase, pixelRevision: pixelRevision, parameters: parameters, region: activeRegion)
    }

    /// Why what an export took is no longer what the viewer has. The series
    /// itself is checked by `DCEContext.isCurrent`.
    private func interruption(of capture: Capture) -> String? {
        if capture.pixelRevision != pixelRevision { return Interruption.pixels }
        if capture.parameters != parameters { return Interruption.settings }
        if let region = capture.region, let viewer,
           (try? self.region(slice: capture.slice, phase: capture.phase, in: viewer)) != region { return Interruption.regions }
        return nil
    }

    private func interrupt(_ reason: String) {
        // Turning or flipping the volume changes its pixels and its planes:
        // the window closes, and with the export still on the viewer says so.
        if let viewer, !context.isCurrent(in: viewer) {
            close()
            return
        }
        outcome = reason
        refresh()
    }

    /// This window closes with its series, so the viewer says it. A viewer that
    /// is closing cannot: its chart closes this window before `viewerClosed`.
    private func tellSeriesInterruption() {
        guard let viewer, !viewer.windowWillClose(), let window = viewer.window else { return }
        HorosAlertPanel.begin(withTitle: NSLocalizedString("DCE Maps", comment: ""), message: Interruption.series,
                              defaultButton: nil, alternateButton: nil, otherButton: nil, modalFor: window, completionHandler: nil)
    }

    private func tell() {
        status.stringValue = [outcome, progress].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func invalidate() {
        generation &+= 1
        work?.cancel()
        work = nil
        export = nil
        awaitedSlice = nil
        output = nil
        activeRegion = nil
        preview.image = nil
        png.isEnabled = false
        dicom.isEnabled = false
        cancel.isEnabled = false
        progress = ""
    }

    private func current(_ token: Int) -> Bool {
        guard token == generation, !Task.isCancelled, let viewer else { return false }
        guard context.isCurrent(in: viewer) else {
            close()
            return false
        }
        return true
    }

    private func number(_ field: NSTextField) throws -> Double {
        guard let value = ImageValueInput.decimal(field.stringValue) else { throw DCEMapPlane.Failure.invalidSettings }
        return value
    }

    private func settings() throws -> DCEMapPlane.Settings {
        guard metrics.indices.contains(kind.indexOfSelectedItem), smoothingValues.indices.contains(sigma.indexOfSelectedItem)
        else { throw DCEMapPlane.Failure.invalidSettings }
        let settings = DCEMapPlane.Settings(metric: metrics[kind.indexOfSelectedItem], parameters: parameters,
                                            sigma: smoothingValues[sigma.indexOfSelectedItem], minimumBaseline: try number(minimum))
        try settings.validate(phases: context.phaseCount)
        return settings
    }

    private func range() throws -> ClosedRange<Double>? {
        if automatic.state == .on { return nil }
        let lower = try number(low), upper = try number(high)
        guard lower < upper else { throw DCEMapPlane.Failure.invalidSettings }
        return lower...upper
    }

    /// The slice by the number the viewer writes on its images.
    @objc private func numberSlice() {
        count.stringValue = "\(context.shownNumber(of: slice).formatted()) / \(context.sliceCount.formatted())"
        slider.setAccessibilityValueDescription(count.stringValue)
    }

    private func refresh() {
        if let awaitedSlice { slice = awaitedSlice }
        invalidate()
        slider.integerValue = slice
        numberSlice()
        low.isEnabled = automatic.state != .on
        high.isEnabled = low.isEnabled
        if !low.isEnabled { low.stringValue = ""; high.stringValue = "" }
        unit.stringValue = ""
        let token = generation
        work = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(75))
                guard let self, let viewer = self.viewer, self.current(token) else { return }
                var settings = try self.settings()
                self.unit.stringValue = settings.metric.unit.isEmpty ? NSLocalizedString("Signal", comment: "") : settings.metric.unit
                let range = try self.range()
                self.progress = NSLocalizedString("Computing map…", comment: "")
                let mask = try self.region(slice: self.slice, phase: self.maskPhase, in: viewer)
                let source = try await self.source(slice: self.slice)
                if !self.hasCutoff {
                    let cutoff = try await DCEMapWorker.shared.backgroundCutoff(
                        source, baselineCount: settings.parameters.baselineCount)
                    guard self.current(token) else { return }
                    self.hasCutoff = true
                    self.minimum.stringValue = Self.text(cutoff)
                    settings = try self.settings()
                }
                let result = try await DCEMapWorker.shared.render(source, region: mask, settings: settings, scale: range)
                guard self.current(token), self.selectionMatches(mask, in: viewer) else { return }
                try self.display(result, mask: mask)
            } catch {
                guard let self, self.current(token) else { return }
                self.progress = self.message(error)
            }
        }
    }

    private func message(_ error: Error) -> String {
        switch error {
        case DCEMapPlane.Failure.missingTimes:
            return NSLocalizedString("Set the phase interval in ROI Enhancement to use this map.", comment: "")
        case DCEMapPlane.Failure.tooLarge:
            return NSLocalizedString("This series exceeds the map memory limit.", comment: "")
        case RegionError.empty:
            return NSLocalizedString("Draw an area ROI on the current slice and phase.", comment: "")
        default:
            return NSLocalizedString("Check the map settings and source images.", comment: "")
        }
    }

    private enum RegionError: Error { case empty }

    private func region(slice: Int, phase: Int, in viewer: ViewerController) throws -> [UInt8]? {
        guard restrict.state == .on else { return nil }
        guard let image = context.pix(phase: phase, slice: slice, in: viewer),
              let rois = ViewerROISlices(viewer, movie: phase)?.rois(at: slice) else { throw RegionError.empty }
        let width = image.pwidth, height = image.pheight
        let size = try DCEMapPlane.checkedSize(width: width, height: height, phases: context.phaseCount)
        var mask = [UInt8](repeating: 0, count: size)
        for roi in rois where roi.roiArea() > 0 {
            var locations: UnsafeMutablePointer<Float>?
            var n = 0
            let values = image.getROIValue(&n, roi, &locations)
            defer { free(values); free(locations) }
            guard let locations, values != nil, n > 0 else { continue }
            for i in 0..<n {
                let x = locations[2 * i], y = locations[2 * i + 1]
                guard x >= 0, x < Float(width), y >= 0, y < Float(height) else { continue }
                mask[Int(y) * width + Int(x)] = 1
            }
        }
        guard mask.contains(1) else { throw RegionError.empty }
        return mask
    }

    /// The chart coalesces changes. A worker can finish after the viewer
    /// moved but before that update, even with the original series open.
    private func selectionMatches(_ mask: [UInt8]?, in viewer: ViewerController) -> Bool {
        if context.synchronized {
            let z = Int(viewer.imageView().curImage)
            let phase = Int(viewer.horos_curMovieIndex)
            if z != slice || (restrict.state == .on && phase != maskPhase) {
                slice = z
                maskPhase = phase
                refresh()
                return false
            }
        }
        do {
            if try region(slice: slice, phase: maskPhase, in: viewer) == mask { return true }
        } catch { /* Refresh below reports a missing or incompatible ROI. */ }
        refresh()
        return false
    }

    private func canExport(_ token: Int) -> Bool {
        guard current(token), let viewer, output != nil else { return false }
        return selectionMatches(activeRegion, in: viewer)
    }

    /// Asked again before the series is published, whatever slice is shown.
    private func stands(_ capture: Capture, _ token: Int) -> Bool {
        guard current(token) else { return false }
        if let reason = interruption(of: capture) {
            interrupt(reason)
            return false
        }
        return true
    }

    private func source(slice z: Int) async throws -> DCEMapSource {
        guard let viewer, let first = context.pix(phase: 0, slice: z, in: viewer) else { throw CancellationError() }
        let width = first.pwidth, height = first.pheight
        let size = try DCEMapPlane.checkedSize(width: width, height: height, phases: context.phaseCount)
        var frames: [[Float]] = []
        for t in 0..<context.phaseCount {
            if t % 4 == 0 { await Task.yield() }
            try Task.checkCancellation()
            guard let pix = context.pix(phase: t, slice: z, in: viewer), pix.pwidth == width, pix.pheight == height,
                  !pix.isRGB, !pix.thickSlabVRActivated(), let samples = pix.fImage else {
                throw DCEMapPlane.Failure.incompatibleInput
            }
            frames.append(Array(UnsafeBufferPointer(start: samples, count: size)))
        }
        return DCEMapSource(width: width, height: height, spacingRatio: first.pixelSpacingX / first.pixelSpacingY, frames: frames)
    }

    /// As `number` reads it back.
    private static func text(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.significantDigits(1...15)))
    }

    private func display(_ picture: DCEMapPicture, mask: [UInt8]?) throws {
        guard picture.validCount > 0 else {
            progress = NSLocalizedString("No valid pixels in this map.", comment: "")
            return
        }
        let raster = try picture.image()
        preview.image = NSImage(cgImage: raster, size: NSSize(width: Double(picture.width) * picture.spacingRatio,
                                                              height: Double(picture.height)))
        if automatic.state == .on {
            low.stringValue = Self.text(picture.scale.lowerBound)
            high.stringValue = Self.text(picture.scale.upperBound)
        }
        output = picture
        activeRegion = mask
        png.isEnabled = true
        dicom.isEnabled = true
        progress = ""
    }

    @objc private func savePNG(_ sender: Any?) {
        guard let window, let picture = output, canExport(generation) else { return }
        let capture = captured()
        outcome = ""
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "DCE-\(metrics[kind.indexOfSelectedItem].rawValue)-\(context.shownNumber(of: slice)).png"
        savePanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.savePanel = nil
            guard response == .OK, let url = panel.url, let viewer = self.viewer else { return }
            guard self.context.isCurrent(in: viewer) else {
                self.tellSeriesInterruption()
                self.close()
                return
            }
            // The picture and its name are those of the slice at the click.
            if let reason = self.interruption(of: capture) {
                self.outcome = reason
                return
            }
            do {
                let bitmap = NSBitmapImageRep(cgImage: try picture.image())
                guard let data = bitmap.representation(using: .png, properties: [:]) else { throw DCEMapExport.Failure.write }
                try data.write(to: url, options: .atomic)
            } catch {
                self.outcome = NSLocalizedString("Could not save PNG.", comment: "")
            }
        }
    }

    @objc private func cancelJob(_ sender: Any?) {
        outcome = ""
        refresh()
    }

    @objc private func exportDICOM(_ sender: Any?) {
        guard export == nil, let viewer, let picture = output,
              canExport(generation), let settings = try? settings() else { return }
        let token = generation
        let capture = captured()
        export = capture
        outcome = ""
        png.isEnabled = false
        dicom.isEnabled = false
        cancel.isEnabled = true
        work = Task { [weak self] in
            guard let self, self.current(token) else { return }
            defer { if token == self.generation { self.finishExport() } }
            do {
                let batch = try DCEMapExport(viewer: viewer, context: self.context, settings: settings, scale: picture.scale)
                defer { batch.discardStaging() }
                for z in 0..<self.context.sliceCount {
                    self.progress = "DICOM  \(z + 1) / \(self.context.sliceCount)"
                    let source = try await self.source(slice: z)
                    let result = try await DCEMapWorker.shared.render(source, region: capture.region, settings: settings, scale: picture.scale)
                    guard self.current(token) else { return }
                    try autoreleasepool {
                        try batch.append(rgb: result.rgb, slice: z, viewer: viewer, context: self.context)
                    }
                }
                await Task.yield()
                guard self.current(token) else { return }
                try await batch.commit(viewer: viewer, context: self.context) { self.stands(capture, token) }
                self.outcome = NSLocalizedString("RGB series added to the source study.", comment: "")
            } catch {
                guard self.current(token) else { return }
                self.outcome = NSLocalizedString("The RGB series could not be added to the source study.", comment: "")
            }
        }
    }

    /// The export ended by itself. Show the slice that waited for it, or the
    /// one that a playing viewer reached without the chart announcing it.
    private func finishExport() {
        export = nil
        cancel.isEnabled = false
        progress = ""
        guard awaitedSlice == nil else {
            refresh()
            return
        }
        guard let viewer, selectionMatches(activeRegion, in: viewer) else { return }
        png.isEnabled = true
        dicom.isEnabled = true
    }
}
