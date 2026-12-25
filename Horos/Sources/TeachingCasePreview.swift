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
import IsiXDatabase

/// Names and descriptions are confined to this in-memory preview. Never use a
/// cell's text as an identifier or in progress, errors or a result summary.
@MainActor final class TeachingCasePreview: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let reservations: TeachingCasePlan.Reservations
    private let prefix = NSTextField(string: "Case-")
    private let start = NSTextField()
    private let age = NSButton(checkboxWithTitle: NSLocalizedString("Keep age when known", comment: ""), target: nil, action: nil)
    private let weight = NSButton(checkboxWithTitle: NSLocalizedString("Keep weight when known",
                                                                       comment: "Teaching cases: checkbox; the SUV of PET images needs the weight"),
                                  target: nil, action: nil)
    private let review = NSButton(checkboxWithTitle: NSLocalizedString("I reviewed the separate cases marked ⚠", comment: ""),
                                  target: nil, action: nil)
    private let notice = NSTextField(wrappingLabelWithString: "")
    /// What the copies of some series cannot keep, with their numbers.
    private let losses = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private var preferredTableWidth: CGFloat = 0
    private var create: NSButton?
    private var rows: [TeachingCaseImport.Row] = []
    private var subjects: [TeachingCasePlan.Subject] = []
    private var included = IndexSet()
    private var excluded = Set<DicomSeries>()
    private var plan: TeachingCasePlan?

    init(reservations: TeachingCasePlan.Reservations) {
        self.reservations = reservations
        super.init()
        start.stringValue = String(reservations.next(prefix: prefix.stringValue))
        prefix.delegate = self
        start.delegate = self
        prefix.identifier = NSUserInterfaceItemIdentifier("casePrefix")
        start.identifier = NSUserInterfaceItemIdentifier("caseStart")
        age.identifier = NSUserInterfaceItemIdentifier("caseAge")
        weight.identifier = NSUserInterfaceItemIdentifier("caseWeight")
        weight.toolTip = NSLocalizedString("Without the weight, it has to be typed to show the SUV of the copies of a PET.",
                                           comment: "Teaching cases: help of the checkbox that keeps the weight")
        review.identifier = NSUserInterfaceItemIdentifier("caseReview")
        review.target = self
        review.action = #selector(reviewChanged)
        notice.textColor = .systemRed
        losses.identifier = NSUserInterfaceItemIdentifier("caseLosses")
        table.identifier = NSUserInterfaceItemIdentifier("caseSeries")
        table.setAccessibilityLabel(NSLocalizedString("Teaching case", comment: "") + " · " +
                                    NSLocalizedString("Series", comment: ""))
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 26
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let reasonWidth = [NSLocalizedString("Document", comment: ""), NSLocalizedString("Failed", comment: "")]
            .map { ceil(NSTextField(labelWithString: $0).fittingSize.width) + 6 }.max() ?? 0
        let columns: [(String, String, CGFloat)] = [
            ("include", NSLocalizedString("Copy", comment: ""), max(85, reasonWidth)),
            ("case", NSLocalizedString("Teaching case", comment: ""), 125),
            ("study", NSLocalizedString("Study", comment: ""), 155),
            ("series", NSLocalizedString("Series", comment: ""), 210),
            ("files", NSLocalizedString("Files", comment: ""), 70)
        ]
        for (name, title, width) in columns {
            let column = NSTableColumn(identifier: .init(name))
            column.title = title
            let headerWidth = ceil(column.headerCell.cellSize.width) + 8
            column.minWidth = name == "include" ? max(headerWidth, reasonWidth) : headerWidth
            column.width = max(column.minWidth, width)
            table.addTableColumn(column)
            preferredTableWidth += column.width + table.intercellSpacing.width
        }
    }

    func choose(_ selection: (Bool) throws -> TeachingCaseImport.Selection) throws -> TeachingCaseImport.Choice? {
        var expanded = false
        while true {
            let selected = try selection(expanded)
            rows = selected.rows
            subjects = selected.subjects
            included = IndexSet(rows.indices.filter { rows[$0].eligibility == .image && !excluded.contains(rows[$0].series) })
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Create Teaching Cases…", comment: "")
            alert.informativeText = NSLocalizedString("Copies keep pixels, modality, geometry and image settings. Dates shift together. Comments are excluded. Check for visible names and identifying images before sharing. Files are verified again during creation.", comment: "")
            create = alert.addButton(withTitle: NSLocalizedString("Create", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            if selected.canExpand {
                let title = expanded ? NSLocalizedString("Selected series only", comment: "") : NSLocalizedString("Include whole studies…", comment: "")
                alert.addButton(withTitle: title)
            }
            losses.stringValue = Self.losses(of: rows)
            losses.isHidden = losses.stringValue.isEmpty
            refresh()
            alert.accessoryView = controls()
            alert.layout()
            let result = alert.runModal()
            if result == .alertThirdButtonReturn {
                expanded.toggle()
                continue
            }
            guard result == .alertFirstButtonReturn, let plan, create?.isEnabled == true else { return nil }
            return .init(subjects: subjects, labels: plan.labels, patients: plan.patients, rows: rows,
                         included: included, preserveAge: age.state == .on,
                         preserveWeight: weight.state == .on)
        }
    }

    private static var orientationLoss: String {
        NSLocalizedString("The image orientation cannot be kept, so no copy is made",
                          comment: "Teaching cases: why a series is refused; follows the numbers of the series and a dash")
    }

    private static var joinedSeries: String {
        NSLocalizedString("The copies would be a single series, so none is made",
                          comment: "Teaching cases: why several series are refused; follows the numbers of the series and a dash")
    }

    /// One line for each kind of loss, with the numbers the table gives the series.
    private static func losses(of rows: [TeachingCaseImport.Row]) -> String {
        let kinds: [(KeyPath<TeachingCaseImport.Row, Bool>, String)] = [
            (\.losesOrientation, orientationLoss),
            (\.joinsAnother, joinedSeries),
            (\.losesSUV, NSLocalizedString("The copies will not have SUV: what it is calculated from cannot be kept",
                                           comment: "Teaching cases: a loss; follows the numbers of the series and a dash"))
        ]
        return kinds.compactMap { kind, reason in
            let numbers = rows.indices.filter { rows[$0][keyPath: kind] }.map { "#\($0 + 1)" }
            return numbers.isEmpty ? nil
                : NSLocalizedString("Series", comment: "") + " " + numbers.joined(separator: ", ") + " — " + reason
        }.joined(separator: "\n")
    }

    private func controls() -> NSView {
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        let prefixLabel = NSLocalizedString("Case prefix", comment: "")
        let startLabel = NSLocalizedString("First number", comment: "")
        prefix.setAccessibilityLabel(prefixLabel)
        start.setAccessibilityLabel(startLabel)
        let fields = NSStackView(views: [NSTextField(labelWithString: prefixLabel), prefix,
                                         NSTextField(labelWithString: startLabel), start])
        let kept = NSStackView(views: [age, weight])
        let view = NSStackView(views: [fields, kept, scroll, losses, review, notice])
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 8
        // Each column also occupies the table's intercell gap. Reserve space for
        // a non-overlay scroller and keep horizontal scrolling on small screens.
        let available = (NSScreen.main?.visibleFrame.width ?? 1024) - 100
        let width = min(max(665, available), ceil(preferredTableWidth) + 22)
        let height = min(280, max(125, rows.count * 28 + 30))
        losses.preferredMaxLayoutWidth = width
        NSLayoutConstraint.activate([
            losses.widthAnchor.constraint(equalToConstant: width),
            prefix.widthAnchor.constraint(equalToConstant: 105),
            start.widthAnchor.constraint(equalToConstant: 92),
            scroll.widthAnchor.constraint(equalToConstant: width),
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(height)),
            notice.widthAnchor.constraint(equalToConstant: width),
            notice.heightAnchor.constraint(greaterThanOrEqualToConstant: 20)
        ])
        view.frame.size = view.fittingSize
        return view
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === prefix {
            start.stringValue = String(reservations.next(prefix: prefix.stringValue))
        }
        refresh()
    }

    private func refresh() {
        plan = nil
        notice.stringValue = ""
        do {
            let studies = Set(included.map { rows[$0].study })
            plan = try TeachingCasePlan(subjects: subjects, prefix: prefix.stringValue,
                                        start: TeachingCasePlan.firstNumber(start.stringValue) ?? 0,
                                        reservations: reservations, includedStudies: studies)
        } catch TeachingCasePlan.Failure.collision {
            notice.stringValue = NSLocalizedString("A case name or ID already exists.", comment: "")
        } catch {
            notice.stringValue = NSLocalizedString("Use 1–48 characters (A–Z, a–z, 0–9, - or _) and a positive number up to 9 digits.", comment: "")
        }
        review.state = .off
        review.isHidden = plan?.needsReview.isEmpty ?? true
        table.reloadData()
        updateButton()
    }

    private func updateButton() {
        create?.isEnabled = plan != nil && !included.isEmpty && (review.isHidden || review.state == .on)
    }

    @objc private func reviewChanged() {
        updateButton()
        let column = table.column(withIdentifier: .init("case"))
        if column >= 0 {
            table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: IndexSet(integer: column))
        }
    }

    @objc private func toggle(_ sender: NSButton) {
        let index = sender.tag
        guard rows.indices.contains(index), rows[index].eligibility == .image else { return }
        if sender.state == .on {
            included.insert(index)
            excluded.remove(rows[index].series)
        } else {
            included.remove(index)
            excluded.insert(rows[index].series)
        }
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let row = rows[index]
        let text: String
        var accessibility: String?
        switch tableColumn?.identifier.rawValue {
        case "include":
            if row.eligibility == .image {
                let series = seriesLabel(row, index: index)
                let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
                check.tag = index
                check.state = included.contains(index) ? .on : .off
                check.setAccessibilityLabel(NSLocalizedString("Copy", comment: "") + " " + series)
                return check
            }
            text = row.eligibility == .document ? NSLocalizedString("Document", comment: "") : NSLocalizedString("Failed", comment: "")
        case "case":
            let needsReview = plan?.needsReview.contains(row.study) == true
            let label = plan?.labels[row.study] ?? ""
            text = label.isEmpty ? "—" : (needsReview ? "⚠ " : "") + label
            if needsReview {
                let state = review.state == .on ? NSLocalizedString("Reviewed", comment: "")
                                                : NSLocalizedString("Not reviewed", comment: "")
                accessibility = label + " · " + state
            }
        case "study":
            let study = row.series.study
            let date = study?.date?.formatted(date: .numeric, time: .shortened)
            text = ["#\(row.study + 1)", date, study?.name].compactMap { $0 }.joined(separator: "  ")
        case "series": text = seriesLabel(row, index: index)
        default: text = String(row.fileCount)
        }
        let field = NSTextField(labelWithString: text)
        if let accessibility { field.setAccessibilityLabel(accessibility) }
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        return field
    }

    private func seriesLabel(_ row: TeachingCaseImport.Row, index: Int) -> String {
        ["#\(index + 1)", row.series.id?.stringValue, row.series.modality, row.series.name]
            .compactMap { $0 }.joined(separator: " ")
    }

    static func report(_ summary: TeachingCaseSummary) {
        let alert = NSAlert()
        let incomplete = summary[.failed].series > 0 || summary[.cancelled].series > 0
        alert.messageText = incomplete ? NSLocalizedString("Teaching cases incomplete", comment: "")
                                       : NSLocalizedString("Teaching cases created", comment: "")
        let titles: [(TeachingCaseSummary.Outcome, String)] = [
            (.imported, NSLocalizedString("Imported", comment: "")),
            (.failed, NSLocalizedString("Failed", comment: "")),
            (.skipped, NSLocalizedString("Skipped", comment: "")),
            (.cancelled, NSLocalizedString("Cancelled", comment: ""))
        ]
        alert.informativeText = titles.map { outcome, title in
            let count = summary[outcome]
            return String(format: NSLocalizedString("%@ — Cases %ld · Studies %ld · Series %ld · Files %ld", comment: ""),
                          title, count.cases.count, count.studies.count, count.series, count.files)
        }.joined(separator: "\n")
        if !summary.notes.isEmpty {
            let lines = summary.notes.map { note in
                let reason: String
                switch note.reason {
                case .verification: reason = NSLocalizedString("Protection could not be verified", comment: "")
                case .orientation: reason = orientationLoss
                case .joined: reason = joinedSeries
                case .database: reason = NSLocalizedString("Series import failed", comment: "")
                case .document: reason = NSLocalizedString("Document", comment: "")
                case .excluded: reason = NSLocalizedString("Skipped", comment: "")
                }
                return NSLocalizedString("Series", comment: "") + " #\(note.row) — " + reason
            }
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 410, height: min(140, 12 + 19 * lines.count)))
            scroll.hasVerticalScroller = true
            let text = NSTextView(frame: scroll.contentView.bounds)
            text.isEditable = false
            text.autoresizingMask = .width
            text.textContainer?.widthTracksTextView = true
            text.string = lines.joined(separator: "\n")
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        alert.runModal()
    }
}
