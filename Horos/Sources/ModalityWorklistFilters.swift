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
import IsiXDICOMNetwork

/// The query window groups its search, sources, dates and modalities in
/// fixed-height panes above the results. Keep that order as the window grows.
private final class WorklistPane: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        NSColor.separatorColor.setStroke()
        border.stroke()
    }
}

@MainActor
final class ModalityWorklistFilters: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private typealias Query = ModalityWorklistQuery
    private typealias Source = ModalityWorklistService.Source
    private let searchPane = WorklistPane()
    private let sourcePane = WorklistPane()
    private let datePane = WorklistPane()
    private let modalityPane = WorklistPane()
    private let field = NSSegmentedControl(labels: [
        NSLocalizedString("Patient Name", comment: ""), NSLocalizedString("Patient ID", comment: ""),
        NSLocalizedString("Accession Number", comment: ""), NSLocalizedString("Procedure", comment: "")
    ], trackingMode: .selectOne, target: nil, action: nil)
    let search = NSSearchField()
    private let station = NSTextField()
    private let stationLabel = NSTextField(labelWithString: NSLocalizedString("Station AE Title", comment: "Scheduled station"))
    private let allSources = NSButton(checkboxWithTitle: NSLocalizedString("All sources", comment: ""), target: nil, action: nil)
    private let sourceScroll = NSScrollView()
    private let sourceTable = NSTableView()
    private var available: [Source] = []
    private var selected = Set<String>()
    private let receipt = NSSegmentedControl(labels: [
        NSLocalizedString("All", comment: ""), NSLocalizedString("Received", comment: ""),
        NSLocalizedString("Not yet received", comment: "")
    ], trackingMode: .selectOne, target: nil, action: nil)
    private let first = NSDatePicker()
    private let last = NSDatePicker()
    private var dates: [NSButton] = []
    private var periods: [NSButton] = []
    private var modalities: [NSButton] = []
    private let refresh = NSButton(title: NSLocalizedString("Refresh", comment: ""), target: nil, action: nil)
    private let clear = NSButton(title: NSLocalizedString("Clear", comment: ""), target: nil, action: nil)
    let spinner = NSProgressIndicator()
    var onQuery: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onReceipt: (() -> Void)?
    var onEdit: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for pane in [searchPane, sourcePane, datePane, modalityPane] { addSubview(pane) }
        field.segmentStyle = .automatic
        field.selectedSegment = 0
        receipt.selectedSegment = 0
        receipt.setAccessibilityLabel(NSLocalizedString("Received", comment: ""))
        search.sendsWholeSearchString = true
        search.sendsSearchStringImmediately = false
        search.placeholderString = field.label(forSegment: 0)
        search.delegate = self
        station.setAccessibilityLabel(stationLabel.stringValue)
        station.cell?.sendsActionOnEndEditing = false
        station.delegate = self
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for control in [field, search, station, allSources, first, last, receipt, refresh, clear] as [NSControl] {
            control.target = self
            control.action = #selector(changed(_:))
        }
        searchPane.addSubview(search)
        addSubview(field)
        for view in [stationLabel, station, receipt, spinner, clear, refresh] as [NSView] { addSubview(view) }
        setupSources()
        setupSchedule()
        let codes = ["CR", "CT", "MG", "XA", "RF", "NM", "DX", "ES", "PT",
                     "SC", "MR", "AU", "OT", "RG", "DR", "XC", "VL", "US",
                     "SR", "IO", "PX", "OP", "SM", "ECG", "IVUS", "OCT", "BMD"]
        modalities = codes.map { code in
            let button = NSButton(checkboxWithTitle: code, target: self, action: #selector(changed(_:)))
            modalityPane.addSubview(button)
            return button
        }
        for control in dates + periods + modalities + [allSources] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    private func setupSchedule() {
        dates = [NSLocalizedString("Today", comment: ""), NSLocalizedString("Tomorrow", comment: ""),
                 NSLocalizedString("Next 7 days", comment: ""), NSLocalizedString("Any date", comment: ""),
                 NSLocalizedString("Specific date", comment: ""), NSLocalizedString("Date range", comment: "")].map {
            NSButton(radioButtonWithTitle: $0, target: self, action: #selector(dateChanged(_:)))
        }
        periods = [NSLocalizedString("All day", comment: ""), NSLocalizedString("Morning", comment: ""),
                   NSLocalizedString("Afternoon", comment: "")].map {
            NSButton(radioButtonWithTitle: $0, target: self, action: #selector(periodChanged(_:)))
        }
        dates[0].state = .on
        periods[0].state = .on
        for button in dates + periods { datePane.addSubview(button) }
        for picker in [first, last] {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .yearMonthDay
            picker.dateValue = Date()
            picker.isEnabled = false
            datePane.addSubview(picker)
        }
    }

    // MARK: Worklist sources

    private func setupSources() {
        allSources.state = .on
        sourcePane.addSubview(allSources)
        for (index, title) in ["", NSLocalizedString("Node", comment: ""), "AE Title", NSLocalizedString("Address", comment: "")].enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            column.title = title
            column.minWidth = index == 0 ? 22 : 64
            column.width = [24, 115, 90, 135][index]
            sourceTable.addTableColumn(column)
        }
        sourceTable.dataSource = self
        sourceTable.delegate = self
        sourceTable.rowSizeStyle = .small
        sourceTable.intercellSpacing = NSSize(width: 2, height: 1)
        sourceTable.usesAlternatingRowBackgroundColors = true
        sourceTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        sourceTable.target = self
        sourceTable.action = #selector(toggleSource(_:))
        sourceScroll.documentView = sourceTable
        sourceScroll.hasVerticalScroller = true
        sourceScroll.hasHorizontalScroller = true
        sourceScroll.autohidesScrollers = true
        sourcePane.addSubview(sourceScroll)
    }

    var hasSourceSelection: Bool { !selected.isEmpty }

    func selectedSources() -> [ModalityWorklistService.Source] {
        available = ModalityWorklistService.sources()
        sourceTable.reloadData()
        allSources.state = selected.isEmpty ? .on : .off
        return available.filter { $0.isSelected(in: selected) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { available.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, available.indices.contains(row) else { return nil }
        let source = available[row]
        switch tableColumn.identifier.rawValue {
        case "0":
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleSource(_:)))
            button.tag = row
            button.controlSize = .small
            button.state = selected.contains(source.id) ? .on : .off
            button.setAccessibilityLabel(source.name)
            return button
        default:
            let title: String
            switch tableColumn.identifier.rawValue {
            case "1": title = source.name
            case "2": title = source.node.aeTitle ?? ""
            default: title = "\(source.node.address ?? ""):\(source.node.port)"
            }
            let label = NSTextField(labelWithString: title)
            label.lineBreakMode = .byTruncatingTail
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.toolTip = title
            return label
        }
    }

    @objc private func toggleSource(_ sender: NSControl) {
        let row = sender === sourceTable ? sourceTable.clickedRow : sender.tag
        guard available.indices.contains(row) else { return }
        let id = available[row].id
        if !selected.insert(id).inserted { selected.remove(id) }
        sourceTable.deselectAll(nil)
        onQuery?()
    }

    // MARK: Criteria

    private var dateIndex: Int { dates.firstIndex { $0.state == .on } ?? 0 }

    var filter: ModalityWorklistQuery.Filter {
        var filter = Query.Filter(stationAETitle: station.stringValue)
        filter.field = Query.SearchField(rawValue: field.selectedSegment) ?? .patientName
        filter.text = search.stringValue
        filter.modalities = Set(modalities.filter { $0.state == .on }.map(\.title))
        filter.period = Query.Period(rawValue: periods.firstIndex { $0.state == .on } ?? 0) ?? .all
        switch dateIndex {
        case 1: filter.dateWindow = .tomorrow
        case 2: filter.dateWindow = .nextSevenDays
        case 3: filter.dateWindow = .anyDate
        case 4: filter.dateWindow = .specific(first.dateValue)
        case 5: filter.dateWindow = .range(first.dateValue, last.dateValue)
        default: break
        }
        return filter
    }

    var reception: ModalityWorklistQuery.Receipt {
        Query.Receipt(rawValue: receipt.selectedSegment) ?? .all
    }

    func controlTextDidChange(_ obj: Notification) {
        onEdit?()
    }

    @objc private func dateChanged(_ sender: NSButton) {
        first.isEnabled = dateIndex >= 4
        last.isEnabled = dateIndex == 5
        changed(sender)
    }

    @objc private func periodChanged(_ sender: NSButton) { onQuery?() }

    @objc private func changed(_ sender: NSControl) {
        if sender === refresh || sender === station || sender === search {
            onRefresh?()
            return
        }
        if sender === receipt {
            onReceipt?()
            return
        }
        if sender === allSources { selected.removeAll() }
        if sender === clear {
            field.selectedSegment = 0
            receipt.selectedSegment = 0
            for button in dates + periods + modalities { button.state = .off }
            dates[0].state = .on
            periods[0].state = .on
            first.dateValue = Date()
            last.dateValue = first.dateValue
            first.isEnabled = false
            last.isEnabled = false
            station.stringValue = ""
            search.stringValue = ""
            selected.removeAll()
        }
        if sender === field || sender === clear {
            search.placeholderString = field.label(forSegment: field.selectedSegment)
            window?.makeFirstResponder(search)
            if sender === field && search.stringValue.isEmpty { return }
        }
        if dateIndex == 5 && last.dateValue < first.dateValue {
            if sender === last { first.dateValue = last.dateValue }
            else { last.dateValue = first.dateValue }
        }
        onQuery?()
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        searchPane.frame = NSRect(x: 0, y: 10, width: width, height: 45)
        let tabs = field.intrinsicContentSize
        field.frame = NSRect(x: (width - tabs.width) / 2, y: 0, width: tabs.width, height: 20).integral
        search.frame = NSRect(x: 40, y: 15, width: width - 80, height: 23)

        let scheduleWidth: CGFloat = 360
        let codeWidth: CGFloat = 172
        let sourceWidth = width - scheduleWidth - codeWidth - 16
        sourcePane.frame = NSRect(x: 0, y: 59, width: sourceWidth, height: 170)
        datePane.frame = NSRect(x: sourceWidth + 8, y: 59, width: scheduleWidth, height: 170)
        modalityPane.frame = NSRect(x: width - codeWidth, y: 59, width: codeWidth, height: 170)
        allSources.frame = NSRect(x: 6, y: 3, width: sourceWidth - 12, height: 18)
        sourceScroll.frame = NSRect(x: 5, y: 23, width: sourceWidth - 10, height: 142)
        sourceTable.sizeLastColumnToFit()
        for (index, button) in dates.enumerated() {
            button.frame = NSRect(x: 8, y: 6 + index * 25, width: 180, height: 20)
        }
        for (index, button) in periods.enumerated() {
            button.frame = NSRect(x: 192, y: 6 + index * 25, width: 162, height: 20)
        }
        first.frame = NSRect(x: 192, y: 105, width: 155, height: 24)
        last.frame = NSRect(x: 192, y: 134, width: 155, height: 24)
        for (index, button) in modalities.enumerated() {
            button.frame = NSRect(x: 6 + (index / 9) * 53, y: 4 + (index % 9) * 18, width: 58, height: 18)
        }

        let labelWidth = stationLabel.intrinsicContentSize.width
        stationLabel.frame = NSRect(x: 6, y: 241, width: labelWidth, height: 18)
        let buttons = max(refresh.intrinsicContentSize.width, clear.intrinsicContentSize.width, 90)
        let receiptWidth = receipt.intrinsicContentSize.width
        let receiptX = max(labelWidth + 155, (width - receiptWidth) / 2)
        station.frame = NSRect(x: labelWidth + 14, y: 238, width: min(210, receiptX - labelWidth - 28), height: 22)
        receipt.frame = NSRect(x: receiptX, y: 235, width: receiptWidth, height: 28)
        spinner.frame = NSRect(x: width - buttons * 2 - 36, y: 241, width: 16, height: 16)
        clear.frame = NSRect(x: width - buttons * 2 - 6, y: 234, width: buttons, height: 30)
        refresh.frame = NSRect(x: width - buttons, y: 234, width: buttons, height: 30)
    }
}
