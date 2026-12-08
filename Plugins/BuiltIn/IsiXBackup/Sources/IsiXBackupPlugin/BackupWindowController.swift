import AppKit

/// What the window shows.
struct BackupWindowState {
    var destinations: [BackupDestination]
    var destinationsProblem: String?
    var settings: BackupSettings
    var isRunning: Bool
    var isPaused: Bool
    var fractionCompleted: Double
    var status: String
    var notice: String?
    /// The studies that failed, in the order they finished.
    var failures: [StudyResult]
    var canCopyReport: Bool
    var lastRun: BackupHistory.RunRecord?
    var nextScheduledRun: Date?
}

@MainActor
protocol BackupWindowDelegate: AnyObject {
    func backupWindow(didChange settings: BackupSettings)
    func backupWindowRequestsStart(_ scope: BackupScope)
    func backupWindowRequestsPauseToggle()
    func backupWindowRequestsStop()
    func backupWindowRequestsRefresh()
    func backupWindowRequestsCopyReport()
    func backupWindowRequestsForgetHistory()
}

/// The backup window, built in code: destination, verification, progress and
/// the run's controls. It keeps no state of its own beyond what `render` gives it.
@MainActor
final class BackupWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private weak var delegate: BackupWindowDelegate?
    private var state: BackupWindowState?

    private let destinationPopUp = NSPopUpButton()
    private let refreshButton = NSButton()
    private let destinationNote = NSTextField(wrappingLabelWithString: "")
    private let verificationPopUp = NSPopUpButton()
    private let verifyAfterCheckbox = NSButton()
    private let attemptsPopUp = NSPopUpButton()
    private let concurrencyPopUp = NSPopUpButton()
    private let skipUnchangedCheckbox = NSButton()
    private let forgetHistoryButton = NSButton()
    private let scheduleCheckbox = NSButton()
    private let scheduleTimePicker = NSDatePicker()
    private let lastRunLabel = NSTextField(wrappingLabelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let backUpAllButton = NSButton()
    private let backUpSelectionButton = NSButton()
    private let pauseButton = NSButton()
    private let stopButton = NSButton()
    private let noticeLabel = NSTextField(wrappingLabelWithString: "")
    private let failuresLabel = NSTextField(labelWithString: "")
    private let failuresTable = NSTableView()
    private let failuresScroll = NSScrollView()
    private let copyReportButton = NSButton()

    private enum Column {
        static let study = NSUserInterfaceItemIdentifier("study")
        static let attempts = NSUserInterfaceItemIdentifier("attempts")
        static let problem = NSUserInterfaceItemIdentifier("problem")
    }

    private static let verificationModes: [VerificationMode] = [.studyLevel, .seriesLevel, .none]

    init(delegate: BackupWindowDelegate) {
        self.delegate = delegate
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = L10n.string("window.title")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildInterface(in: window)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: building

    private func buildInterface(in window: NSWindow) {
        configure(destinationPopUp, action: #selector(settingsChanged(_:)))
        configure(refreshButton, title: L10n.string("window.refresh"), action: #selector(refresh(_:)))
        destinationNote.textColor = .secondaryLabelColor
        destinationNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // Wrapping labels in a grid measure their height at this width; without
        // it they reserve the height of a much narrower column.
        destinationNote.preferredMaxLayoutWidth = 440

        configure(verificationPopUp, action: #selector(settingsChanged(_:)))
        for mode in Self.verificationModes {
            verificationPopUp.addItem(withTitle: L10n.string("verification.\(mode.rawValue)"))
        }
        verifyAfterCheckbox.setButtonType(.switch)
        configure(verifyAfterCheckbox, title: L10n.string("window.verifyAfterSending"), action: #selector(settingsChanged(_:)))

        configure(attemptsPopUp, action: #selector(settingsChanged(_:)))
        attemptsPopUp.addItems(withTitles: BackupSettings.attemptsRange.map(String.init))
        configure(concurrencyPopUp, action: #selector(settingsChanged(_:)))
        concurrencyPopUp.addItems(withTitles: BackupSettings.concurrencyRange.map(String.init))

        skipUnchangedCheckbox.setButtonType(.switch)
        configure(skipUnchangedCheckbox, title: L10n.string("window.skipUnchanged"), action: #selector(settingsChanged(_:)))
        configure(forgetHistoryButton, title: L10n.string("window.forgetHistory"), action: #selector(forgetHistory(_:)))
        forgetHistoryButton.controlSize = .small
        scheduleCheckbox.setButtonType(.switch)
        configure(scheduleCheckbox, title: L10n.string("window.schedule"), action: #selector(settingsChanged(_:)))
        scheduleTimePicker.datePickerStyle = .textFieldAndStepper
        scheduleTimePicker.datePickerElements = .hourMinute
        scheduleTimePicker.target = self
        scheduleTimePicker.action = #selector(settingsChanged(_:))
        lastRunLabel.textColor = .secondaryLabelColor
        lastRunLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        lastRunLabel.preferredMaxLayoutWidth = 440

        progressIndicator.isIndeterminate = false
        progressIndicator.minValue = 0
        progressIndicator.maxValue = 1
        progressIndicator.style = .bar

        configure(backUpAllButton, title: L10n.string("window.backUpAll"), action: #selector(backUpAll(_:)))
        backUpAllButton.keyEquivalent = "\r"
        configure(backUpSelectionButton, title: L10n.string("window.backUpSelection"), action: #selector(backUpSelection(_:)))
        configure(pauseButton, title: L10n.string("window.pause"), action: #selector(togglePause(_:)))
        configure(stopButton, title: L10n.string("window.stop"), action: #selector(stop(_:)))
        configure(copyReportButton, title: L10n.string("window.copyReport"), action: #selector(copyReport(_:)))

        noticeLabel.textColor = .systemRed
        noticeLabel.isHidden = true
        failuresLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        for (identifier, key, width) in [(Column.study, "window.column.study", 200.0),
                                         (Column.attempts, "window.column.attempts", 60.0),
                                         (Column.problem, "window.column.problem", 320.0)] {
            let column = NSTableColumn(identifier: identifier)
            column.title = L10n.string(key)
            column.width = width
            failuresTable.addTableColumn(column)
        }
        failuresTable.usesAlternatingRowBackgroundColors = true
        failuresTable.dataSource = self
        failuresTable.delegate = self
        failuresScroll.documentView = failuresTable
        failuresScroll.hasVerticalScroller = true
        failuresScroll.borderType = .bezelBorder

        let destinationRow = NSStackView(views: [destinationPopUp, refreshButton])
        destinationRow.spacing = 8
        destinationPopUp.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let incrementalRow = NSStackView(views: [skipUnchangedCheckbox, forgetHistoryButton])
        incrementalRow.spacing = 8
        let scheduleRow = NSStackView(views: [scheduleCheckbox, scheduleTimePicker])
        scheduleRow.spacing = 8

        let grid = NSGridView(views: [
            [label("window.destination"), destinationRow],
            [NSGridCell.emptyContentView, destinationNote],
            [label("window.verification"), verificationPopUp],
            [NSGridCell.emptyContentView, verifyAfterCheckbox],
            [label("window.attempts"), attemptsPopUp],
            [label("window.concurrency"), concurrencyPopUp],
            [label("window.incremental"), incrementalRow],
            [label("window.automatic"), scheduleRow],
            [NSGridCell.emptyContentView, lastRunLabel]
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 8

        let buttons = NSStackView(views: [backUpAllButton, backUpSelectionButton, NSView(), pauseButton, stopButton])
        buttons.spacing = 8

        let failuresHeader = NSStackView(views: [failuresLabel, NSView(), copyReportButton])
        failuresHeader.spacing = 8

        let content = NSStackView(views: [noticeLabel, grid, progressIndicator, statusLabel, buttons,
                                          failuresHeader, failuresScroll])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        // Height the window has beyond what the controls need goes to the
        // failures table, not between the rows of the settings grid.
        content.distribution = .fill
        grid.setContentHuggingPriority(.defaultLow + 1, for: .vertical)
        failuresScroll.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        content.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            container.widthAnchor.constraint(equalToConstant: 640),
            noticeLabel.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            failuresHeader.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            failuresScroll.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            failuresScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            progressIndicator.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            statusLabel.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40),
            destinationNote.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            lastRunLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            destinationPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 300)
        ])
        window.contentView = container
    }

    private func configure(_ control: NSControl, title: String? = nil, action: Selector) {
        if let title, let button = control as? NSButton {
            button.title = title
        }
        control.target = self
        control.action = action
    }

    private func label(_ key: String) -> NSTextField {
        NSTextField(labelWithString: L10n.string(key))
    }

    // MARK: rendering

    func render(_ state: BackupWindowState) {
        self.state = state
        let settings = state.settings

        destinationPopUp.removeAllItems()
        for destination in state.destinations {
            destinationPopUp.addItem(withTitle: destination.displayName)
            destinationPopUp.lastItem?.representedObject = destination.id
        }
        if let id = settings.destinationNodeID, let index = state.destinations.firstIndex(where: { $0.id == id }) {
            destinationPopUp.selectItem(at: index)
        }
        destinationNote.stringValue = state.destinationsProblem ?? L10n.string("window.destinationNote")

        verificationPopUp.selectItem(at: Self.verificationModes.firstIndex(of: settings.verification) ?? 0)
        verifyAfterCheckbox.state = settings.verifyAfterSending ? .on : .off
        attemptsPopUp.selectItem(withTitle: String(settings.maxAttempts))
        concurrencyPopUp.selectItem(withTitle: String(settings.maxConcurrentStudies))
        skipUnchangedCheckbox.state = settings.skipUnchangedStudies ? .on : .off
        scheduleCheckbox.state = settings.schedule.isEnabled ? .on : .off
        var components = DateComponents()
        components.hour = settings.schedule.hour
        components.minute = settings.schedule.minute
        scheduleTimePicker.dateValue = Calendar.current.date(from: components) ?? Date()
        lastRunLabel.stringValue = Self.describe(lastRun: state.lastRun, next: state.nextScheduledRun)

        let editable = !state.isRunning
        for control in [destinationPopUp, refreshButton, verificationPopUp, verifyAfterCheckbox, attemptsPopUp,
                        concurrencyPopUp, skipUnchangedCheckbox, forgetHistoryButton, scheduleCheckbox,
                        scheduleTimePicker, backUpAllButton, backUpSelectionButton] as [NSControl] {
            control.isEnabled = editable
        }
        destinationPopUp.isEnabled = editable && !state.destinations.isEmpty
        backUpAllButton.isEnabled = editable && !state.destinations.isEmpty
        backUpSelectionButton.isEnabled = editable && !state.destinations.isEmpty
        pauseButton.isEnabled = state.isRunning
        stopButton.isEnabled = state.isRunning
        pauseButton.title = L10n.string(state.isPaused ? "window.resume" : "window.pause")

        progressIndicator.doubleValue = state.isRunning ? state.fractionCompleted : 0
        statusLabel.stringValue = state.status

        noticeLabel.stringValue = state.notice ?? ""
        noticeLabel.isHidden = state.notice == nil
        failuresLabel.stringValue = state.failures.isEmpty
            ? L10n.string("window.noFailures")
            : L10n.format("window.failures", state.failures.count)
        copyReportButton.isEnabled = state.canCopyReport
        failuresTable.reloadData()
    }

    private static func describe(lastRun: BackupHistory.RunRecord?, next: Date?) -> String {
        var lines: [String] = []
        if let run = lastRun {
            lines.append(L10n.format("window.lastRun", run.finishedAt.formatted(date: .abbreviated, time: .shortened),
                                     run.sent, run.skipped, run.failed))
        } else {
            lines.append(L10n.string("window.noLastRun"))
        }
        if let next {
            lines.append(L10n.format("window.nextRun", next.formatted(date: .abbreviated, time: .shortened)))
        }
        return lines.joined(separator: "\n")
    }

    /// Tells the user that a run did not back everything up.
    func showRunProblem(summary: String, details: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = summary
        alert.informativeText = details
        alert.beginSheetModal(for: window)
    }

    // MARK: failures table

    func numberOfRows(in tableView: NSTableView) -> Int {
        state?.failures.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let result = state?.failures[row], let identifier = tableColumn?.identifier else { return nil }
        let text: String
        switch identifier {
        case Column.study: text = BackupReportFormatter.title(of: result.study)
        case Column.attempts: text = String(result.attempts)
        default: text = result.failure.map(BackupReportFormatter.describe) ?? ""
        }
        let field = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField)
            ?? NSTextField(labelWithString: "")
        field.identifier = identifier
        field.lineBreakMode = .byTruncatingTail
        field.stringValue = text
        field.toolTip = identifier == Column.study ? result.study.studyInstanceUID : text
        return field
    }

    func showStartError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("alert.cannotStart")
        alert.informativeText = error.localizedDescription
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: actions

    @objc private func settingsChanged(_ sender: Any?) {
        guard var settings = state?.settings else { return }
        if let id = destinationPopUp.selectedItem?.representedObject as? String {
            settings.destinationNodeID = id
        }
        let index = verificationPopUp.indexOfSelectedItem
        if Self.verificationModes.indices.contains(index) {
            settings.verification = Self.verificationModes[index]
        }
        settings.verifyAfterSending = verifyAfterCheckbox.state == .on
        if let attempts = Int(attemptsPopUp.titleOfSelectedItem ?? "") { settings.maxAttempts = attempts }
        if let studies = Int(concurrencyPopUp.titleOfSelectedItem ?? "") { settings.maxConcurrentStudies = studies }
        settings.skipUnchangedStudies = skipUnchangedCheckbox.state == .on
        let time = Calendar.current.dateComponents([.hour, .minute], from: scheduleTimePicker.dateValue)
        settings.schedule = BackupSchedule(isEnabled: scheduleCheckbox.state == .on,
                                           hour: time.hour ?? settings.schedule.hour,
                                           minute: time.minute ?? settings.schedule.minute)
        delegate?.backupWindow(didChange: settings)
    }

    @objc private func refresh(_ sender: Any?) { delegate?.backupWindowRequestsRefresh() }
    @objc private func backUpAll(_ sender: Any?) { delegate?.backupWindowRequestsStart(.allStudies) }
    @objc private func backUpSelection(_ sender: Any?) { delegate?.backupWindowRequestsStart(.selectedStudies) }
    @objc private func togglePause(_ sender: Any?) { delegate?.backupWindowRequestsPauseToggle() }
    @objc private func stop(_ sender: Any?) { delegate?.backupWindowRequestsStop() }
    @objc private func copyReport(_ sender: Any?) { delegate?.backupWindowRequestsCopyReport() }
    @objc private func forgetHistory(_ sender: Any?) { delegate?.backupWindowRequestsForgetHistory() }
}
