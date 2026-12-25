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
import IsiXROI

/// Shows the ROI Enhancement curves of a 2D viewer in a chart window of that
/// viewer, one for each viewer, or tells on the viewer's window why its series
/// has none. ROIEnhancementFilter finds this class by its Objective-C name.
@objc(ROIEnhancementChartPresenter)
final class ROIEnhancementChartPresenter: NSObject, ROIEnhancementPresenting {

    /// The chart window of each viewer that has one open.
    @MainActor private static var charts: [ObjectIdentifier: ROIEnhancementChartWindowController] = [:]

    static func present(for viewer: AnyObject) -> ROIEnhancement.Result? {
        guard Thread.isMainThread, let viewer = viewer as? ViewerController else { return nil }
        return MainActor.assumeIsolated { show(for: viewer) }
    }

    /// Measures the ROIs of the image `viewer` shows. With curves, they go to
    /// the viewer's chart window, opened if it has none and brought forward.
    /// Without, the reason is told in a sheet on the viewer's window. nil for
    /// a viewer without a window.
    @MainActor static func show(for viewer: ViewerController) -> ROIEnhancement.Result? {
        guard let viewerWindow = viewer.window else { return nil }
        if let existing = chart(of: viewer), !existing.context.isCurrent(in: viewer) { existing.close() }
        let open = chart(of: viewer)
        let context = open?.context ?? DCEContext(viewer: viewer)
        let measured = ViewerROIEnhancement.measurement(of: viewer,
            at: context.synchronized ? nil : open?.controls.selected, timeline: open?.controls.timeline ?? context.timeline)
        guard measured.code == .success else {
            // A chart left open follows its viewer. One that keeps the curves
            // of this image, measured in another phase, is the answer, and is
            // brought forward; otherwise it says the same in the place of its
            // curves.
            if let open, open.show(measured) {
                open.window?.orderFront(nil)
                return measured.result
            }
            let maps = measured.code == .missingROI && context.failure == nil
            HorosAlertPanel.begin(withTitle: ViewerROIEnhancement.title, message: measured.reason,
                                  defaultButton: NSLocalizedString("OK", comment: ""),
                                  alternateButton: maps ? NSLocalizedString("DCE Maps…", comment: "") : nil, otherButton: nil,
                                  modalFor: viewerWindow) { [weak viewer] response in
                MainActor.assumeIsolated {
                    guard maps, response == HorosAlertPanel.alternateResponse, let viewer,
                          context.isCurrent(in: viewer), let window = viewer.window else { return }
                    let panel = chart(of: viewer) ?? ROIEnhancementChartWindowController(viewer: viewer, attachedTo: window, context: context)
                    charts[ObjectIdentifier(viewer)] = panel
                    panel.show(ViewerROIEnhancement.measurement(of: viewer, timeline: panel.controls.timeline))
                    panel.window?.orderFront(nil)
                    panel.openMaps()
                }
            }
            return measured.result
        }
        let chart = open ?? ROIEnhancementChartWindowController(viewer: viewer, attachedTo: viewerWindow, context: context)
        charts[ObjectIdentifier(viewer)] = chart
        chart.show(measured)
        chart.window?.orderFront(nil)
        return measured.result
    }

    /// The open chart of `viewer`. A chart whose viewer is gone is forgotten:
    /// another viewer may come to have its identifier.
    @MainActor static func chart(of viewer: ViewerController) -> ROIEnhancementChartWindowController? {
        let key = ObjectIdentifier(viewer)
        guard let chart = charts[key] else { return nil }
        if chart.viewer === viewer { return chart }
        charts[key] = nil
        return nil
    }

    @MainActor static func forget(_ chart: ROIEnhancementChartWindowController) {
        charts = charts.filter { $0.value !== chart }
    }
}

/// What a chart draws: the curves of each ROI with the ROI's colour, what
/// their times are and the unit of their values; or, without curves, the
/// reason. The times are those shown and exported: phases without a time are
/// counted from 1, as the viewer counts them.
struct ROIEnhancementChartContent {
    var series: [ROIEnhancementChart.Series] = []
    /// The colour of the ROI of each curve. The chart draws the curves of
    /// ROIs that share one in colours of its own (`ROIEnhancementChartView.curveColours`).
    var colours: [NSColor] = []
    var timeAxis = ROIEnhancementChart.TimeAxis.phase
    var unit = ""
    var message = ""

