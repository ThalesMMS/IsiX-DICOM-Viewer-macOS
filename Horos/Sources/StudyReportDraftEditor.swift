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
import UniformTypeIdentifiers

/// A study's uncommitted RTF document belongs to the application. A plugin
/// supplies only its proposed text. It has no access to the editable buffer,
/// the destination file, the user's selection or the undo manager.
@MainActor
final class StudyReportDraftEditor: NSWindowController, NSWindowDelegate, NSTextViewDelegate, DraftEditor {
    struct Target: Equatable {
        let database: ObjectIdentifier
        let study: URL
        let series: URL
        let uid: String
        let report: String?

        /// No attached report means a new, unsaved document. Unsupported
        /// formats must never be mistaken for a blank report.
        func snapshot() -> Snapshot? {
            guard let report else { return .blank }
            guard report.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: report)
            guard url.pathExtension.lowercased() == "rtf",
                  let info = try? url.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .volumeIsLocalKey,
                    .isUserImmutableKey, .isSystemImmutableKey, .isWritableKey, .fileSizeKey,
                    .contentModificationDateKey, .fileResourceIdentifierKey]),
                  info.isRegularFile == true, info.volumeIsLocal == true,
                  info.isSymbolicLink != true, info.isAliasFile != true, info.isWritable == true,
                  info.isUserImmutable != true, info.isSystemImmutable != true,
                  let changed = info.contentModificationDate, let id = info.fileResourceIdentifier,
                  let size = info.fileSize, (6...8_388_608).contains(size),
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: size + 1), data.count == size,
                  data.starts(with: "{\\rtf".utf8) else { return nil }
            return .rtf(data, changed, id)
        }

        /// Whether `url` leads to the saved report, by its path or by a link.
        func isReport(_ url: URL) -> Bool {
            guard let report else { return false }
            let saved = URL(fileURLWithPath: report).resolvingSymlinksInPath(), chosen = url.resolvingSymlinksInPath()
            func identifier(_ file: URL) -> (any NSObjectProtocol)? {
                (try? file.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
            }
            return saved.path == chosen.path || identifier(saved)?.isEqual(identifier(chosen)) == true
        }
    }

    enum Snapshot: Equatable {
        case blank
        case rtf(Data, Date, any NSCopying & NSSecureCoding & NSObjectProtocol)

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            switch (lhs, rhs) {
            case (.blank, .blank): true
            case let (.rtf(a, x, u), .rtf(b, y, v)): x == y && u.isEqual(v) && a == b
            default: false
            }
        }

        func document() -> NSAttributedString? {
            switch self {
            case .blank: NSAttributedString(string: "")
            case .rtf(let data, _, _): NSAttributedString(rtf: data, documentAttributes: nil)
            }
        }
    }

    private struct Offer {
        let revision: UUID
        let operation: UUID
        let text: String
        let validate: @MainActor () -> Bool
        let completion: @MainActor (Bool?) -> Void
    }

    private static var editors: [URL: StudyReportDraftEditor] = [:]

    static func present(target: Target, revision: UUID, operation: UUID, text: String,
                        validate: @escaping @MainActor () -> Bool,
                        completion: @escaping @MainActor (Bool?) -> Void) -> Bool {
        guard validate(), let snapshot = target.snapshot() else { return false }
        let editor: StudyReportDraftEditor
        if let open = editors[target.study] {
            guard open.target == target, open.source == snapshot,
                  open.window?.attachedSheet == nil, open.offer == nil,
                  !open.consumed.contains(operation) else { return false }
            editor = open
        } else {
            guard let original = snapshot.document() else { return false }
            editor = StudyReportDraftEditor(target: target, source: snapshot, original: original)
            editors[target.study] = editor
        }
        let proposal = Offer(revision: revision, operation: operation, text: text,
                             validate: validate, completion: completion)
        editor.offer = proposal
        editor.status.stringValue = ""
        editor.preview.string = text
        editor.refresh()
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
        return true
    }

    private let target: Target
    private let source: Snapshot
    private let editor = NSTextView()
    private let preview = NSTextView()
    private let history = UndoManager()
    private let append = NSButton()
    private let cursor = NSButton()
    private let cancel = NSButton()
    private let undo = NSButton()
    private let save = NSButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var saved: NSAttributedString
    private var before: NSAttributedString
    private var selection: NSRange?
    private var consumed: Set<UUID> = []
    private var offer: Offer?
    private var closing = false
    /// The copy left for the next launch, by an end of the session that was then called off.
    private var kept: URL?
    private var applying = false

    private init(target: Target, source: Snapshot, original: NSAttributedString) {
        self.target = target
        self.source = source
        before = original
        saved = original
        let panel = NSWindow(contentRect: .init(x: 0, y: 0, width: 900, height: 550),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
        super.init(window: panel)
        panel.identifier = .init("IsiXReportDraft")
        panel.title = "IsiX · " + NSLocalizedString("RTF report draft", comment: "")
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 800, height: 385)
        configure(panel)
        editor.textStorage?.setAttributedString(original)
        editor.delegate = self
        saved = NSAttributedString(attributedString: editor.attributedString())
        panel.center()
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ panel: NSWindow) {
        guard let root = panel.contentView else { return }
        let study = NSTextField(labelWithString: NSLocalizedString("Study", comment: "") + " · UID " + target.uid)
        study.isSelectable = true
        let notice = NSTextField(wrappingLabelWithString:
            NSLocalizedString("Only this draft changes. The saved report stays untouched.", comment: ""))
        let editPane = pane(editor, id: "text", title: NSLocalizedString("RTF report draft", comment: ""), editable: true)
        let suggestion = pane(preview, id: "preview", title: NSLocalizedString("Proposed text", comment: ""), editable: false)
        let columns = NSStackView(views: [editPane, suggestion])
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 14
        button(append, "append", NSLocalizedString("Append text", comment: ""), #selector(insert(_:)))
        button(cursor, "cursor", NSLocalizedString("Insert at cursor", comment: ""), #selector(insert(_:)))
        button(cancel, "cancel", NSLocalizedString("Cancel insertion", comment: ""), #selector(decline))
        button(undo, "undo", NSLocalizedString("Undo", comment: ""), #selector(undoInsertion))
        button(save, "save", NSLocalizedString("Save a copy…", comment: ""), #selector(exportCopy))
        let actions = NSStackView(views: [append, cursor, cancel, NSView(), undo, save])
        actions.orientation = .horizontal
        let stack = NSStackView(views: [study, notice, columns, status, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            editPane.heightAnchor.constraint(equalTo: columns.heightAnchor),
            suggestion.heightAnchor.constraint(equalTo: columns.heightAnchor),
            columns.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 18)
        ])
        for view in [study, notice, columns, status, actions] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func pane(_ view: NSTextView, id: String, title: String, editable: Bool) -> NSStackView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        view.identifier = .init("host.report." + id)
        view.setAccessibilityLabel(title)
        view.isEditable = editable
        view.isSelectable = true
        view.isRichText = editable
        view.allowsUndo = editable
        if editable {
            // RTF usually targets white paper. Keep the document's original
            // colors in text storage, even when the surrounding UI is dark.
            scroll.appearance = NSAppearance(named: .aqua)
            scroll.backgroundColor = .white
            view.appearance = scroll.appearance
            view.drawsBackground = true
            view.backgroundColor = .white
            view.textColor = .black
            view.insertionPointColor = .black
        }
        view.importsGraphics = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.font = .systemFont(ofSize: 14)
        view.autoresizingMask = [.width]
        view.textContainerInset = .init(width: 8, height: 8)
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        let column = NSStackView(views: [NSTextField(labelWithString: title), scroll])
        column.orientation = .vertical
        column.alignment = .leading
        scroll.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    private func button(_ button: NSButton, _ id: String, _ title: String, _ action: Selector) {
        button.identifier = .init("host.report." + id)
        button.bezelStyle = .rounded
        button.title = title
        button.target = self
        button.action = action
    }

    func undoManager(for view: NSTextView) -> UndoManager? { view === editor ? history : nil }
    func textDidChange(_ notification: Notification) { refresh() }
    func textViewDidChangeSelection(_ notification: Notification) { refresh() }

    private func refresh() {
        guard !applying else { return }
        if offer != nil {
            before = NSAttributedString(attributedString: editor.attributedString())
            let selected = editor.selectedRange()
            selection = selected.length == 0 && Range(selected, in: before.string) != nil ? selected : nil
        }
        append.isEnabled = offer != nil && editor.isEditable && !editor.hasMarkedText()
        cursor.isEnabled = append.isEnabled && selection != nil
        cancel.isEnabled = offer != nil
        undo.isEnabled = history.canUndo
        save.isEnabled = !editor.string.isEmpty
    }

    @objc private func insert(_ sender: NSButton) {
        guard !applying, let pending = offer else { return }
        applying = true
        defer { applying = false; refresh() }
        guard pending.validate(), window?.isVisible == true, window?.attachedSheet == nil,
              Self.editors[target.study] === self, offer?.operation == pending.operation,
              offer?.revision == pending.revision,
              target.snapshot() == source, editor.isEditable, !editor.hasMarkedText(),
              preview.string == pending.text, before.isEqual(to: editor.attributedString()),
              sender === append || (sender === cursor && selection == editor.selectedRange()),
              consumed.insert(pending.operation).inserted else {
            finish(false)
            return
        }
        let range = sender === append ? NSRange(location: before.length, length: 0) : editor.selectedRange()
        let text = (range.location > 0 ? "\n\n" : "") + pending.text + (range.location < before.length ? "\n\n" : "")
        let expected = (before.string as NSString).replacingCharacters(in: range, with: text)
        editor.breakUndoCoalescing()
        editor.insertText(text, replacementRange: range)
        editor.breakUndoCoalescing()
        finish(editor.string == expected)
    }

    private func finish(_ inserted: Bool?) {
        guard let current = offer else { return }
        offer = nil
        preview.string = ""
        if inserted == false {
            status.stringValue = NSLocalizedString("Insertion declined. Check the study and reopen the preview.", comment: "")
        }
        refresh()
        current.completion(inserted)
    }

    @objc private func decline() { finish(nil) }

    @objc private func undoInsertion() {
        if history.canUndo { history.undo() }
        refresh()
    }

    @objc private func exportCopy() {
        guard let window, window.attachedSheet == nil, !editor.string.isEmpty else { return }
        let snapshot = NSAttributedString(attributedString: editor.attributedString())
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.rtf]
        dialog.nameFieldStringValue = "Report.rtf"
        dialog.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self, let url = dialog.url else { return }
            self.writeCopy(snapshot, to: url)
        }
    }

    /// The save panel asked about a file that is there, which the copy replaces.
    /// The saved report of the study is the one that no copy may replace.
    private func writeCopy(_ snapshot: NSAttributedString, to url: URL) {
        do {
            guard snapshot.isEqual(to: editor.attributedString()) else { throw CocoaError(.fileWriteUnknown) }
            guard !target.isReport(url) else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString(
                    "This file is the saved report of the study, which stays untouched. Choose another name or folder.",
                    comment: "Refused destination of a copy of an RTF report draft")])
            }
            try Self.rtf(snapshot).write(to: url, options: .atomic)
            status.stringValue = ""
            saved = snapshot
            forgetKeptDraft()
        } catch {
            status.stringValue = NSLocalizedString("The report could not be saved.", comment: "") + " " + error.localizedDescription
        }
    }

    private static func rtf(_ text: NSAttributedString) throws -> Data {
        guard let data = text.rtf(from: .init(location: 0, length: text.length), documentAttributes: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    // MARK: Quitting

    var hasUnsavedDraft: Bool { !closing && !editor.attributedString().isEqual(to: saved) }

    /// Only the user says where a copy goes, and the saved report is not touched.
    func saveDraft() -> Bool { false }

    var draftProblem: String { "UID " + target.uid }

    func keepDraftForNextLaunch() {
        do {
            kept = try KeptReportDrafts.process.keep(Self.rtf(editor.attributedString()), studyUID: target.uid, replacing: kept)
        } catch {
            NSLog("******** the session ends and an RTF report draft could not be kept: %@", error.localizedDescription)
        }
    }

    func forgetKeptDraft() {
        if let kept { KeptReportDrafts.process.remove(kept) }
        kept = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedDraft else { return true }
        guard sender.attachedSheet == nil else { return false }
        let prompt = NSAlert()
        prompt.messageText = NSLocalizedString("Discard changes to the report draft?", comment: "")
        prompt.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        prompt.addButton(withTitle: NSLocalizedString("Discard", comment: ""))
        prompt.beginSheetModal(for: sender) { [weak self] choice in
            guard let self, choice == .alertSecondButtonReturn else { return }
            self.closing = true
            self.forgetKeptDraft()
            self.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        Self.editors[target.study] = nil
        finish(nil)
    }
}
