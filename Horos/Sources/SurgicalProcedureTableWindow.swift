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

/// The surgical records in a table, in a modal window: the lines of a log
/// before they are imported, and the records of a database.
@MainActor
final class SurgicalProcedureTableWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private struct Column {
        let key: String
        let title: String
        let width: CGFloat
    }

    private let window: NSWindow
    private let table = NSTableView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let accept: NSButton
    /// The lines being imported; nil for the records of a database.
    private let session: SurgicalProcedureImportSession?
    private let events: [[String: Any]]
    private let dates = fullDates()

    /// Shows what an import would do, line by line, and lets the person choose
    /// the patient of the lines in review. Whether to import.
    static func confirm(_ session: SurgicalProcedureImportSession) -> Bool {
        let columns = [
            Column(key: "row", title: NSLocalizedString("Row", comment: "Column of the surgical log preview: the row of the file"), width: 45),
            Column(key: "patient", title: NSLocalizedString("Patient", comment: ""), width: 300),
            Column(key: "date", title: NSLocalizedString("Date", comment: ""), width: 140),
            Column(key: "operation", title: NSLocalizedString("Operation", comment: "Column of the surgical records: the surgery done"), width: 200),
            Column(key: "action", title: NSLocalizedString("Action", comment: ""), width: 90),
            Column(key: "reason", title: NSLocalizedString("Reason", comment: "Column of the surgical log preview: why a row is not imported"), width: 300),
        ]
        return SurgicalProcedureTableWindow(title: NSLocalizedString("Surgical Procedure Log", comment: ""), columns: columns,
                                            session: session, events: []).run()
    }

    /// Asks how to read the dates of a log of which `text` is one, given in full
    /// both ways, the usual order of the system first. Nil when the person gives up.
    static func dateOrder(for error: SurgicalProcedureImportError, example text: String) -> SurgicalDateOrder? {
        let usual = SurgicalDateOrder.usual(in: .current)
        let other: SurgicalDateOrder = usual == .dayFirst ? .monthFirst : .dayFirst
        let dates = fullDates()
        func inFull(_ order: SurgicalDateOrder) -> String {
            SurgicalProcedureImport.date(from: text, order: order).map { dates.string(from: $0) } ?? text
        }
        let answer = HorosAlertPanel.runInformational(title: NSLocalizedString("Surgical Procedure Log", comment: ""), message: error.localizedDescription,
                                                      defaultButton: inFull(usual), alternateButton: inFull(other),
                                                      otherButton: NSLocalizedString("Cancel", comment: ""))
        if answer == HorosAlertPanel.defaultResponse { return usual }
        return answer == HorosAlertPanel.alternateResponse ? other : nil
    }

    private static func fullDates() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }

    /// Shows the records of a database, as the timeline gives them.
    static func show(_ events: [[String: Any]]) {
        let columns = [
            Column(key: "date", title: NSLocalizedString("Date", comment: ""), width: 140),
            Column(key: "patientName", title: NSLocalizedString("Patient", comment: ""), width: 200),
            Column(key: "patientID", title: NSLocalizedString("Patient ID", comment: ""), width: 110),
            Column(key: "operation", title: NSLocalizedString("Operation", comment: "Column of the surgical records: the surgery done"), width: 260),
            Column(key: "diagnosis", title: NSLocalizedString("Diagnosis", comment: "Column of the surgical records"), width: 260),
        ]
        _ = SurgicalProcedureTableWindow(title: NSLocalizedString("Surgical Procedure Timeline", comment: ""), columns: columns,
                                         session: nil, events: events).run()
    }

    private init(title: String, columns: [Column], session: SurgicalProcedureImportSession?, events: [[String: Any]]) {
        self.session = session
        self.events = events
        accept = NSButton(title: session == nil ? NSLocalizedString("OK", comment: "") : NSLocalizedString("Import", comment: ""), target: nil, action: nil)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 520), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.minSize = NSSize(width: 640, height: 320)
        window.isReleasedWhenClosed = false

        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.rowHeight = 26
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for one in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(one.key))
            column.title = one.title
            column.width = one.width
            column.minWidth = 40
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        accept.target = self
        accept.action = #selector(finish(_:))
        accept.keyEquivalent = "\r"
        let cancel = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: self, action: #selector(abandon(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.isHidden = session == nil
        let buttons = NSStackView(views: [cancel, accept])
        message.isSelectable = false
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let root = NSView()
        window.contentView = root
        for view in [message, scroll, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            message.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            message.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: message.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: message.trailingAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: message.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        update()
        window.center()
    }

    private func run() -> Bool {
        let response = NSApp.runModal(for: window)
        window.orderOut(nil)
        return response == .OK
    }

    @objc private func finish(_ sender: Any?) { NSApp.stopModal(withCode: .OK) }
    @objc private func abandon(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }

    private func update() {
        table.reloadData()
        guard let session else {
            message.isHidden = true
            return
        }
        let prompt = session.changeCount == 0
            ? NSLocalizedString("No matching surgical procedure records to import.", comment: "")
            : String(format: NSLocalizedString("Import %ld surgical procedure SR record(s)? Review and skipped rows will not be written.", comment: ""), session.changeCount)
        var lines = [prompt, session.summary]
        if !session.rowsToCheck.isEmpty {
            lines.append(String(format: NSLocalizedString("Rows to check, in review or with another name: %@", comment: "Surgical log preview; %@ is a list of row numbers"),
                                SurgicalProcedureImport.list(ofRows: session.rowsToCheck)))
        }
        if let example = session.dateExample, let date = example.procedureDate {
            lines.append(String(format: NSLocalizedString("Dates are read like this: %1$@ = %2$@.", comment: "Surgical log preview: a date of the file and the same date in full"),
                                example.dateText, dates.string(from: date)))
        }
        message.stringValue = lines.joined(separator: "\n")
        accept.isEnabled = session.changeCount > 0
    }

    // MARK: The rows

    func numberOfRows(in tableView: NSTableView) -> Int { session?.rows.count ?? events.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let key = tableColumn?.identifier.rawValue else { return nil }
        if let session, key == "patient", !session.rows[row].candidates.isEmpty { return patientMenu(for: session.rows[row]) }
        let text = session.map { logText(key, of: $0.rows[row]) } ?? eventText(key, of: events[row])
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func logText(_ key: String, of row: SurgicalProcedurePreviewRow) -> String {
        switch key {
        case "row": return String(row.row)
        case "patient": return row.patientText
        case "date": return row.source.procedureDate.map(dates.string(from:)) ?? row.source.dateText
        case "operation": return row.source.operation
        case "action": return actionText(row.action)
        default: return row.details
        }
    }

    private func eventText(_ key: String, of event: [String: Any]) -> String {
        if key == "date" { return (event["date"] as? Date).map(dates.string(from:)) ?? "" }
        let text = event[key] as? String ?? ""
        return key == "patientName" ? shownPatientName(text) : text
    }

    private func actionText(_ action: SurgicalProcedurePreviewAction) -> String {
        switch action {
        case .add: return NSLocalizedString("Add", comment: "")
        case .update: return NSLocalizedString("Update", comment: "")
        case .unchanged: return NSLocalizedString("Unchanged", comment: "Surgical log preview: the record is already in the database, as the row says")
        case .skipped: return NSLocalizedString("Skipped", comment: "")
        case .review: return NSLocalizedString("In review", comment: "Surgical log preview: the row waits for its patient to be chosen")
        }
    }

    // MARK: The patient of a line in review

    private func patientMenu(for row: SurgicalProcedurePreviewRow) -> NSView {
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.controlSize = .small
        menu.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // Items, not titles: a pop-up button drops the first of two titles alike.
        menu.menu?.addItem(withTitle: String(format: NSLocalizedString("Choose the patient of “%@”…", comment: "Surgical log preview: menu of a row whose patient is ambiguous; %@ is the name in the log"), row.source.name),
                           action: nil, keyEquivalent: "")
        for candidate in row.candidates {
            menu.menu?.addItem(withTitle: [candidate.nameAndID, candidate.birthDate.map(dates.string(from:))].compactMap { $0 }.joined(separator: ", "),
                               action: nil, keyEquivalent: "")
        }
        let chosen = session?.choice(forRow: row.row).flatMap { row.candidates.firstIndex(of: $0) }
        menu.selectItem(at: chosen.map { $0 + 1 } ?? 0)
        menu.tag = row.row
        menu.target = self
        menu.action = #selector(choosePatient(_:))
        return menu
    }

    @objc private func choosePatient(_ sender: NSPopUpButton) {
        guard let session, let row = session.rows.first(where: { $0.row == sender.tag }) else { return }
        let index = sender.indexOfSelectedItem - 1
        session.choose(row.candidates.indices.contains(index) ? row.candidates[index] : nil, forRow: row.row)
        update()
    }
}
