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
import IsiXPreferences

private final class WorklistResultsTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), selectedRow >= 0 {
            sendAction(doubleAction, to: target)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Network > Modality Worklist…: the scheduled procedure steps of the nodes
/// Settings > Locations marks with Worklist, with a mark on each step that has
/// arrived in the local database.
///
/// The window asks its nodes when it opens, when Refresh is clicked, when the
/// filters change, and every few minutes as Settings > Locations sets
/// it (ModalityWorklistRefresh). The marks are worked out again when studies
/// are added to the database. Made in code: one window for the process,
/// kept after it is closed so that it opens again as it was.
@MainActor
final class ModalityWorklistWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                              NSMenuItemValidation {

    private static var shared: ModalityWorklistWindowController?

    /// Shows the window, made the first time with the graph of the process,
    /// and asks its nodes.
    static func show() {
        let controller = shared ?? ModalityWorklistWindowController(processGraph: ProcessGraph.process)
        shared = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.startObserving()
        controller.refresh(nil)
    }

    private enum Column: String, CaseIterable {
        case received, scheduled, patientName, patientID, accessionNumber, modality, procedure, station, node

        var title: String {
            switch self {
            case .received: return NSLocalizedString("Received", comment: "Modality Worklist window, column of the mark of a step whose study has arrived")
            case .scheduled: return NSLocalizedString("Scheduled", comment: "Modality Worklist window, column of the date and time of a scheduled step")
            case .patientName: return NSLocalizedString("Patient Name", comment: "")
            case .patientID: return NSLocalizedString("Patient ID", comment: "")
            case .accessionNumber: return NSLocalizedString("Accession Number", comment: "")
            case .modality: return NSLocalizedString("Modality", comment: "")
            case .procedure: return NSLocalizedString("Procedure", comment: "Modality Worklist window, column of the description of a scheduled step")
            case .station: return NSLocalizedString("Station", comment: "Modality Worklist window, column of the AE title of the scheduled station")
            case .node: return NSLocalizedString("Node", comment: "Modality Worklist window, column of the DICOM node that answered a step")
            }
        }

        var width: CGFloat {
            switch self {
            case .received: return 60
            case .scheduled: return 150
            case .patientName: return 160
            case .patientID: return 100
            case .accessionNumber: return 128
            case .modality: return 60
            case .procedure: return 180
            case .station, .node: return 90
            }
        }
    }

    private let table = WorklistResultsTable()
    private let filters = ModalityWorklistFilters(frame: .zero)
    private let scroll = NSScrollView()
    private let scope = NSTextField(labelWithString: NSLocalizedString("Local filters: receipt, multiple modalities and shifts across dates", comment: "Worklist"))
    private let status = NSTextField(labelWithString: "")

    private var procedures: [ScheduledProcedure] = []
    private var matches: [String: WorklistReceivedStudy] = [:]
    private var lastAnswer: ModalityWorklistAnswer?
    private var lastUpdate: Date?
    private var revision = 0
    private var refreshing = false
    /// A refresh asked for while one runs: it runs when that one ends.
    private var refreshAgain = false
    private var timer: Timer?
    private var timerInterval: TimeInterval?
    private var observers: [any NSObjectProtocol] = []
    /// The database window a received study opens in, and the preferences.
    private let processGraph: ProcessGraph

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter
    }()

    private init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
        // Wide enough for the nine columns of the list, inside its margins.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = NSLocalizedString("Modality Worklist", comment: "Title of the Modality Worklist window")
        window.isReleasedWhenClosed = false
        _ = window.setFrameAutosaveName("IsiXModalityWorklistWindow")
        // Enforce the minimum even for frames saved with the shorter search bar.
        window.contentMinSize = NSSize(width: 960, height: 640)
        if let size = window.contentView?.bounds.size {
            window.setContentSize(NSSize(width: max(size.width, window.contentMinSize.width),
                                         height: max(size.height, window.contentMinSize.height)))
        }
        super.init(window: window)
        window.delegate = self
        layOut(in: window.contentView ?? NSView())
        if window.frame.origin == .zero { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("made in code")
    }

    // MARK: Layout

