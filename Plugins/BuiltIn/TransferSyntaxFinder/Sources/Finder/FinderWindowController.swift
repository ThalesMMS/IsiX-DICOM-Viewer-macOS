import AppKit

final class FinderWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let matchMode = NSPopUpButton(frame: .zero, pullsDown: false)
    private let uid = NSTextField(string: "")
    private let presets = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scope = NSPopUpButton(frame: .zero, pullsDown: false)
    private let mode = NSPopUpButton(frame: .zero, pullsDown: false)
    private let enableCompression = NSButton(checkboxWithTitle: L10n.string("window.enableCompression"), target: nil, action: nil)
    private let allowLossy = NSButton(checkboxWithTitle: L10n.string("window.allowLossy"), target: nil, action: nil)
    private let quickScan = NSButton(checkboxWithTitle: L10n.string("window.quickScan"), target: nil, action: nil)
    private let search = NSButton(title: L10n.string("window.search"), target: nil, action: nil)
    private let refine = NSButton(title: L10n.string("window.refine"), target: nil, action: nil)
    private let cancel = NSButton(title: L10n.string("common.cancel"), target: nil, action: nil)
    private let compress = NSButton(title: L10n.string("window.compress"), target: nil, action: nil)
    private let csv = NSButton(title: L10n.string("window.exportCSV"), target: nil, action: nil)
    private let details = NSButton(title: L10n.string("window.details"), target: nil, action: nil)
    private let reveal = NSButton(title: L10n.string("window.reveal"), target: nil, action: nil)
    private let selectAll = NSButton(title: L10n.string("window.selectAll"), target: nil, action: nil)
    private let album = NSButton(title: L10n.string("window.album"), target: nil, action: nil)
    private let openLog = NSButton(title: L10n.string("window.openLog"), target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: L10n.string("status.readOnly"))
    private let filterStatus = NSTextField(labelWithString: L10n.string("status.noSearch"))
    private let progress = NSProgressIndicator()
    private let table = NSTableView()
    private let queue = DispatchQueue(label: "org.thalesmms.TransferSyntaxFinder.worker", qos: .utility)
    private var report: ScanReport?
    private var session: FinderSession?
    private let host: FinderHost
    private var token: CancellationToken?
    private var busy = false
    private var searchedCriteria: ScanCriteria?
    private var searchedScope = -1
    private var lastLog: URL?
    private let preferenceKey = "org.thalesmms.TransferSyntaxFinder.searchUID"

    init(host: FinderHost) {
        self.host = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Transfer Syntax Finder — \(host.name)"
        window.minSize = NSSize(width: 1000, height: 620)
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("TSFinderWindow")
        buildInterface()
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("Use init().") }

    private func buildInterface() {
        guard let content = window?.contentView else { return }
        let title = NSTextField(labelWithString: "Transfer Syntax Finder")
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        let description = NSTextField(wrappingLabelWithString: L10n.string("window.description"))
        uid.stringValue = UserDefaults.standard.string(forKey: preferenceKey) ?? "1.2.840.10008.1.2.1"
        uid.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        uid.placeholderString = L10n.string("window.uidPlaceholder")
        uid.delegate = self
        uid.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        matchMode.addItems(withTitles: [L10n.string("window.equalTo"), L10n.string("window.differentFrom")])
        matchMode.target = self; matchMode.action = #selector(optionsChanged)
        quickScan.toolTip = L10n.string("window.quickScanHelp")
        presets.addItem(withTitle: L10n.string("window.knownUIDs"))
        presets.addItems(withTitles: DICOMUID.names.map { $0.1 })
        presets.target = self; presets.action = #selector(presetChanged)
        scope.addItems(withTitles: [L10n.string("window.scopeAll"), L10n.string("window.scopeSelected")])
        scope.target = self; scope.action = #selector(optionsChanged)
        mode.addItems(withTitles: [L10n.string("window.modeExport"), L10n.string("window.modeReplaceWithBackup"),
                                   L10n.string("window.modeReplaceWithoutBackup")])
        mode.target = self; mode.action = #selector(optionsChanged)
        search.target = self; search.action = #selector(startScan)
        refine.target = self; refine.action = #selector(refineSelected)
        cancel.target = self; cancel.action = #selector(cancelWork)
        enableCompression.target = self; enableCompression.action = #selector(optionsChanged)
        allowLossy.target = self; allowLossy.action = #selector(optionsChanged)
        compress.target = self; compress.action = #selector(startCompression)
        csv.target = self; csv.action = #selector(exportCSV)
        details.target = self; details.action = #selector(showDetails)
        reveal.target = self; reveal.action = #selector(revealFiles)
        selectAll.target = self; selectAll.action = #selector(selectEveryRow)
        album.target = self; album.action = #selector(createAlbum)
        album.toolTip = L10n.format("window.albumHelp", host.name)
        openLog.target = self; openLog.action = #selector(revealLog)
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        progress.widthAnchor.constraint(equalToConstant: 20).isActive = true
        progress.heightAnchor.constraint(equalToConstant: 20).isActive = true
        status.maximumNumberOfLines = 3
        filterStatus.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        filterStatus.lineBreakMode = .byTruncatingMiddle
        let columns: [(String, String, CGFloat)] = [
            ("patient", L10n.string("column.patient"), 180), ("id", L10n.string("column.id"), 110), ("study", L10n.string("column.study"), 260),
            ("date", L10n.string("column.date"), 105), ("modality", L10n.string("column.modality"), 105),
            ("syntaxes", L10n.string("column.syntaxes"), 170), ("files", L10n.string("column.files"), 110)
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.minWidth = 65
            table.addTableColumn(column)
        }
        table.delegate = self; table.dataSource = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true; table.rowHeight = 27
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.doubleAction = #selector(revealFiles); table.target = self
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let note = NSTextField(wrappingLabelWithString: host.codec == nil
            ? L10n.format("window.noCodecNote", host.name)
            : L10n.format("window.codecNote", host.name))
        note.font = .systemFont(ofSize: 11)
        var views: [NSView] = [title, description,
            row([NSTextField(labelWithString: "TransferSyntaxUID"), matchMode, uid, presets]),
            row([scope, quickScan, search, cancel, progress]), filterStatus, scroll,
            row([selectAll, refine, album, reveal, csv, details, openLog])]
        // Compression only where the host gives plugins its codec.
        if host.codec != nil { views += [row([enableCompression, mode]), row([allowLossy, compress])] }
        views += [note, status]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            description.widthAnchor.constraint(equalTo: stack.widthAnchor),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            filterStatus.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        updateControls()
    }
    private func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views); row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
        return row
    }
    private var selectedStudies: [StudyResult] {
        guard let report else { return [] }
        return table.selectedRowIndexes.compactMap { report.studies.indices.contains($0) ? report.studies[$0] : nil }
    }
    /// Quick-scan toggling does not invalidate results: a sampled report blocks compression by itself.
    private var inputMatchesResults: Bool {
        guard let searchedCriteria else { return false }
        return uid.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == searchedCriteria.uid
            && (matchMode.indexOfSelectedItem == 1) == searchedCriteria.excluding && scope.indexOfSelectedItem == searchedScope
    }
    private var sampledResults: Bool { report?.criteria.sampled ?? false }
    private func updateControls() {
        let hasResults = !(report?.studies.isEmpty ?? true)
        uid.isEnabled = !busy; presets.isEnabled = !busy; scope.isEnabled = !busy
        matchMode.isEnabled = !busy; quickScan.isEnabled = !busy
        search.isEnabled = !busy; cancel.isEnabled = busy
        refine.isEnabled = !busy && sampledResults && !selectedStudies.isEmpty && inputMatchesResults
        enableCompression.isEnabled = !busy
        mode.isEnabled = !busy && enableCompression.state == .on
        allowLossy.isEnabled = !busy && enableCompression.state == .on && mode.indexOfSelectedItem == 0
        if mode.indexOfSelectedItem != 0 { allowLossy.state = .off }
        compress.isEnabled = !busy && enableCompression.state == .on && !selectedStudies.isEmpty && inputMatchesResults
            && !(report?.cancelled ?? true) && (host.codec?.isAvailable() ?? false)
        csv.isEnabled = !busy && hasResults
        selectAll.isEnabled = !busy && hasResults
        album.isEnabled = !busy && !selectedStudies.isEmpty && session != nil
        reveal.isEnabled = !busy && !selectedStudies.isEmpty
        details.isEnabled = !busy && report != nil
        openLog.isEnabled = !busy && lastLog != nil
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }
    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message; alert.runModal()
    }
    @objc private func presetChanged() {
        if presets.indexOfSelectedItem > 0 { uid.stringValue = DICOMUID.names[presets.indexOfSelectedItem-1].0 }
        updateControls()
    }
    @objc private func optionsChanged() { updateControls() }
    func controlTextDidChange(_ obj: Notification) { updateControls() }
    func tableViewSelectionDidChange(_ notification: Notification) { updateControls() }
    @objc private func selectEveryRow() { table.selectAll(nil); updateControls() }
    @objc private func cancelWork() {
        token?.cancel()
        status.stringValue = L10n.string("status.cancelRequested")
        cancel.isEnabled = false
    }
    @objc private func startScan() {
        guard !busy else { return }
        let requestedUID = uid.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DICOMUID.isValid(requestedUID) else { alert(L10n.string("alert.invalidUID.title"), L10n.string("alert.invalidUID.message")); return }
        do {
            let captured = try host.capture(scope.indexOfSelectedItem == 1)
            searchedScope = scope.indexOfSelectedItem
            UserDefaults.standard.set(requestedUID, forKey: preferenceKey)
            runScan(captured, ScanCriteria(uid: requestedUID, excluding: matchMode.indexOfSelectedItem == 1,
                                           sampled: quickScan.state == .on), scopeNote: "")
        } catch { alert(L10n.string("alert.searchNotStarted"), error.localizedDescription) }
    }
    /// Completes a sampled search: every file, but only in the studies selected from the sample.
    @objc private func refineSelected() { completeSample(then: nil) }
    /// Reads every file of the selected studies from a sampled search; `then` runs if it finishes uncancelled.
    private func completeSample(then: (() -> Void)?) {
        guard !busy, let report, report.criteria.sampled, inputMatchesResults, let session, session.isCurrent() else {
            alert(L10n.string("alert.searchAgain.title"), L10n.string("alert.searchAgain.sinceQuickSearch")); return
        }
        let studyUIDs = Array(Set(selectedStudies.map(\.uid).filter { !$0.isEmpty }))
        guard !studyUIDs.isEmpty else { alert(L10n.string("alert.noStudyUID.title"), L10n.string("alert.noStudyUID.message")); return }
        let criteria = ScanCriteria(uid: report.criteria.uid, excluding: report.criteria.excluding, sampled: false)
        runScan(session.restrictedSession(toStudies: studyUIDs), criteria, scopeNote: " · " + L10n.format("status.quickSearchStudies", studyUIDs.count), then: then)
    }
    private func runScan(_ captured: FinderSession, _ criteria: ScanCriteria, scopeNote: String, then: (() -> Void)? = nil) {
        session = captured; searchedCriteria = criteria
        report = nil; table.reloadData()
        filterStatus.stringValue = L10n.format("status.filter", criteria.label + scopeNote)
        let cancellation = CancellationToken(); token = cancellation
        busy = true; status.stringValue = L10n.string("status.readingHeaders"); updateControls()
        queue.async { [weak self] in
            do {
                let scan = try FinderEngine.scan(session: captured, criteria: criteria, token: cancellation) { text in
                    DispatchQueue.main.async { self?.status.stringValue = text }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.report = scan; self.table.reloadData(); self.busy = false
                    self.status.stringValue = scan.summary + (criteria.sampled && !scan.studies.isEmpty
                        ? "\n" + L10n.string("status.sampledResult") : "")
                    self.updateControls()
                    if !scan.cancelled { then?() }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.busy = false; self?.status.stringValue = L10n.format("status.searchStopped", error.localizedDescription)
                    self?.updateControls()
                }
            }
        }
    }
    @objc private func startCompression() {
        // A sample does not list every file: read all files of the selected studies first, then continue here.
        if sampledResults, !busy, enableCompression.state == .on {
            completeSample { [weak self] in
                guard let self else { return }
                self.table.selectAll(nil); self.updateControls()
                if self.selectedStudies.isEmpty { self.status.stringValue += "\n" + L10n.string("status.nothingToCompress") }
                else { self.startCompression() }
            }
            return
        }
        guard let codec = host.codec else { return }
        guard !busy, inputMatchesResults, let session, session.isCurrent(), !(report?.cancelled ?? true), !sampledResults,
              enableCompression.state == .on else { alert(L10n.string("alert.searchAgain.title"), L10n.string("alert.searchAgain.changedOrIncomplete")); return }
        let files = selectedStudies.flatMap(\.files)
        guard !files.isEmpty else { return }
        let replace = mode.indexOfSelectedItem != 0, keepBackup = mode.indexOfSelectedItem == 1
        if replace && session.readOnly { alert(L10n.string("alert.readOnlyDatabase.title"), L10n.string("alert.readOnlyDatabase.message")); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.message = !replace ? L10n.string("panel.exportFolder")
            : keepBackup ? L10n.string("panel.backupFolder")
            : L10n.string("panel.workFolder")
        panel.prompt = L10n.string("panel.useFolder")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let confirm = NSAlert()
        confirm.alertStyle = .warning
        confirm.messageText = !replace ? L10n.format("confirm.export.title", files.count)
            : keepBackup ? L10n.format("confirm.replace.title", files.count) : L10n.format("confirm.replaceWithoutBackup.title", files.count)
        let processed: String = L10n.format("confirm.scope", selectedStudies.count, report?.criteria.label ?? "")
        let waiver: String = replace && !keepBackup ? L10n.string("confirm.withoutBackupWarning") + "\n\n" : ""
        let steps: String = keepBackup ? L10n.string("confirm.replaceStepsWithBackup") : L10n.string("confirm.replaceSteps")
        let effect: String = replace ? L10n.string("confirm.replaceNotice") + " " + steps + "\n\n" + L10n.string("confirm.notAtomic")
            : L10n.string("confirm.exportNotice")
        let lossy: String = allowLossy.state == .on ? L10n.string("confirm.lossyAllowed") : L10n.string("confirm.lossyNotAllowed")
        confirm.informativeText = processed + "\n\n" + waiver + effect + "\n\n" + lossy
        confirm.addButton(withTitle: L10n.string("common.cancel"))
        confirm.addButton(withTitle: !replace ? L10n.string("confirm.export.button")
            : keepBackup ? L10n.string("confirm.replace.button") : L10n.string("confirm.replaceWithoutBackup.button"))
        guard confirm.runModal() == .alertSecondButtonReturn, session.isCurrent() else { return }
        let options = JobOptions(mode: replace ? .replace : .export, destination: destination,
            allowLossyExport: allowLossy.state == .on, keepBackup: keepBackup, databaseRoot: URL(fileURLWithPath: session.dataDirectory),
            databaseBase: URL(fileURLWithPath: session.databaseIdentifier))
        let cancellation = CancellationToken(); token = cancellation
        lastLog = nil
        busy = true; status.stringValue = L10n.string("status.preparing"); updateControls()
        queue.async { [weak self] in
            do {
                let result = try CompressionJob(options: options, codec: codec, token: cancellation).run(files: files) { text in
                    DispatchQueue.main.async { self?.status.stringValue = text }
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.busy = false; self.lastLog = result.directory
                    self.report = nil; self.table.reloadData()
                    self.status.stringValue = result.summary
                    self.filterStatus.stringValue = L10n.string("status.operationFinished")
                    self.enableCompression.state = .off; self.allowLossy.state = .off; self.updateControls()
                    if let error = result.firstError { self.alert(L10n.string("alert.jobProblems.title"), result.summary + "\n\n" + L10n.format("alert.jobProblems.first", error)) }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.busy = false; self?.report = nil; self?.table.reloadData()
                    self?.status.stringValue = L10n.format("status.failed", error.localizedDescription)
                    self?.enableCompression.state = .off; self?.allowLossy.state = .off; self?.updateControls()
                    self?.alert(L10n.string("alert.jobStopped.title"), error.localizedDescription + "\n\n" + L10n.string("alert.jobStopped.message"))
                }
            }
        }
    }
    @objc private func createAlbum() {
        let studies = selectedStudies
        let studyUIDs = Array(Set(studies.map(\.uid).filter { !$0.isEmpty }))
        guard !busy, let session, let report, !studyUIDs.isEmpty else {
            alert(L10n.string("alert.noStudies.title"), L10n.string("alert.noStudies.message")); return
        }
        let prompt = NSAlert()
        prompt.messageText = L10n.format("album.title", studyUIDs.count)
        prompt.informativeText = L10n.string("album.message")
            + (report.criteria.sampled ? "\n\n" + L10n.string("album.fromQuickSearch") : "")
        let name = NSTextField(string: "TS " + (report.criteria.excluding ? "≠ " : "= ") + DICOMUID.name(report.criteria.uid))
        name.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        prompt.accessoryView = name
        prompt.addButton(withTitle: L10n.string("album.create")); prompt.addButton(withTitle: L10n.string("common.cancel"))
        prompt.window.initialFirstResponder = name
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        do {
            let result = try session.createAlbum(named: name.stringValue, studyUIDs: studyUIDs)
            let created = result["name"] as? String ?? name.stringValue
            let count = (result["studies"] as? NSNumber)?.intValue ?? 0
            status.stringValue = L10n.format("album.created", created, count)
                + (count < studyUIDs.count ? " " + L10n.format("album.notAdded", studyUIDs.count - count) : "")
        } catch { alert(L10n.string("album.failed"), error.localizedDescription) }
    }
    @objc private func revealFiles() {
        let paths = selectedStudies.flatMap(\.files).prefix(20).map(\.url)
        if !paths.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(paths) }
    }
    @objc private func revealLog() { if let lastLog { NSWorkspace.shared.open(lastLog) } }
    @objc private func showDetails() {
        guard let report else { return }
        let warnings = report.examples.isEmpty ? L10n.string("details.noReadErrors")
            : L10n.string("details.firstUnreadable") + "\n" + report.examples.joined(separator: "\n")
        alert(L10n.string("details.title"), L10n.format("status.filter", report.criteria.label) + "\n" + report.summary + "\n\n" + warnings
              + "\n\n" + L10n.string("details.noFileMeta"))
    }
    @objc private func exportCSV() {
        guard let report else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "transfer-syntax-results.csv"
        panel.message = L10n.string("csv.warning")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func quote(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let protected = ["=", "+", "-", "@"].contains(String(trimmed.prefix(1))) ? "'" + text : text
            return "\"" + protected.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let formatter = ISO8601DateFormatter()
        let filter = (report.criteria.excluding ? "not " : "equals ") + report.criteria.uid
        let search = report.criteria.sampled ? "first-image-per-series" : "all-files"
        var lines = ["StudyInstanceUID,PatientName,PatientID,StudyDescription,StudyDate,Modalities,TransferSyntaxUID,FilePath,Bytes,Filter,Search"]
        for study in report.studies {
            for file in study.files {
                let fields = [study.uid, study.patient, study.patientID, study.description,
                    study.date.map { formatter.string(from: $0) } ?? "", study.modalities.sorted().joined(separator: "/"),
                    file.meta.transferSyntaxUID, file.url.path, String(file.stamp.size), filter, search]
                lines.append(fields.map(quote).joined(separator: ","))
            }
        }
        do {
            try (lines.joined(separator: "\r\n") + "\r\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { alert(L10n.string("csv.failed"), error.localizedDescription) }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { report?.studies.count ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let report, report.studies.indices.contains(row), let key = tableColumn?.identifier.rawValue else { return nil }
        let study = report.studies[row]
        let value: String
        switch key {
        case "patient": value = study.patient
        case "id": value = study.patientID
        case "study": value = study.description
        case "date": value = study.date.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .none) } ?? ""
        case "modality": value = study.modalities.sorted().joined(separator: "/")
        case "syntaxes": value = study.syntaxes.sorted().map(DICOMUID.name).joined(separator: " / ")
        case "files": value = report.criteria.sampled ? L10n.format("column.filesSampled", study.files.count, study.inspected) : String(study.files.count)
        default: value = ""
        }
        let identifier = NSUserInterfaceItemIdentifier("cell-" + key)
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView { cell = reused }
        else {
            cell = NSTableCellView(); cell.identifier = identifier
            let field = NSTextField(labelWithString: ""); field.lineBreakMode = .byTruncatingTail
            field.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(field); cell.textField = field
            NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        }
        cell.textField?.stringValue = value; cell.toolTip = value
        return cell
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { NSSound.beep(); status.stringValue = L10n.string("status.cancelBeforeClosing"); return false }
        return true
    }
}