    init() {}

    @MainActor init(_ measured: ViewerROIEnhancement.Measurement) {
        let axis: ROIEnhancementChart.TimeAxis = measured.timesInSeconds ? .seconds : .phase
        series = measured.curves.map { curve in
            ROIEnhancementChart.Series(name: curve.name, samples: curve.samples.map {
                ROIEnhancementChart.Sample(time: ROIEnhancementChart.shownTime($0.timeSeconds, axis: axis),
                                           minimum: $0.min, mean: $0.mean, maximum: $0.max)
            })
        }
        colours = measured.colours
        timeAxis = axis
        unit = measured.unit
        message = measured.reason
    }
}

/// The chart window of one viewer: a panel above the viewer's window, which
/// stays the main window, so that the viewer's menus go on applying to it.
/// The chart follows the viewer: it is measured again when a ROI of the image
/// shown changes, when a ROI is added to that image or leaves it and when the
/// viewer shows another image, and it closes with the viewer. A ROI added or
/// removed anywhere else, in another viewer or on another image, measures
/// nothing: the notices of both say nothing of the viewer, so the ROIs of
/// the image shown are compared with those the curves were measured from.
///
/// Measuring reads every ROI on every phase, so it is spaced out: a ROI edit
/// is measured at once, and again no sooner than `roiInterval` later, so that
/// a ROI being dragged is followed; images that change one after the other, in
/// a scroll, are measured no more often than every `imageInterval`, the last
/// one always; and while the viewer plays its images or its phases nothing is
/// measured for them until it stops, when the image it stops on is.
@MainActor
final class ROIEnhancementChartWindowController: NSWindowController, NSWindowDelegate {
    private(set) weak var viewer: ViewerController?
    private weak var viewerWindow: NSWindow?
    let context: DCEContext
    let controls: DCEChartControls
    private var sourcePoll: Timer?
    let chartView = ROIEnhancementChartView(frame: NSRect(x: 0, y: 0, width: 560, height: 340))
    let exportButton = NSButton(title: NSLocalizedString("Export CSV…", comment: "ROI Enhancement chart: save the curves shown as CSV"),
                                target: nil, action: nil)
    private var ended = false
    /// A save sheet may outlive an in-place edit of the same series.
    private var pixelRevision = 0
    /// The curves last measured and where the viewer was then: what the chart
    /// goes on showing on another phase of that image, where the ROI is not
    /// (`ROIEnhancementChart.keepsCurves`).
    private var lastCurves: (content: ROIEnhancementChartContent, place: ROIEnhancementChart.Place?, rois: [ObjectIdentifier])?

    /// The image and the phase a viewer shows, the image itself and the
    /// number of phases, with the ROIs of that image there, by identity: what
    /// the curves are measured from. The image itself tells a series loaded
    /// in the viewer's place, at the same index.
    private struct Shown: Equatable {
        var slice: Int
        var phase: Int
        var phases: Int
        var image: ObjectIdentifier?
        var rois: [ObjectIdentifier]
    }

    /// What the viewer showed when the curves were last measured.
    private var measuredFrom: Shown?

    private func shown() -> Shown? {
        guard let viewer, let view = viewer.imageView() else { return nil }
        let slice = context.synchronized ? Int(view.curImage) : controls.selected.slice
        let phase = context.synchronized ? Int(viewer.horos_curMovieIndex) : controls.selected.phase
        let rois = ViewerROISlices(viewer, movie: phase)?.rois(at: slice) ?? []
        let image = context.synchronized ? view.curDCM : context.pix(phase: phase, slice: slice, in: viewer)
        return Shown(slice: slice, phase: phase, phases: Int(viewer.maxMovieIndex()), image: image.map { ObjectIdentifier($0) },
                     rois: rois.map { ObjectIdentifier($0) })
    }