    private func layOut(in content: NSView) {
        let bounds = content.bounds
        filters.onQuery = { [weak self] in
            guard let self else { return }
            self.lastAnswer = nil
            self.updateMatches()
            self.refresh(nil)
        }
        filters.onRefresh = { [weak self] in self?.refresh(nil) }
        filters.onEdit = { [weak self] in self?.editing() }
        filters.onReceipt = { [weak self] in self?.updateMatches() }
        window?.initialFirstResponder = filters.search

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            if column == .received { tableColumn.headerCell.alignment = .center }
            table.addTableColumn(tableColumn)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        // A table made in code has 17 points between its columns, and the list was 1108 points wide for the 960
        // of its columns: it has the 3 points of the tables of the nibs.
        table.intercellSpacing = NSSize(width: 3, height: 2)
        table.dataSource = self
        table.delegate = self
        // A step whose study has arrived opens it, as a row of the database window does.
        table.target = self
        table.doubleAction = #selector(openStudy(_:))
        let menu = NSMenu()
        menu.addItem(withTitle: NSLocalizedString("Open Study", comment: "Modality Worklist window, opens the study a scheduled step arrived as"),
                     action: #selector(openStudy(_:)), keyEquivalent: "").target = self
        table.menu = menu
        table.autosaveName = "IsiXModalityWorklistTable"
        table.autosaveTableColumns = true
        // Respect saved widths while reserving room for translated headers, the sort arrow and the time.
        PaneFit.fitColumns(of: table)
        for column in table.tableColumns where !column.title.isEmpty {
            column.minWidth = max(column.minWidth, ceil(column.headerCell.cellSize.width))
            if column.identifier.rawValue == Column.accessionNumber.rawValue {
                column.minWidth += 18
                column.width = max(column.width, column.minWidth)
            }
            if column.identifier.rawValue == Column.scheduled.rawValue {
                column.minWidth = max(column.minWidth, Column.scheduled.width)
                column.width = max(column.width, column.minWidth)
            }
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        status.frame = NSRect(x: 14, y: 23, width: bounds.width - 28, height: 18)
        scope.frame = NSRect(x: 14, y: 5, width: bounds.width - 28, height: 16)
        scope.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        scope.textColor = .secondaryLabelColor
        scope.autoresizingMask = [.width, .maxYMargin]
        status.lineBreakMode = .byTruncatingTail
        status.textColor = .secondaryLabelColor
        status.autoresizingMask = [.width, .maxYMargin]

        for view in [filters, scroll, status, scope] as [NSView] { content.addSubview(view) }
        layoutResults()
        // Outside a scroll view a list has the margins of one with no border, 29 points where the bordered one it
        // becomes has 9, and as it entered its scroll view its last column gave the difference and the 15 points
        // of a scroller: "Node" had 61 of its 90 points, with room left after it. It takes the room the list has.
        table.sizeLastColumnToFit()
    }

    func windowDidResize(_ notification: Notification) {
        layoutResults()
    }

    private func layoutResults() {
        guard let bounds = window?.contentView?.bounds else { return }
        let width = bounds.width - 28
        let height: CGFloat = 270
        filters.frame = NSRect(x: 14, y: bounds.maxY - height, width: width, height: height)
        filters.needsLayout = true
        scroll.frame = NSRect(x: 14, y: 46, width: width, height: max(0, filters.frame.minY - 46))
    }

    // MARK: Refresh

    private func editing() {
        revision += 1
        refreshAgain = false
        lastAnswer = nil
        updateMatches()
        showStatus(NSLocalizedString("Press Return or Refresh to search.", comment: "Worklist search"))
    }

    /// A DIMSE association can block. Coalesce pending requests, reading the
    /// controls again when the association ends. Never display an older reply.
    @objc func refresh(_ sender: Any?) {
        revision += 1
        showStatus(NSLocalizedString("Asking for the worklist…", comment: ""))
        guard !refreshing else {
            refreshAgain = true
            return
        }
        refreshing = true
        filters.spinner.startAnimation(nil)
        let request = revision
        let sources = filters.selectedSources()
        let filter = filters.filter
        Task { [weak self] in
            let answer = await ModalityWorklistService.refresh(filter: filter, sources: sources)
            self?.finishRefresh(answer, request: request)
        }
    }

    private func finishRefresh(_ answer: ModalityWorklistAnswer, request: Int) {
        refreshing = false
        filters.spinner.stopAnimation(nil)
        if request == revision {
            lastAnswer = answer
            lastUpdate = Date()
            updateMatches()
        }
        scheduleTimer()
        if refreshAgain {
            refreshAgain = false
            refresh(nil)
        }
    }

    /// Always start with the full reply. A newly arrived study can either
    /// enter or leave the visible rows without another query.
    private func updateMatches() {
        let all = lastAnswer?.procedures ?? []
        let received = ModalityWorklistService.matches(for: all)
        let receipt = filters.reception
        let selected = selectedID
        procedures = all.filter { receipt.includes(received: received[$0.id] != nil) }
        matches = receipt == .outstanding ? [:] : received
        reload(selecting: selected)
        showSummary()
    }

    private var selectedID: String? {
        procedures.indices.contains(table.selectedRow) ? procedures[table.selectedRow].id : nil
    }

    private func reload(selecting id: String?) {
        sortProcedures()
        table.reloadData()
        if let id, let index = procedures.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    private func showSummary() {
        guard let answer = lastAnswer else { return }
        guard answer.askedNodes > 0 else {
            if filters.hasSourceSelection {
                showStatus(NSLocalizedString("Selected sources unavailable. Clear filters or check Locations.", comment: "Worklist"))
                return
            }
            showStatus(NSLocalizedString("No DICOM node provides the worklist: check Worklist beside a node in Settings > Locations.",
                                         comment: "Modality Worklist window, no node is marked for the worklist"))
            return
        }
        var parts = [String(format: NSLocalizedString("Scheduled steps: %ld", comment: "Modality Worklist window, number of steps listed"),
                            procedures.count),
                     String(format: NSLocalizedString("Received: %ld", comment: "Modality Worklist window, number of steps whose study has arrived"),
                            matches.count)]
        if procedures.isEmpty && answer.failures.count < answer.askedNodes {
            parts.insert(NSLocalizedString("No matching steps", comment: "Worklist"), at: 0)
        }
        if let lastUpdate {
            parts.append(String(format: NSLocalizedString("Updated at %@", comment: "Modality Worklist window, time of the last answer"),
                                DateFormatter.localizedString(from: lastUpdate, dateStyle: .none, timeStyle: .medium)))
        }
        // A node that did not answer: the line gives the first sentence of
        // why, what was found, and the tooltip the whole reason.
        func failed(_ failure: ModalityWorklistAnswer.Failure, reason: String) -> String {
            String(format: NSLocalizedString("%1$@ did not answer: %2$@", comment: "Modality Worklist window, a node that failed, and why"),
                   failure.node, reason)
        }
        let failures = answer.failures.map { failed($0, reason: ModalityWorklistStatus.firstSentence(of: $0.reason)) }
        let line = answer.failures.count == answer.askedNodes ? failures : parts + failures
        let whole = parts + answer.failures.map { failed($0, reason: $0.reason) }
        showStatus(line.joined(separator: "   "), toolTip: whole.joined(separator: "\n"))
    }

    /// `text` on the status line; `toolTip`, the whole of it, when the line
    /// shortens something.
    private func showStatus(_ text: String, toolTip: String? = nil) {
        status.stringValue = text
        status.toolTip = toolTip ?? text
    }

    /// The timer of the automatic refresh, as Settings > Locations sets it;
    /// none while the window is closed.
    private func scheduleTimer() {
        let stored = processGraph.preferences[NetworkPreferences.modalityWorklistRefreshMinutes]
        let interval = (window?.isVisible ?? false) ? ModalityWorklistRefresh.interval(fromStored: stored) : nil
        guard interval != timerInterval || (interval != nil && timer == nil) else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = interval
        guard let interval else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.refreshing else { return }
                self.refresh(nil)
            }
        }
    }

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // A change of Settings > Locations' interval takes effect at once,
        // without the thread that wrote the preference waiting for this one.
        observers.append(PreferenceChangeNotice.observe(in: center) { [weak self] in self?.scheduleTimer() })
        // Studies added to the database may be steps of the worklist.
        observers.append(center.addObserver(forName: .OsirixAddToDBComplete, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMatches() }
        })
    }

    private func stopObserving() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        timer?.invalidate()
        timer = nil
        timerInterval = nil
    }

    func windowWillClose(_ notification: Notification) {
        revision += 1
        refreshAgain = false
        stopObserving()
    }

    // MARK: Opening

    /// The step a double click or the menu acts on: the row under the pointer, else the selected one.
    private var actedOnStudy: WorklistReceivedStudy? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard procedures.indices.contains(row) else { return nil }
        return matches[procedures[row].id]
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(openStudy(_:)) || actedOnStudy != nil
    }

    /// Shows the study of a step that has arrived: selected in the database window, and in its viewer, brought to
    /// the front when it is open already. A step that has not arrived does nothing.
    @objc private func openStudy(_ sender: Any?) {
        guard let received = actedOnStudy else { return }
        guard let study = ModalityWorklistService.study(of: received) else {
            // Deleted since the marks were read: the marks say so now.
            NSSound.beep()
            updateMatches()
            return
        }
        let browser = processGraph.currentBrowser
        browser?.lastStudyNotOpenedReason = nil
        if browser?.display(study, object: study, command: "Open") != true {
            NSSound.beep()
            if let reason = browser?.lastStudyNotOpenedReason, !reason.isEmpty { showStatus(reason) }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        procedures.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue), procedures.indices.contains(row) else {
            return nil
        }
        let identifier = NSUserInterfaceItemIdentifier("IsiXModalityWorklistCell")
        let field = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField ?? {
            let field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.lineBreakMode = .byTruncatingTail
            return field
        }()
        let procedure = procedures[row]
        field.stringValue = text(of: procedure, in: column)
        field.alignment = column == .received ? .center : .natural
        field.textColor = column == .received ? .systemGreen : .labelColor
        field.toolTip = column == .received ? matches[procedure.id].map { Self.explanation($0.match) } : nil
        return field
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        reload(selecting: selectedID)
    }

    private func text(of procedure: ScheduledProcedure, in column: Column) -> String {
        switch column {
        case .received: return matches[procedure.id] == nil ? "" : "\u{2713}"
        case .scheduled:
            guard let start = procedure.scheduledStart() else { return procedure.startDate }
            return procedure.startTime.isEmpty ? dayFormatter.string(from: start) : dateFormatter.string(from: start)
        case .patientName: return procedure.displayPatientName
        case .patientID: return procedure.patientID
        case .accessionNumber: return procedure.accessionNumber
        case .modality: return procedure.modality
        case .procedure: return procedure.procedureDescription
        case .station: return procedure.stationAETitle.isEmpty ? procedure.stationName : procedure.stationAETitle
        case .node: return procedure.node
        }
    }

    /// Sorted by the table's first sort column; in start order without one.
    private func sortProcedures() {
        guard let descriptor = table.sortDescriptors.first, let key = descriptor.key, let column = Column(rawValue: key) else { return }
        let ascending = descriptor.ascending
        let keyed = procedures.enumerated().map { (offset: $0.offset, procedure: $0.element, key: sortKey(of: $0.element, in: column)) }
        procedures = keyed.sorted { left, right in
            let order = left.key.localizedStandardCompare(right.key)
            if order == .orderedSame { return left.offset < right.offset }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }.map(\.procedure)
    }

    private func sortKey(of procedure: ScheduledProcedure, in column: Column) -> String {
        switch column {
        case .scheduled: return procedure.startDate + procedure.startTime
        case .received: return matches[procedure.id].map { String($0.match.rawValue) } ?? ""
        default: return text(of: procedure, in: column)
        }
    }

    private static func explanation(_ match: WorklistStudyMatch) -> String {
        switch match {
        case .studyInstanceUID:
            return NSLocalizedString("Received: same Study Instance UID", comment: "Modality Worklist window, why a step is marked as arrived")
        case .accessionNumber:
            return NSLocalizedString("Received: same Accession Number", comment: "Modality Worklist window, why a step is marked as arrived")
        case .patientIDOnScheduledDay:
            return NSLocalizedString("Received: a study of this Patient ID on the scheduled day",
                                     comment: "Modality Worklist window, why a step is marked as arrived")
        }
    }
}
