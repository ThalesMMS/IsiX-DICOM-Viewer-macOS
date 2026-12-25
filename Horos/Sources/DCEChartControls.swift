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

extension DCEMetric {
    var title: String {
        switch self {
        case .baseline: NSLocalizedString("Baseline", comment: "Mean pre-contrast DCE signal")
        case .early: NSLocalizedString("Early enhancement", comment: "DCE")
        case .peak: NSLocalizedString("Peak enhancement", comment: "DCE")
        case .washIn: "Wash-in"
        case .timeToPeak: "TTP"
        case .washOut: "Wash-out"
        case .auc: "AUC"
        case .subtraction: NSLocalizedString("Subtraction", comment: "")
        }
    }
}

extension DCETimeline {
    var explanation: String {
        let label: String
        switch source {
        case .viewer: label = "4D · " + NSLocalizedString("Acquisition time", comment: "DCE")
        case .frameAcquisitionDateTime: label = "DICOM · " + NSLocalizedString("Frame acquisition date and time", comment: "DCE")
        case .acquisitionDateTime: label = "DICOM · " + NSLocalizedString("Acquisition date and time", comment: "DCE")
        case .acquisitionTime: label = "DICOM · " + NSLocalizedString("Acquisition time", comment: "DCE")
        case .database: label = NSLocalizedString("Database", comment: "")
        case .manual: label = NSLocalizedString("Manually", comment: "")
        case .index:
            let reason: String
            switch problem {
            case .repeated: reason = NSLocalizedString("Repeated times", comment: "DCE")
            case .invalid: reason = NSLocalizedString("Invalid interval", comment: "DCE")
            default: reason = NSLocalizedString("Missing times", comment: "DCE")
            }
            return NSLocalizedString("4D phase", comment: "") + " · " + reason
        }
        let timing = irregular ? " · " + NSLocalizedString("Irregular intervals", comment: "DCE") : ""
        return label + " · 0–" + (seconds?.last ?? 0).formatted(.number.precision(.fractionLength(0...6))) + " s" + timing
    }
}

private extension DCEFrame.Failure {
    /// `number` is the one the viewer writes on the images of the slice.
    func explanation(sliceNumber number: Int) -> String {
        let reason: String
        switch problem {
        case .phaseCount: return NSLocalizedString("DCE requires 3–256 phases.", comment: "DCE")
        case .sliceCount: reason = NSLocalizedString("Slice count", comment: "DCE mismatch")
        case .missing: reason = NSLocalizedString("No images", comment: "")
        case .rgb: reason = "RGB"
        case .slab: reason = NSLocalizedString("Thick Slab", comment: "")
        case .dimensions: reason = NSLocalizedString("Size", comment: "")
        case .spacing: reason = NSLocalizedString("Pixel spacing", comment: "DCE mismatch")
        case .orientation: reason = NSLocalizedString("Orientation", comment: "")
        case .position: reason = NSLocalizedString("Slice position", comment: "DCE mismatch")
        case .identity: reason = NSLocalizedString("Study", comment: "") + " / " + NSLocalizedString("Frame of reference UID", comment: "DCE")
        }
        return "DCE · " + NSLocalizedString("Unavailable", comment: "") + " · " + reason +
            " · " + NSLocalizedString("Phase", comment: "") + " \(phase + 1) · " +
            NSLocalizedString("Slice", comment: "") + " \(number)"
    }
}

