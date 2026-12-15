// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import AppKit
import UniformTypeIdentifiers

/// Review UI only. The plugin owns the source binding and checks it again before
/// navigating or creating a ROI. No callback is triggered by displaying a result.
@MainActor
final class AIReportWindowController: NSWindowController, NSWindowDelegate,
                                      NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onAnalyze: (@MainActor (String, AIReportConfiguration, String) -> Void)?
    var onCancel: (@MainActor () -> Void)?
    var onSelectFinding: (@MainActor (AIReportFinding) -> Void)?
    var onApplyROIs: (@MainActor () -> Void)?
    var onRemoveROIs: (@MainActor () -> Void)?
    var onClose: (@MainActor () -> Void)?

    private let defaults = UserDefaults(suiteName: "org.isix.AIReport.settings") ?? .standard
    private let apiKeyField = NSSecureTextField()
    private let saveKeyButton = NSButton()
    private let deleteKeyButton = NSButton()
    private let modelField = NSTextField()
    private let effortPopUp = NSPopUpButton()
    private let clinicalContextView = NSTextView()
    private let consentCheckbox = NSButton(checkboxWithTitle: "Autorizo enviar esta série e o contexto à OpenAI para esta análise.",
                                           target: nil, action: nil)
    private let analyzeButton = NSButton()
    private let cancelButton = NSButton()
    private let statusLabel = NSTextField(wrappingLabelWithString: "Pronto para analisar a série selecionada.")
    private let progressIndicator = NSProgressIndicator()
    private let noticeLabel = NSTextField(wrappingLabelWithString: "")
    private let reportLabel = NSTextField(labelWithString: "Rascunho editável")
    private let reportView = NSTextView()
    private let findingsLabel = NSTextField(labelWithString: "Achados")
    private let findingsTable = NSTableView()
    private let selectionDetails = NSTextField(wrappingLabelWithString: "Selecione um achado para visualizar sua localização na série de origem.")
    private let copyButton = NSButton()
    private let exportTextButton = NSButton()
    private let exportJSONButton = NSButton()
    private let applyButton = NSButton()
    private let removeButton = NSButton()

    private var run: AIReportRun?
    private var findings: [AIReportFinding] = []
    private var isBusy = false
    private var isSourceAvailable = true
    private var hasCurrentResult = false
    private var cancellationRequested = false
    private var didClose = false

    private enum Column {
        static let severity = NSUserInterfaceItemIdentifier("severity")
        static let slice = NSUserInterfaceItemIdentifier("slice")
        static let title = NSUserInterfaceItemIdentifier("title")
    }

    init(seriesSummary: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_080, height: 850),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "IsiX — Rascunho por IA"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 980, height: 760)
        super.init(window: window)
        window.delegate = self
        buildInterface(in: window, seriesSummary: seriesSummary)
        loadSettings()
        refreshControls()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func setBusy(_ busy: Bool) {
        guard !didClose else { return }
        isBusy = busy
        if busy {
            cancellationRequested = false
            consentCheckbox.state = .off
            // Preserve a previous edited draft for copying/export, but never
            // let it drive the new job's source binding after a failed rerun.
            hasCurrentResult = false
            if run != nil {
                reportLabel.stringValue = "Rascunho anterior"
                findingsLabel.stringValue = "Achados anteriores (\(findings.count))"
            }
            noticeLabel.stringValue = ""
            noticeLabel.isHidden = true
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
        refreshControls()
    }

    func setStatus(_ text: String) {
        guard !didClose else { return }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = text
    }

    func display(_ run: AIReportRun) {
        guard !didClose else { return }
        self.run = run
        findings = run.document.findings.sorted { $0.severity > $1.severity }
        hasCurrentResult = true
        reportLabel.stringValue = "Rascunho editável"
        findingsLabel.stringValue = "Achados (\(findings.count))"
        reportView.string = run.document.markdown(model: run.model)
        reportView.isEditable = true
        reportView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        findingsTable.reloadData()
        findingsTable.deselectAll(nil)
        selectionDetails.stringValue = "Selecione um achado para visualizar sua localização na série de origem."
        setBusy(false)
        var detail = "Concluído · \(findings.count) achados"
        if run.elapsedSeconds.isFinite, run.elapsedSeconds >= 0, run.elapsedSeconds < Double(Int.max) {
            let elapsed = Int(run.elapsedSeconds.rounded(.down))
            detail = "Concluído em \(elapsed / 60) min \(elapsed % 60) s · \(findings.count) achados"
        }
        if let input = run.inputTokens, let output = run.outputTokens {
            detail += " · \(input) tokens de entrada / \(output) de saída"
        }
        setStatus(detail)
        if !run.cleanupWarnings.isEmpty {
            showNotice(run.cleanupWarnings.joined(separator: "\n"), color: .systemOrange)
        }
    }

    /// A terminal analysis error. Local save/Keychain failures use showNotice
    /// instead, so they cannot accidentally mark an in-flight analysis idle.
    func showError(_ error: Error) {
        guard !didClose else { return }
        setBusy(false)
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = error.localizedDescription
    }

    func sourceClosed() {
        guard !didClose else { return }
        isSourceAvailable = false
        if isBusy, !cancellationRequested {
            cancellationRequested = true
            onCancel?()
        }
        showNotice("A série de origem foi fechada. O rascunho continua disponível para copiar ou exportar; a navegação e as ROIs estão desativadas.",
                   color: .secondaryLabelColor)
        refreshControls()
    }

    // MARK: interface

    private func buildInterface(in window: NSWindow, seriesSummary: String) {
        let heading = NSTextField(labelWithString: "Revisão de TC com IA")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let source = NSTextField(wrappingLabelWithString: seriesSummary)
        source.textColor = .secondaryLabelColor
        source.font = .systemFont(ofSize: 12)
        source.maximumNumberOfLines = 2

        apiKeyField.placeholderString = "Chave da API da OpenAI"
        apiKeyField.delegate = self
        apiKeyField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        apiKeyField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configure(saveKeyButton, title: "Salvar chave", action: #selector(saveKey(_:)))
        saveKeyButton.toolTip = "Armazenar no Acesso às Chaves do macOS. A chave não é gravada nas preferências."
        configure(deleteKeyButton, title: "Apagar chave salva", action: #selector(deleteKey(_:)))
        let keyRow = horizontal([apiKeyField, saveKeyButton, deleteKeyButton])

        modelField.placeholderString = "gpt-6.3-astra"
        modelField.delegate = self
        effortPopUp.addItems(withTitles: ["Baixo", "Médio", "Alto", "Muito alto", "Máximo"])
        for (item, value) in zip(effortPopUp.itemArray, ["low", "medium", "high", "xhigh", "max"]) {
            item.representedObject = value
        }
        let effortLabel = NSTextField(labelWithString: "Raciocínio:")
        let modelRow = horizontal([modelField, effortLabel, effortPopUp])
        modelField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        modelField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for field in [apiKeyField, modelField] {
            field.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: 249), for: .horizontal)
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        }
        effortPopUp.widthAnchor.constraint(equalToConstant: 130).isActive = true

        let contextScroll = textScroll(for: clinicalContextView, editable: true)
        clinicalContextView.setAccessibilityLabel("Contexto clínico opcional, sem identificadores do paciente")
        contextScroll.heightAnchor.constraint(equalToConstant: 58).isActive = true
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "API:"), keyRow],
            [NSTextField(labelWithString: "Modelo:"), modelRow],
            [NSTextField(labelWithString: "Contexto clínico:"), contextScroll]
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 2).yPlacement = .top
        grid.columnSpacing = 10
        grid.rowSpacing = 8
        grid.column(at: 1).xPlacement = .fill

        let disclosure = NSTextField(wrappingLabelWithString:
            "A análise envia os voxels da série de TC, a geometria relativa e o contexto informado à OpenAI. Há cobrança de API e processamento. Use dados autorizados e não inclua identificadores no contexto. Revise o texto e as marcações antes de utilizá-los.")
        disclosure.font = .systemFont(ofSize: 12)
        disclosure.textColor = .secondaryLabelColor
        consentCheckbox.target = self
        consentCheckbox.action = #selector(consentChanged(_:))
        consentCheckbox.state = .off

        configure(analyzeButton, title: "Analisar série", action: #selector(analyze(_:)))
        analyzeButton.keyEquivalent = "\r"
        configure(cancelButton, title: "Cancelar análise", action: #selector(cancel(_:)))
        let actionRow = horizontal([analyzeButton, cancelButton, NSView()])
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = true
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.controlSize = .small
        noticeLabel.font = .systemFont(ofSize: 12)
        noticeLabel.maximumNumberOfLines = 3
        noticeLabel.isHidden = true

        reportLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        findingsLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let reportScroll = textScroll(for: reportView, editable: false)
        reportView.setAccessibilityLabel("Rascunho editável do relatório")
        let reportColumn = vertical([reportLabel, reportScroll], spacing: 8)

        for (identifier, title, width) in [
            (Column.severity, "Importância", 105.0),
            (Column.slice, "Corte", 50.0),
            (Column.title, "Achado", 240.0)
        ] {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            column.minWidth = identifier == Column.title ? 140 : width
            if identifier != Column.title { column.maxWidth = width + 20 }
            findingsTable.addTableColumn(column)
        }
        findingsTable.rowHeight = 28
        findingsTable.usesAlternatingRowBackgroundColors = true
        findingsTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        findingsTable.allowsMultipleSelection = false
        findingsTable.allowsEmptySelection = true
        findingsTable.dataSource = self
        findingsTable.delegate = self
        findingsTable.setAccessibilityLabel("Achados da análise")
        let findingsScroll = NSScrollView()
        findingsScroll.documentView = findingsTable
        findingsScroll.hasVerticalScroller = true
        findingsScroll.borderType = .bezelBorder
        selectionDetails.font = .systemFont(ofSize: 11)
        selectionDetails.textColor = .secondaryLabelColor
        selectionDetails.maximumNumberOfLines = 3
        selectionDetails.lineBreakMode = .byTruncatingTail
        let findingsColumn = vertical([findingsLabel, findingsScroll, selectionDetails], spacing: 8)
        let results = horizontal([reportColumn, findingsColumn], spacing: 14)
        results.alignment = .top
        let contentPriority = NSLayoutConstraint.Priority(rawValue: NSLayoutConstraint.Priority.defaultLow.rawValue - 1)
        reportScroll.setContentHuggingPriority(contentPriority, for: .vertical)
        findingsScroll.setContentHuggingPriority(contentPriority, for: .vertical)

        configure(copyButton, title: "Copiar rascunho", action: #selector(copyReport(_:)))
        configure(exportTextButton, title: "Exportar texto…", action: #selector(exportText(_:)))
        configure(exportJSONButton, title: "Exportar achados…", action: #selector(exportJSON(_:)))
        configure(applyButton, title: "Adicionar ROIs", action: #selector(applyROIs(_:)))
        configure(removeButton, title: "Remover ROIs da análise", action: #selector(removeROIs(_:)))
        let footer = horizontal([copyButton, exportTextButton, exportJSONButton, NSView(), applyButton, removeButton])

        let root = vertical([heading, source, grid, disclosure, consentCheckbox, actionRow,
                             statusLabel, progressIndicator, noticeLabel, results, footer], spacing: 8)
        root.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        root.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(root)
        window.contentView = container
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.topAnchor.constraint(equalTo: container.topAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            reportColumn.widthAnchor.constraint(equalTo: results.widthAnchor, multiplier: 0.57, constant: -7),
            reportColumn.heightAnchor.constraint(equalTo: results.heightAnchor),
            findingsColumn.heightAnchor.constraint(equalTo: results.heightAnchor),
            reportScroll.widthAnchor.constraint(equalTo: reportColumn.widthAnchor),
            findingsScroll.widthAnchor.constraint(equalTo: findingsColumn.widthAnchor),
            selectionDetails.widthAnchor.constraint(equalTo: findingsColumn.widthAnchor),
            results.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        ])
        for view in [source, grid, disclosure, actionRow, statusLabel, progressIndicator, noticeLabel, results, footer] {
            view.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -36).isActive = true
        }
        results.setContentHuggingPriority(NSLayoutConstraint.Priority(rawValue: NSLayoutConstraint.Priority.defaultLow.rawValue - 2), for: .vertical)
    }

    private func configure(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
    }

    private func horizontal(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.distribution = .fill
        return stack
    }

    private func vertical(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.distribution = .fill
        return stack
    }

    private func textScroll(for text: NSTextView, editable: Bool) -> NSScrollView {
        text.isRichText = false
        text.importsGraphics = false
        text.isEditable = editable
        text.isSelectable = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        return scroll
    }

    private func loadSettings() {
        modelField.stringValue = defaults.string(forKey: "model") ?? AIReportConfiguration().model
        let effort = defaults.string(forKey: "reasoningEffort") ?? AIReportConfiguration().reasoningEffort
        effortPopUp.selectItem(at: effortPopUp.itemArray.firstIndex { ($0.representedObject as? String) == effort } ?? 1)
        do { apiKeyField.stringValue = try APIKeyStore.read() ?? "" }
        catch { showNotice(error.localizedDescription, color: .systemOrange) }
    }

    private func refreshControls() {
        guard !didClose else { return }
        let keyPresent = !apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        apiKeyField.isEnabled = !isBusy
        saveKeyButton.isEnabled = !isBusy && keyPresent
        deleteKeyButton.isEnabled = !isBusy
        modelField.isEnabled = !isBusy
        effortPopUp.isEnabled = !isBusy
        clinicalContextView.isEditable = !isBusy && isSourceAvailable
        consentCheckbox.isEnabled = !isBusy && isSourceAvailable
        analyzeButton.isEnabled = !isBusy && isSourceAvailable && keyPresent && consentCheckbox.state == .on
        analyzeButton.title = run == nil ? "Analisar série" : "Analisar novamente"
        cancelButton.isEnabled = isBusy && !cancellationRequested
        copyButton.isEnabled = run != nil
        exportTextButton.isEnabled = run != nil
        exportJSONButton.isEnabled = run != nil
        let canMark = !isBusy && isSourceAvailable && hasCurrentResult
        applyButton.isEnabled = canMark && findings.contains { $0.location != nil }
        removeButton.isEnabled = canMark && findings.contains { $0.location != nil }
    }

    private func showNotice(_ text: String, color: NSColor) {
        guard !didClose else { return }
        noticeLabel.textColor = color
        noticeLabel.stringValue = text
        noticeLabel.toolTip = text
        noticeLabel.isHidden = text.isEmpty
    }

    // MARK: actions

    @objc private func consentChanged(_ sender: NSButton) { refreshControls() }

    func controlTextDidChange(_ notification: Notification) { refreshControls() }

    @objc private func saveKey(_ sender: NSButton) {
        guard !isBusy, !didClose else { return }
        do {
            try APIKeyStore.save(apiKeyField.stringValue)
            showNotice("Chave salva no Acesso às Chaves do macOS.", color: .secondaryLabelColor)
        } catch { showNotice(error.localizedDescription, color: .systemRed) }
    }

    @objc private func deleteKey(_ sender: NSButton) {
        guard !isBusy, !didClose else { return }
        do {
            try APIKeyStore.delete()
            apiKeyField.stringValue = ""
            showNotice("Chave salva removida.", color: .secondaryLabelColor)
            refreshControls()
        } catch { showNotice(error.localizedDescription, color: .systemRed) }
    }

    @objc private func analyze(_ sender: NSButton) {
        guard !isBusy, !didClose, isSourceAvailable, consentCheckbox.state == .on,
              let onAnalyze else { return }
        let key = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 512,
              key.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else {
            showError(AIReportError("Informe uma chave da API válida, sem espaços ou quebras de linha."))
            return
        }
        let clinicalContext = clinicalContextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clinicalContext.utf8.count <= 16_000 else {
            showError(AIReportError("O contexto clínico está muito longo. Resuma as informações e não inclua identificadores."))
            return
        }
        var configuration = AIReportConfiguration()
        configuration.model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.reasoningEffort = effortPopUp.selectedItem?.representedObject as? String ?? "medium"
        do { try configuration.validate() }
        catch { showError(error); return }
        defaults.set(configuration.model, forKey: "model")
        defaults.set(configuration.reasoningEffort, forKey: "reasoningEffort")
        setBusy(true)
        setStatus("Preparando a análise…")
        onAnalyze(key, configuration, clinicalContext)
    }

    @objc private func cancel(_ sender: NSButton) {
        guard isBusy, !didClose, !cancellationRequested else { return }
        cancellationRequested = true
        setStatus("Cancelando a análise e removendo os dados temporários…")
        refreshControls()
        onCancel?()
    }

    @objc private func copyReport(_ sender: NSButton) {
        guard run != nil, !didClose else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportView.string, forType: .string)
        showNotice("Rascunho copiado com as alterações exibidas.", color: .secondaryLabelColor)
    }

    @objc private func exportText(_ sender: NSButton) {
        guard run != nil, !didClose else { return }
        save(Data(reportView.string.utf8), filename: "rascunho-ia.md",
             type: UTType(filenameExtension: "md") ?? .plainText,
             title: "Exportar rascunho editado",
             message: "Salva o texto exibido, incluindo suas alterações.")
    }

    @objc private func exportJSON(_ sender: NSButton) {
        guard let run, !didClose else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            save(try encoder.encode(run.document), filename: "achados-ia.json", type: .json,
                 title: "Exportar achados originais",
                 message: "Salva a resposta estruturada original. As edições do rascunho são exportadas pela opção Exportar texto.")
        } catch { showNotice(error.localizedDescription, color: .systemRed) }
    }

    private func save(_ data: Data, filename: String, type: UTType, title: String, message: String) {
        guard let window, !didClose else { return }
        let panel = NSSavePanel()
        panel.title = title
        panel.message = message
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        Task { @MainActor [weak self] in
            let response = await panel.beginSheetModal(for: window)
            guard let self, !self.didClose, response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                self.showNotice("Arquivo exportado.", color: .secondaryLabelColor)
            } catch { self.showNotice(error.localizedDescription, color: .systemRed) }
        }
    }

    @objc private func applyROIs(_ sender: NSButton) {
        guard !isBusy, !didClose, isSourceAvailable, hasCurrentResult else { return }
        onApplyROIs?()
    }

    @objc private func removeROIs(_ sender: NSButton) {
        guard !isBusy, !didClose, isSourceAvailable, hasCurrentResult else { return }
        onRemoveROIs?()
    }

    // MARK: findings and lifecycle

    func numberOfRows(in tableView: NSTableView) -> Int { findings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard findings.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        let finding = findings[row]
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = identifier
        if cell.textField == nil {
            let text = NSTextField(labelWithString: "")
            text.font = .systemFont(ofSize: 12)
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        switch identifier {
        case Column.severity:
            cell.textField?.stringValue = "\(finding.severity) · \(finding.severityTitle)"
            cell.textField?.textColor = finding.severity >= 4 ? .systemOrange : .labelColor
        case Column.slice:
            cell.textField?.stringValue = finding.location.map { String($0.z + 1) } ?? "—"
            cell.textField?.textColor = .labelColor
        default:
            cell.textField?.stringValue = finding.title
            cell.textField?.textColor = .labelColor
        }
        cell.toolTip = "\(finding.title)\n\(finding.description)"
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = findingsTable.selectedRow
        guard findings.indices.contains(row), !didClose else { return }
        let finding = findings[row]
        selectionDetails.stringValue = finding.description
        selectionDetails.toolTip = finding.description
        guard !isBusy, isSourceAvailable, hasCurrentResult, finding.location != nil else { return }
        onSelectFinding?(finding)
    }

    func windowWillClose(_ notification: Notification) {
        guard !didClose else { return }
        didClose = true
        if isBusy, !cancellationRequested { onCancel?() }
        apiKeyField.stringValue = ""
        let closed = onClose
        onAnalyze = nil
        onCancel = nil
        onSelectFinding = nil
        onApplyROIs = nil
        onRemoveROIs = nil
        onClose = nil
        closed?()
    }
}