    /// Whether the viewer shows something else than what the curves were
    /// measured from: another image or phase, another series, or other ROIs
    /// on the image.
    private var showsAnotherImage: Bool {
        guard measuredFrom != nil, shown() == measuredFrom else { return true }
        guard let viewer, let kept = lastCurves, let place = kept.place else { return false }
        let rois = ViewerROISlices(viewer, movie: place.phase)?.rois(at: place.slice) ?? []
        return rois.map(ObjectIdentifier.init) != kept.rois
    }

    /// The least time between two measurements, in seconds, after a ROI edit
    /// and after a change of image.
    static let roiInterval = 0.05
    static let imageInterval = 0.25

    /// The measurement to come, and when; `.infinity` when none is.
    private var pending: Timer?
    private var pendingDue = TimeInterval.infinity
    /// A ROI edit waits to be measured: it is, even while the viewer plays.
    private var roiEditPending = false
    /// When the curves were last measured, in the time since the system started.
    private var lastMeasured = -TimeInterval.infinity
    /// How many times the curves of this chart were measured: what a check of
    /// the spacing counts.
    @objc private(set) var measurementCount = 0

    init(viewer: ViewerController, attachedTo viewerWindow: NSWindow, context: DCEContext) {
        self.viewer = viewer
        self.viewerWindow = viewerWindow
        self.context = context
        self.controls = DCEChartControls(context: context)
        let width = min(1080, max(680, (viewerWindow.screen?.visibleFrame.width ?? 1120) - 40))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 590),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentMinSize = NSSize(width: 680, height: 470)
        super.init(window: panel)
        panel.delegate = self

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 590))
        chartView.translatesAutoresizingMaskIntoConstraints = false
        controls.view.translatesAutoresizingMaskIntoConstraints = false
        controls.changed = { [weak self] in self?.measure() }
        controls.navigated = { [weak self] in self?.navigate() }
        controls.maps.target = self
        controls.maps.action = #selector(openMaps)
        controls.csv.target = self
        controls.csv.action = #selector(exportCSV(_:))
        controls.png.target = self
        controls.png.action = #selector(exportCSV(_:))
        exportButton.target = self
        exportButton.action = #selector(exportCSV(_:))
        let buttons = NSStackView(views: [controls.maps, controls.csv, controls.png, exportButton])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(chartView)
        content.addSubview(controls.view)
        content.addSubview(buttons)
        NSLayoutConstraint.activate([
            chartView.topAnchor.constraint(equalTo: content.topAnchor),
            chartView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chartView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.view.topAnchor.constraint(equalTo: chartView.bottomAnchor, constant: 8),
            controls.view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            controls.view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            buttons.topAnchor.constraint(equalTo: controls.view.bottomAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        panel.contentView = content

        // Over the lower trailing corner of the viewer's window, where it hides the least of the image.
        let host = viewerWindow.frame
        panel.setFrameOrigin(NSPoint(x: max(host.minX, host.maxX - panel.frame.width - 40), y: host.minY + 40))
        viewerWindow.addChildWindow(panel, ordered: .above)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(roiChanged(_:)), name: .OsirixROIChange, object: nil)
        center.addObserver(self, selector: #selector(roiListChanged(_:)), name: .OsirixAddROI, object: nil)
        center.addObserver(self, selector: #selector(roiListChanged(_:)), name: .OsirixROIRemovedFromArray, object: nil)
        center.addObserver(self, selector: #selector(roiListChanged(_:)), name: .OsirixRemoveROI, object: nil)
        center.addObserver(self, selector: #selector(imageChanged(_:)), name: .OsirixDCMUpdateCurrentImage, object: nil)
        center.addObserver(self, selector: #selector(volumeChanged(_:)), name: .OsirixUpdateVolumeData, object: nil)
        center.addObserver(self, selector: #selector(viewerWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: viewerWindow)

        // A replacement with the same slice and phase may emit no change
        // notification, especially when synchronization has been disabled.
        sourcePoll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { return }
                guard let viewer = self.viewer, self.context.isCurrent(in: viewer) else { self.close(); return }
                if self.context.synchronized && self.showsAnotherImage { self.scheduleRefresh(afterROIEdit: false) }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Draws what was just measured and names the window after the viewer's.
    /// Where the viewer shows no ROI, on another phase of the image whose
    /// curves the chart has, those stay, with their export; elsewhere the
    /// reason takes their place. Answers whether the chart shows curves.
    @discardableResult
    func show(_ measured: ViewerROIEnhancement.Measurement) -> Bool {
        guard !ended, let viewer, context.isCurrent(in: viewer) else { close(); return false }
        // The menu can present a measurement before a queued edit refresh.
        // A retained curve from another phase must also use the new pixels.
        refreshRetainedCurves(in: viewer)
        roiEditPending = false
        lastMeasured = ProcessInfo.processInfo.systemUptime
        measuredFrom = shown()
        measurementCount += 1
        let content = ROIEnhancementChartContent(measured)
        if !content.series.isEmpty {
            lastCurves = (content, measured.place, measuredFrom?.rois ?? [])
            chartView.content = content
        } else if measured.code == .missingROI, let kept = lastCurves,
                  ROIEnhancementChart.keepsCurves(measuredAt: kept.place, nowAt: measured.place) {
            var retained = kept.content
            let times = controls.timeline.seconds
            retained.timeAxis = times == nil ? .phase : .seconds
            for i in retained.series.indices {
                for j in retained.series[i].samples.indices {
                    retained.series[i].samples[j].time = times?[j] ?? Double(j + 1)
                }
            }
            chartView.content = retained
        } else {
            // The curves of an image are forgotten where they were measured,
            // once its ROI is gone, and with a series that cannot be measured;
            // not on another image, from which the viewer may come back.
            if measured.code != .missingROI || measured.place == lastCurves?.place { lastCurves = nil }
            chartView.content = content
        }
        exportButton.isEnabled = !chartView.content.series.isEmpty
        controls.display(chartView.content, at: measured.place)
        DCEMaps.update(viewer: viewer, context: context.failure == nil ? context : nil,
                       parameters: controls.parameters, phase: controls.selected.phase)
        window?.title = ROIEnhancementChart.windowTitle(feature: ViewerROIEnhancement.title, viewerTitle: viewerWindow?.title ?? "")
        return !chartView.content.series.isEmpty
    }

    @objc func openMaps() {
        guard !ended, let viewer, context.isCurrent(in: viewer), let parameters = controls.parameters else { return }
        DCEMaps.present(viewer: viewer, context: context, parameters: parameters,
                        phase: controls.selected.phase, slice: controls.selected.slice)
    }

    private func navigate() {
        guard let viewer else { return }
        let place = controls.selected
        context.navigate(phase: place.phase, slice: place.slice, in: viewer)
        measure()
    }

    private func measure() {
        guard !ended, let viewer, context.isCurrent(in: viewer) else { close(); return }
        show(ViewerROIEnhancement.measurement(of: viewer, at: context.synchronized ? nil : controls.selected,
                                              timeline: controls.timeline))
    }

    // MARK: - Following the viewer

    /// A filter can replace samples without changing image identity or geometry.
    /// Every phase contributes to the curves, even with synchronization off.
    @objc nonisolated private func volumeChanged(_ note: Notification) {
        guard let object = note.object as AnyObject? else { return }
        let list = ObjectIdentifier(object)
        if Thread.isMainThread {
            MainActor.assumeIsolated { pixelsChanged(in: list) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.pixelsChanged(in: list) }
        }
    }

    private func pixelsChanged(in list: ObjectIdentifier) {
        guard !ended, let viewer, (0..<Int(viewer.maxMovieIndex())).contains(where: {
            viewer.pixList($0).map(ObjectIdentifier.init) == list
        }) else { return }
        pixelRevision &+= 1
        DCEMaps.pixelsChanged(in: viewer)
        // A revert notifies once per phase. Withdraw old results immediately
        // and coalesce the measurements as for edits of the source ROI.
        if !chartView.content.series.isEmpty {
            chartView.content = ROIEnhancementChartContent()
            controls.display(chartView.content, at: nil)
            exportButton.isEnabled = false
        }
        scheduleRefresh(afterROIEdit: true)
    }

    /// A ROI changed: only one of the image shown changes the curves. Dragging
    /// a ROI announces every step.
    @objc private func roiChanged(_ note: Notification) {
        guard let roi = note.object as? ROI, let current = shown(),
              current.rois.contains(ObjectIdentifier(roi)) || lastCurves?.rois.contains(ObjectIdentifier(roi)) == true else { return }
        scheduleRefresh(afterROIEdit: true)
    }

    /// A ROI was added to a list, is leaving one or left one, or is being
    /// deallocated, in any viewer and on whatever thread releases it last:
    /// nothing of it is read. Once the list has changed, the curves are
    /// measured again if the ROIs of the image this viewer shows are no
    /// longer those they were measured from.
    @objc nonisolated private func roiListChanged(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.ended, self.showsAnotherImage else { return }
                self.scheduleRefresh(afterROIEdit: true)
            }
        }
    }

    /// The viewer's view announces its image at each change of image or
    /// phase, and also at each change of its zoom, pan, rotation or colour
    /// table: those that another viewer hands on to it while a ROI is drawn
    /// there, for one. Only another image, or other ROIs on it, are measured.
    @objc private func imageChanged(_ note: Notification) {
        guard let view = note.object as? DCMView, let viewer, viewer.imageView() === view,
              context.synchronized, showsAnotherImage else { return }
        scheduleRefresh(afterROIEdit: false)
    }

    @objc private func viewerWindowWillClose(_ note: Notification) {
        close()
    }

    /// Whether the viewer is playing its images or its phases: each frame
    /// announces a new image.
    private static func isPlaying(_ viewer: ViewerController) -> Bool {
        viewer.horos_timer != nil || viewer.isPlaying4D()
    }

    /// Asks for a measurement: as soon as its interval since the last one has
    /// passed, and never inside the notification, which a ROI sends before it
    /// leaves its list. Whatever is announced before then is measured with it.
    private func scheduleRefresh(afterROIEdit: Bool) {
        guard !ended else { return }
        if afterROIEdit { roiEditPending = true }
        let now = ProcessInfo.processInfo.systemUptime
        let due = max(now, lastMeasured + (afterROIEdit ? Self.roiInterval : Self.imageInterval))
        if due < pendingDue { arm(at: due, now: now) }
    }

    /// The timer runs in the common modes: a ROI is dragged, and a slider
    /// moved, in a tracking loop.
    private func arm(at due: TimeInterval, now: TimeInterval) {
        pending?.invalidate()
        pendingDue = due
        let timer = Timer(timeInterval: max(0, due - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pending = timer
    }

    private func refresh() {
        pending = nil
        pendingDue = .infinity
        guard !ended else { return }
        guard let viewer, !viewer.windowWillClose() else {
            close()
            return
        }
        // A viewer that plays shows a new image at every frame: the curves
        // wait for it to stop, and are looked at again then.
        if !roiEditPending, Self.isPlaying(viewer) {
            let now = ProcessInfo.processInfo.systemUptime
            arm(at: now + Self.imageInterval, now: now)
            return
        }
        // Images that came back, before their turn, to the one the curves
        // were measured from have nothing new to measure.
        if !roiEditPending, !showsAnotherImage { return }
        measure()
    }

    private func refreshRetainedCurves(in viewer: ViewerController) {
        // A curve retained on a different phase still belongs to its original
        // ROI. Follow edits and deletions there even with viewer sync off.
        if let retained = lastCurves, var place = retained.place, let current = shown(),
           current.phase != place.phase || current.slice != place.slice {
            func identities(_ location: ROIEnhancementChart.Place) -> [ObjectIdentifier] {
                let rois = ViewerROISlices(viewer, movie: location.phase)?.rois(at: location.slice) ?? []
                return rois.map(ObjectIdentifier.init)
            }
            var ids = identities(place)
            if roiEditPending || ids != retained.rois {
                // A shared ROI may have been removed from the phase last
                // displayed while remaining on the one it was drawn in.
                if ids.isEmpty {
                    for phase in 0..<context.phaseCount {
                        let candidate = ROIEnhancementChart.Place(slice: place.slice, phase: phase)
                        let original = identities(candidate)
                        if original.contains(where: retained.rois.contains) {
                            place = candidate
                            ids = original
                            break
                        }
                    }
                }
                let previous = ViewerROIEnhancement.measurement(of: viewer, at: place, timeline: controls.timeline)
                lastCurves = previous.curves.isEmpty ? nil : (ROIEnhancementChartContent(previous), place, ids)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !ended else { return }
        ended = true
        pending?.invalidate()
        pending = nil
        sourcePoll?.invalidate()
        sourcePoll = nil
        if let viewer { DCEMaps.update(viewer: viewer, context: nil, parameters: nil) }
        NotificationCenter.default.removeObserver(self)
        if let window { window.parent?.removeChildWindow(window) }
        ROIEnhancementChartPresenter.forget(self)
    }

    // MARK: - Export

    func pngData() -> Data? {
        chartView.layoutSubtreeIfNeeded()
        guard !chartView.content.series.isEmpty,
              let bitmap = chartView.bitmapImageRepForCachingDisplay(in: chartView.bounds) else { return nil }
        chartView.cacheDisplay(in: chartView.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Keep the original five-column export separate from the DCE table.
    @objc private func exportCSV(_ sender: Any?) {
        guard !ended, let viewer, context.isCurrent(in: viewer), let window, !chartView.content.series.isEmpty else { return }
        if showsAnotherImage || roiEditPending { measure() }
        guard !chartView.content.series.isEmpty else { return }
        let revision = pixelRevision
        let series = chartView.content.series
        let timeAxis = chartView.content.timeAxis
        let seriesName = (viewer.fileList()?.firstObject as? DicomImage)?.series?.name ?? ""
        let panel = NSSavePanel()
        panel.canSelectHiddenExtension = false
        let png = (sender as? NSButton) === controls.png
        let metrics = (sender as? NSButton) === controls.csv
        let file = ROIEnhancementChart.fileName(seriesName: seriesName)
        let stem = String(file.dropLast(4))
        let data: Data?
        if png { data = pngData() }
        else if metrics { data = controls.metricsFile() }
        else { data = ROIEnhancementChart.file(series, axis: timeAxis) }
        guard let data else { return }
        panel.allowedContentTypes = png ? [.png] : [.commaSeparatedText]
        panel.nameFieldStringValue = png ? stem + ".png" : (metrics ? stem + " DCE.csv" : file)
        panel.beginSheetModal(for: window) { [weak self] result in
            MainActor.assumeIsolated {
                guard result == .OK, let url = panel.url, let self, !self.ended, self.pixelRevision == revision,
                      let source = self.viewer, self.context.isCurrent(in: source) else { return }
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    ViewerROICSVExport.presentError(error)
                }
            }
        }
    }
}

/// Draws the curves: for each ROI, in its colour, the mean as a line with a
/// point at each phase and the range from minimum to maximum as a lighter
/// band; time across, pixel value up, the legend below.
final class ROIEnhancementChartView: NSView {
    var content = ROIEnhancementChartContent() {
        didSet { needsDisplay = true }
    }

    private static let labelFont = NSFont.systemFont(ofSize: 10)
    private static let legendFont = NSFont.systemFont(ofSize: 11)
    private static let swatchWidth: CGFloat = 18
    private static let legendRowHeight: CGFloat = 16

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { true }

    private var labelAttributes: [NSAttributedString.Key: Any] {
        [.font: Self.labelFont, .foregroundColor: NSColor.secondaryLabelColor]
    }

    private var legendAttributes: [NSAttributedString.Key: Any] {
        [.font: Self.legendFont, .foregroundColor: NSColor.labelColor]
    }

    /// The entries of the legend: each ROI by its name, then what the line and the band are.
    private var legendTitles: [String] {
        content.series.map(\.name) + [
            NSLocalizedString("Mean (ROI statistic)", value: "Mean", comment: "ROI Enhancement chart legend: the line"),
            NSLocalizedString("Min (ROI statistic)", value: "Min", comment: "ROI Enhancement chart legend: the lower edge of the band")
                + " – " + NSLocalizedString("Max (ROI statistic)", value: "Max", comment: "ROI Enhancement chart legend: the upper edge of the band"),
        ]
    }

    /// The colour each curve is drawn in, and shown with in the legend: its
    /// ROI's own, unless other ROIs of the chart have the same one; those get
    /// one each from the chart's palette, in its step for the appearance.
    var curveColours: [NSColor] {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let own = content.colours.map { $0.usingColorSpace(.sRGB) }
        let known = own.compactMap { $0 }
        guard known.count == own.count else { return content.colours }
        let chosen = ROIEnhancementChart.curveColours(own: known.map {
            ROIEnhancementChart.Colour(red: Double($0.redComponent), green: Double($0.greenComponent), blue: Double($0.blueComponent))
        }, dark: dark)
        return zip(content.colours, zip(known, chosen)).map { original, pair in
            let (converted, colour) = pair
            let kept = ROIEnhancementChart.Colour(red: Double(converted.redComponent), green: Double(converted.greenComponent),
                                                  blue: Double(converted.blueComponent)) == colour
            return kept ? original : NSColor(srgbRed: CGFloat(colour.red), green: CGFloat(colour.green), blue: CGFloat(colour.blue), alpha: 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        guard let time = ROIEnhancementChart.timeAxis(of: content.series, kind: content.timeAxis),
              let value = ROIEnhancementChart.valueAxis(of: content.series) else {
            drawMessage()
            return
        }

        let margin: CGFloat = 14
        let titles = legendTitles
        let colours = curveColours
        func colour(at index: Int) -> NSColor {
            index < colours.count ? colours[index] : NSColor.secondaryLabelColor
        }
        let widths = titles.map { Self.swatchWidth + 4 + ceil(($0 as NSString).size(withAttributes: legendAttributes).width) }
        let placements = ROIEnhancementChart.legend(widths: widths.map(Double.init), spacing: 16, available: Double(bounds.width - 2 * margin))
        let legendHeight = CGFloat((placements.last?.row ?? 0) + 1) * Self.legendRowHeight

        let valueLabels = value.ticks.map { value.label($0) }
        let valueLabelWidth = valueLabels.map { ceil(($0 as NSString).size(withAttributes: labelAttributes).width) }.max() ?? 0
        let plot = NSRect(x: margin + valueLabelWidth + 8, y: margin + legendHeight + 40,
                          width: bounds.width - 2 * margin - valueLabelWidth - 14,
                          height: bounds.height - 2 * margin - legendHeight - 40 - 14)
        guard plot.width > 20, plot.height > 20 else { return }
        func point(_ unit: ROIEnhancementChart.Point) -> NSPoint {
            NSPoint(x: plot.minX + plot.width * CGFloat(unit.x), y: plot.minY + plot.height * CGFloat(unit.y))
        }

        // The marks of the values, each with a line across the plot.
        NSColor.separatorColor.setStroke()
        for (tick, label) in zip(value.ticks, valueLabels) {
            let y = plot.minY + plot.height * CGFloat(value.position(of: tick))
            NSBezierPath.strokeLine(from: NSPoint(x: plot.minX, y: y), to: NSPoint(x: plot.maxX, y: y))
            let size = (label as NSString).size(withAttributes: labelAttributes)
            (label as NSString).draw(at: NSPoint(x: plot.minX - 6 - size.width, y: y - size.height / 2), withAttributes: labelAttributes)
        }
        // The marks of the times.
        NSColor.secondaryLabelColor.setStroke()
        for tick in time.ticks {
            let x = plot.minX + plot.width * CGFloat(time.position(of: tick))
            NSBezierPath.strokeLine(from: NSPoint(x: x, y: plot.minY), to: NSPoint(x: x, y: plot.minY - 4))
            let label = time.label(tick) as NSString
            let size = label.size(withAttributes: labelAttributes)
            label.draw(at: NSPoint(x: x - size.width / 2, y: plot.minY - 6 - size.height), withAttributes: labelAttributes)
        }
        let axes = NSBezierPath()
        axes.move(to: NSPoint(x: plot.minX, y: plot.maxY))
        axes.line(to: NSPoint(x: plot.minX, y: plot.minY))
        axes.line(to: NSPoint(x: plot.maxX, y: plot.minY))
        axes.stroke()

        // What each axis measures: the unit of the values above theirs, when
        // one is known, and seconds or phases under the times.
        if !content.unit.isEmpty {
            (content.unit as NSString).draw(at: NSPoint(x: plot.minX - 6 - valueLabelWidth, y: plot.maxY + 4), withAttributes: labelAttributes)
        }
        let timeTitle = (content.timeAxis == .seconds ? NSLocalizedString("seconds", comment: "ROI Enhancement chart: the unit of the time axis")
                                                      : NSLocalizedString("4D phase", comment: "")) as NSString
        let timeTitleSize = timeTitle.size(withAttributes: labelAttributes)
        timeTitle.draw(at: NSPoint(x: plot.midX - timeTitleSize.width / 2, y: plot.minY - 22 - timeTitleSize.height), withAttributes: labelAttributes)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot.insetBy(dx: -3, dy: -3)).addClip()
        func drawSegment(_ series: ROIEnhancementChart.Series, ink: NSColor) {
            let band = ROIEnhancementChart.band(series, time: time, value: value).map(point)
            if band.count > 2 {
                let path = NSBezierPath()
                path.move(to: band[0])
                band.dropFirst().forEach { path.line(to: $0) }
                path.close()
                ink.withAlphaComponent(0.18).setFill()
                path.fill()
            }
            let mean = ROIEnhancementChart.line(series, .mean, time: time, value: value).map(point)
            guard let first = mean.first else { return }
            let line = NSBezierPath()
            line.lineWidth = 2
            line.lineJoinStyle = .round
            line.move(to: first)
            mean.dropFirst().forEach { line.line(to: $0) }
            ink.setStroke()
            line.stroke()
            ink.setFill()
            for sample in mean {
                NSBezierPath(ovalIn: NSRect(x: sample.x - 2.5, y: sample.y - 2.5, width: 5, height: 5)).fill()
            }
        }
        for (index, series) in content.series.enumerated() {
            let ink = colour(at: index)
            for segment in series.segments { drawSegment(segment, ink: ink) }
        }
        NSGraphicsContext.restoreGraphicsState()

        // The legend, its first row at the top.
        for (index, placement) in placements.enumerated() {
            let origin = NSPoint(x: margin + CGFloat(placement.x),
                                 y: margin + legendHeight - CGFloat(placement.row + 1) * Self.legendRowHeight)
            let swatch = NSRect(x: origin.x, y: origin.y + 3, width: Self.swatchWidth, height: 10)
            let isROI = index < content.series.count
            let swatchColour = isROI ? colour(at: index) : NSColor.secondaryLabelColor
            // The band stands for the range, the line for the mean; a ROI shows both.
            if isROI || index == titles.count - 1 {
                swatchColour.withAlphaComponent(isROI ? 0.18 : 0.3).setFill()
                swatch.fill()
            }
            if isROI || index == titles.count - 2 {
                swatchColour.setStroke()
                let line = NSBezierPath()
                line.lineWidth = 2
                line.move(to: NSPoint(x: swatch.minX, y: swatch.midY))
                line.line(to: NSPoint(x: swatch.maxX, y: swatch.midY))
                line.stroke()
            }
            (titles[index] as NSString).draw(at: NSPoint(x: swatch.maxX + 4, y: origin.y), withAttributes: legendAttributes)
        }
    }

    /// Without curves, the reason in their place.
    private func drawMessage() {
        guard !content.message.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                                                         .paragraphStyle: paragraph]
        let area = bounds.insetBy(dx: 24, dy: 24)
        let needed = (content.message as NSString).boundingRect(with: NSSize(width: area.width, height: .greatestFiniteMagnitude),
                                                                options: [.usesLineFragmentOrigin], attributes: attributes)
        (content.message as NSString).draw(with: NSRect(x: area.minX, y: area.midY - needed.height / 2, width: area.width, height: needed.height),
                                           options: [.usesLineFragmentOrigin], attributes: attributes)
    }
}