/// DCE is measured from the exact mean curve that is drawn. The classic CSV
/// remains a separate export with the same columns and sample precision.
@MainActor final class DCEChartControls: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    let view = NSStackView()
    let maps = NSButton(title: NSLocalizedString("DCE Maps…", comment: "Open DCE maps"), target: nil, action: nil)
    let csv = NSButton(title: "DCE CSV…", target: nil, action: nil)
    let png = NSButton(title: "PNG…", target: nil, action: nil)
    let sync = NSButton(checkboxWithTitle: NSLocalizedString("Sync", comment: ""), target: nil, action: nil)
    let slice = NSPopUpButton(), phase = NSPopUpButton()
    let baseline = NSPopUpButton(), early = NSPopUpButton(), subtraction = NSPopUpButton()
    let interval = NSTextField(string: "")
    let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let warning = NSTextField(labelWithString: "")
    private let context: DCEContext
    private var unit = ""
    private(set) var results: [(name: String, values: DCEValues)] = []
    var changed: (() -> Void)?
    var navigated: (() -> Void)?

    var selected: ROIEnhancementChart.Place {
        .init(slice: slice.indexOfSelectedItem, phase: phase.indexOfSelectedItem)
    }

    var timeline: DCETimeline {
        let text = interval.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = ImageValueInput.interval(text)
        if text.isEmpty || value == 0 { return context.timeline }
        return context.timeline.overriding(interval: value ?? .nan, phases: context.phaseCount)
    }

    var parameters: DCEParameters? {
        guard context.failure == nil else { return nil }
        let candidate = DCEParameters(baselineCount: baseline.indexOfSelectedItem + 1,
                                      earlyPhase: early.indexOfSelectedItem + baseline.indexOfSelectedItem + 1,
                                      subtractionPhase: subtraction.indexOfSelectedItem, seconds: timeline.seconds)
        return candidate.valid(for: context.phaseCount) ? candidate : nil
    }

    init(context: DCEContext) {
        self.context = context
        super.init()
        sync.state = .on
        sync.identifier = .init("DCE.sync")
        sync.target = self
        sync.action = #selector(changeSync)
        let number = context.phaseCount
        func selector(_ menu: NSPopUpButton, _ id: String, _ count: Int, _ selected: Int,
                      _ title: String, _ action: Selector) -> [NSView] {
            menu.identifier = .init("DCE." + id)
            menu.setAccessibilityLabel(title)
            menu.addItems(withTitles: (0..<count).map { String($0 + 1) })
            if count > 0 { menu.selectItem(at: min(selected, count - 1)) }
            menu.controlSize = .small
            menu.target = self
            menu.action = action
            return [NSTextField(labelWithString: title), menu]
        }
        let sliceItems = selector(slice, "slice", context.sliceCount, 0, NSLocalizedString("Slice", comment: ""), #selector(move))
        let phaseItems = selector(phase, "phase", number, 0, NSLocalizedString("Phase", comment: ""), #selector(move))
        numberSlices()
        NotificationCenter.default.addObserver(self, selector: #selector(numbersChanged), name: ShownSliceNumber.changed, object: nil)
        let time = NSLocalizedString("Time Interval", comment: "") + " (s)"
        interval.identifier = .init("DCE.interval")
        interval.placeholderString = NSLocalizedString("Automatic", comment: "")
        interval.setAccessibilityLabel(time)
        interval.delegate = self
        interval.widthAnchor.constraint(equalToConstant: 88).isActive = true
        let reset = NSButton(title: NSLocalizedString("Automatic", comment: ""), target: self, action: #selector(resetClock))
        reset.controlSize = .small
        let details = NSButton(title: "", target: self, action: #selector(formulas))
        details.bezelStyle = .helpButton
        details.identifier = .init("DCE.formulas")
        details.setAccessibilityLabel(NSLocalizedString("DCE formulas", comment: "DCE"))
        let base = selector(baseline, "baseline", max(0, number - 1), number >= 4 ? 1 : 0, DCEMetric.baseline.title, #selector(changeBaseline))
        let first = selector(early, "early", 0, 0, DCEMetric.early.title, #selector(recalculate))
        let sub = selector(subtraction, "subtraction", number, number - 1, DCEMetric.subtraction.title, #selector(recalculate))
        changeBaseline()
        for field in [status, warning] {
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        status.textColor = .secondaryLabelColor
        warning.textColor = .systemOrange
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        table.identifier = .init("DCE.table")
        table.setAccessibilityLabel(NSLocalizedString("DCE from mean ROI signal", comment: "DCE"))
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 20
        table.delegate = self
        table.dataSource = self
        let names = ["ROI"] + DCEMetric.allCases.map(\.rawValue)
        for name in names {
            let column = NSTableColumn(identifier: .init(name))
            column.title = name
            table.addTableColumn(column)
        }
        scroll.documentView = table
        let navigation = NSStackView(views: sliceItems + phaseItems + [sync, NSTextField(labelWithString: time), interval, reset])
        let settings = NSStackView(views: base + first + sub + [details])
        let summary = NSStackView(views: [NSTextField(labelWithString: NSLocalizedString("DCE from mean ROI signal", comment: "")),
                                           status, warning])
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        for item in [navigation, settings, summary, scroll] { view.addArrangedSubview(item) }
        for stack in [navigation, settings, summary] {
            stack.alignment = .centerY
            stack.spacing = 6
            stack.detachesHiddenViews = false
        }
        NSLayoutConstraint.activate([
            summary.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: view.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 92)
        ])
        for (button, id) in [(maps, "maps"), (csv, "csv"), (png, "png")] {
            button.identifier = .init("DCE." + id)
            button.setAccessibilityLabel(button.title)
        }
    }

    /// The slices by the numbers the viewer writes on their images. Each
    /// item's place is the index of its slice in the stack.
    private func numberSlices() {
        for (index, item) in slice.itemArray.enumerated() { item.title = String(context.shownNumber(of: index)) }
        slice.synchronizeTitleAndSelectedItem()
    }

    @objc private func numbersChanged() {
        numberSlices()
        if let failure = context.failure {
            warning.stringValue = failure.explanation(sliceNumber: context.shownNumber(of: failure.slice))
            warning.toolTip = warning.stringValue
        }
    }

    @objc private func changeBaseline() {
        let prior = early.titleOfSelectedItem.flatMap(Int.init)
        early.removeAllItems()
        let count = baseline.indexOfSelectedItem + 1
        if count < context.phaseCount {
            early.addItems(withTitles: (count..<context.phaseCount).map { String($0 + 1) })
            early.selectItem(at: max(0, (prior ?? 0) - 1 - count))
        }
        changed?()
    }
    @objc private func changeSync() {
        context.synchronized = sync.state == .on
        changed?()
    }
    @objc private func move() { navigated?() }
    @objc private func recalculate() { changed?() }
    @objc private func resetClock() { interval.stringValue = ""; changed?() }
    func controlTextDidChange(_ obj: Notification) { changed?() }

    func display(_ content: ROIEnhancementChartContent, at place: ROIEnhancementChart.Place?) {
        if let place {
            if (0..<phase.numberOfItems).contains(place.phase) { phase.selectItem(at: place.phase) }
            if (0..<slice.numberOfItems).contains(place.slice) { slice.selectItem(at: place.slice) }
        }
        let params = parameters
        unit = content.unit.isEmpty ? "a.u." : content.unit
        status.stringValue = timeline.explanation
        warning.stringValue = context.failure.map { $0.explanation(sliceNumber: context.shownNumber(of: $0.slice)) } ?? ""
        warning.toolTip = warning.stringValue
        status.toolTip = status.stringValue
        for menu in [baseline, early, subtraction] { menu.isEnabled = context.failure == nil }
        results = []
        if let params {
            results = content.series.map { ($0.name, params.measure($0.samples.map(\.mean))) }
        }
        maps.isEnabled = params != nil
        csv.isEnabled = !results.isEmpty
        png.isEnabled = !content.series.isEmpty
        for (index, column) in table.tableColumns.enumerated() {
            if index > 0 {
                let metric = DCEMetric.allCases[index - 1]
                let suffix = metric.unit.isEmpty ? unit : metric.unit
                column.title = metric.title + (suffix.isEmpty ? "" : " (\(suffix))")
            }
            column.width = max(index == 0 ? 96 : 64, column.headerCell.cellSize.width + 8)
        }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, results.indices.contains(row) else { return nil }
        let item = results[row]
        let field = NSTextField(labelWithString: item.name)
        if let metric = DCEMetric(rawValue: column.identifier.rawValue) {
            let value = item.values[metric]
            field.stringValue = value?.formatted(.number.precision(.fractionLength(0...3))) ?? "—"
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            field.setAccessibilityLabel(item.name + " · " + column.title)
            if value == nil { field.setAccessibilityValue(NSLocalizedString("Unavailable", comment: "")) }
        }
        field.toolTip = field.stringValue
        return field
    }

    func metricsFile() -> Data? {
        guard let params = parameters, !results.isEmpty else { return nil }
        var rows = [["ROI", "Curve", "Slice", "Baseline phases", "Early phase", "Subtraction phase",
                     "Time source", "Times (s)", "Metric", "Value", "Unit", "Instance Number"]]
        let times = params.seconds?.map { ROICSVExport.number($0, decimals: 6) }.joined(separator: "|") ?? ""
        // The images of the curve, one for each phase, in the order of the times.
        let instances = context.instanceNumbers(of: selected.slice)
        let images = instances.contains { $0 != nil } ? instances.map { $0.map(String.init) ?? "" }.joined(separator: "|") : ""
        for item in results {
            for metric in DCEMetric.allCases {
                let value = item.values[metric]
                rows.append([item.name, "ROI mean", String(context.shownNumber(of: selected.slice)), "1..." + String(params.baselineCount),
                             String(params.earlyPhase + 1), String(params.subtractionPhase + 1), timeline.source.rawValue,
                             times, metric.rawValue, value.map { ROICSVExport.number($0, decimals: 6) } ?? "NA",
                             value == nil ? "" : (metric.unit.isEmpty ? unit : metric.unit), images])
            }
        }
        return ROICSVExport.data(ROICSVExport.csv(rows))
    }

    @objc private func formulas() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("DCE formulas", comment: "")
        let names = DCEMetric.self
        alert.informativeText = [
            NSLocalizedString("S is the mean ROI signal. Averaging voxel results can give different values. A dash means unavailable.", comment: "DCE"),
            "b = \(names.baseline.title) · e = \(names.early.title) · d = \(names.subtraction.title)",
            "B = (S₁ + … + Sᵦ) / b,  Eᵢ = 100 × (Sᵢ / B − 1),  B > 0",
            "\(names.early.title) = Eₑ",
            "\(names.peak.title) = Eₚ = max(Eᵢ),  i > b",
            "Wash-in = max(0, max(ΔEᵢ / Δtᵢ)),  i > b  [%/s]",
            "TTP = tₚ − tᵦ  [s]",
            "Wash-out = 100 × max(0, 1 − Sₙ / Sₚ),  Eₚ > 10%  [n = \(context.phaseCount)]",
            "AUC = ∑ᵢ₌ᵦ₊₁…ₑ (max(0, Eᵢ₋₁) + max(0, Eᵢ)) × Δtᵢ / 2  [%·s]",
            "\(names.subtraction.title) = S_d − B"
        ].joined(separator: "\n\n")
        alert.beginSheetModal(for: window)
    }
}
