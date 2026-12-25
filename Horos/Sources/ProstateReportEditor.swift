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
import IsiXROI
import PDFKit
import UniformTypeIdentifiers

extension ViewerController {
    @MainActor @objc(openProstateReport:)
    func openProstateReport(_ sender: NSMenuItem) {
        ProstateReportEditor.open(self, selected: sender.representedObject as? ROI)
    }
}

private extension ProstateReport.Field {
    var title: String {
        switch self {
        case .indication: NSLocalizedString("Indication", comment: "")
        case .technique: NSLocalizedString("Technique", comment: "")
        case .comparison: NSLocalizedString("Comparison", comment: "")
        case .prostateSize: NSLocalizedString("Prostate size", comment: "")
        case .psaDensity: NSLocalizedString("PSA density", comment: "")
        case .quality: NSLocalizedString("Quality", comment: "")
        case .hemorrhage: NSLocalizedString("Hemorrhage", comment: "")
        case .peripheralZone: NSLocalizedString("Peripheral zone", comment: "")
        case .transitionZone: NSLocalizedString("Transition zone", comment: "")
        case .extensionAssessment: NSLocalizedString("Extraprostatic extension", comment: "")
        case .bundles: NSLocalizedString("Neurovascular bundles", comment: "")
        case .vesicles: NSLocalizedString("Seminal vesicles", comment: "")
        case .nodes: NSLocalizedString("Lymph nodes", comment: "")
        case .otherOrgans: NSLocalizedString("Other pelvic organs", comment: "")
        case .impression: NSLocalizedString("Impression", comment: "")
        case .location: NSLocalizedString("Sector", comment: "")
        case .size: NSLocalizedString("Size", comment: "")
        case .margin: NSLocalizedString("Prostate margin", comment: "")
        case .t2: "T2"
        case .diffusion: "DWI / ADC"
        case .contrast: "DCE"
        }
    }
}

/// The PDF presented to the author is also the byte sequence exported after
/// review. Every change to its source invalidates the pending export.
@MainActor final class ProstateReportEditor: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    typealias Draft = ProstateReport
    /// By the file of the draft: two databases can have the same study.
    private static var editors = [URL: ProstateReportEditor]()
    private var target: ProstateReportStudy
    private var report: Draft
    private var saved: Draft
    /// The copy left when a session ended: this run's, called off, or an
    /// earlier one, whose draft was opened again.
    private var kept: URL?
    /// The draft the database got after the copy that is open here was made.
    private var later: Draft?
    private var section: Int?
    private var available = [ProstateReportStudy.Candidate]()
    private var pending: (report: Draft, aspects: ProstateReportStudy.PixelAspects, data: Data)?
    private let sections = NSPopUpButton()
    private let category = NSPopUpButton()
    private let sources = NSPopUpButton()
    private let images = NSPopUpButton()
    private let form = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let preview = PDFView()
    private let export = NSButton()
    private let removeLesion = NSButton()
    private var inputs = [Draft.Field: NSTextField]()

    static func open(_ viewer: ViewerController, selected: ROI?) {
        do {
            let target = try ProstateReportStudy(viewer)
            guard editors[target.file] == nil else { return show(target, Draft(studyKey: target.key), selected: selected) }
            offer(target.kept()[...], of: target, over: viewer, selected: selected) { [weak viewer] in
                if let viewer { openSaved(target, over: viewer, selected: selected) }
            }
        } catch {
            tell(error, over: viewer)
        }
    }

    /// Opens the draft that the database has for the study.
    private static func openSaved(_ target: ProstateReportStudy, over viewer: ViewerController, selected: ROI?) {
        do {
            let empty = Draft(studyKey: target.key)
            switch try target.open() {
            case .draft(let draft): show(target, draft, selected: selected)
            case .otherIdentity(let saved): ask(about: saved, of: target, over: viewer, selected: selected)
            case .uncertain:
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("The saved draft of this study could not be identified.",
                                                      comment: "PI-RADS report: more than one draft may be of the study")
                alert.informativeText = String(format: NSLocalizedString("More than one saved draft or patient matches. The drafts were kept in the folder “%@” of the database, and this one starts empty.",
                                                                         comment: "PI-RADS report: the name of the folder of the drafts"),
                                               target.file.deletingLastPathComponent().lastPathComponent)
                guard let window = viewer.window else { return }
                alert.beginSheetModal(for: window) { _ in show(target, empty, selected: selected) }
            }
        } catch {
            tell(error, over: viewer)
        }
    }

    /// The viewer over which the copies of a study were offered as its images opened.
    private static let offered = NSMapTable<NSString, ViewerController>.strongToWeakObjects()

    /// At launch: the copies left when the session ended are offered each time
    /// their study opens, over the first of its viewers. The command asks too.
    static func offerKeptDraftsAsStudiesOpen() {
        guard !KeptReportDrafts.process.all(type: ProstateReportStudy.keptType).isEmpty else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(imagesOpened(_:)),
                                               name: .OsirixViewerControllerDidLoadImages, object: nil)
    }

    @objc private static func imagesOpened(_ notification: Notification) {
        guard let viewer = notification.object as? ViewerController, let window = viewer.window,
              window.isVisible, window.attachedSheet == nil,
              let target = try? ProstateReportStudy(viewer), editors[target.file] == nil else { return }
        // Another series of the study, or another of its viewers.
        if let first = offered.object(forKey: target.key as NSString), first.window?.isVisible == true, first.currentStudy() === target.study { return }
        let copies = target.kept()
        guard !copies.isEmpty else { return }
        offered.setObject(viewer, forKey: target.key as NSString)
        offer(copies[...], of: target, over: viewer, selected: nil) {}
    }

    /// Asks about each of the copies left when the session ended, until one is
    /// opened; `declined` runs when none is. One that is neither saved nor
    /// deleted is offered again.
    private static func offer(_ copies: ArraySlice<ProstateReportStudy.Saved>, of target: ProstateReportStudy, over viewer: ViewerController,
                              selected: ROI?, declined: @escaping @MainActor () -> Void) {
        guard let copy = copies.first, let window = viewer.window else { return declined() }
        let isOfThisPatient = target.isOfThisPatient(copy)
        let date = (try? copy.file.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("A report draft was not saved when the session ended", comment: "RTF draft kept while the Mac shut down or logged out")
        alert.informativeText = [
            "PI-RADS 2.1",
            isOfThisPatient ? target.patient : String(format: NSLocalizedString("Draft saved for: %@\nThe study is now of: %@",
                                                                                comment: "PI-RADS report: the patient recorded in the draft, then that of the study"),
                                                       copy.patient ?? "", target.patient),
            date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "",
            NSLocalizedString("A copy was kept. It is offered each time the study is opened, until you save the draft or delete the copy.",
                              comment: "PI-RADS draft kept while the Mac shut down or logged out")
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        let open = alert.addButton(withTitle: NSLocalizedString("Open", comment: ""))
        // Return does not open a draft made for another identity of the patient.
        if !isOfThisPatient { open.keyEquivalent = "" }
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Not Now", comment: "")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak viewer] response in
            guard let viewer else { return }
            if response == .alertFirstButtonReturn {
                do { try openKept(copy, of: target, selected: selected) } catch { tell(error, over: viewer) }
                return
            }
            if response == .alertSecondButtonReturn { KeptReportDrafts.process.remove(copy.file) }
            offer(copies.dropFirst(), of: target, over: viewer, selected: selected, declined: declined)
        }
    }

    /// Opens a copy as changes to what the database has, which closing the
    /// window or quitting saves. The copy stays until then. A draft that the
    /// database got after it is kept in its place.
    private static func openKept(_ copy: ProstateReportStudy.Saved, of target: ProstateReportStudy, selected: ROI?) throws {
        var saved = Draft(studyKey: target.key)
        if case .draft(let draft) = try target.open() { saved = draft }
        let draft = target.draft(ofKept: copy), isNew = editors[target.file] == nil
        show(target, draft, saved: saved, kept: copy.file, selected: selected)
        if isNew, saved != draft, target.isSaved(after: copy) { editors[target.file]?.later = saved }
    }

    /// Opens the draft in the editor of the study, or brings forward the one that is open.
    /// `saved` is what the database has when the draft is a copy, `kept`, of another.
    private static func show(_ target: ProstateReportStudy, _ draft: Draft, saved: Draft? = nil, kept: URL? = nil, selected: ROI?) {
        let editor: ProstateReportEditor
        if let existing = editors[target.file] {
            editor = existing
            editor.target = target
        } else {
            editor = ProstateReportEditor(target, draft: draft, saved: saved ?? draft, kept: kept)
            editors[target.file] = editor
        }
        editor.refresh(selected: selected)
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
    }

    private static func tell(_ error: Error, over viewer: ViewerController) {
        let alert = NSAlert()
        alert.messageText = "PI-RADS 2.1"
        alert.informativeText = message(for: error)
        if let window = viewer.window { alert.beginSheetModal(for: window, completionHandler: nil) }
    }

    /// The identity of the patient changed since the draft was saved, or the
    /// draft does not say whose it is: it is resumed only if the reader says so.
    private static func ask(about saved: ProstateReportStudy.Saved, of target: ProstateReportStudy,
                            over viewer: ViewerController, selected: ROI?) {
        let unknown = NSLocalizedString("Unknown", comment: "")
        func named(_ patient: String?) -> String { patient.flatMap { $0.isEmpty ? nil : $0 } ?? unknown }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Resume the draft saved for this study under another patient identity?",
                                              comment: "PI-RADS report")
        alert.informativeText = String(format: NSLocalizedString("Draft saved for: %@\nThe study is now of: %@",
                                                                 comment: "PI-RADS report: the patient recorded in the draft, then that of the study"),
                                       named(saved.patient), named(target.patient))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Resume Draft", comment: "PI-RADS report: button"))
        alert.addButton(withTitle: NSLocalizedString("Start Empty", comment: "PI-RADS report: button, a new report without the saved draft"))
        guard let window = viewer.window else { return }
        alert.beginSheetModal(for: window) { [weak viewer] response in
            switch response {
            case .alertSecondButtonReturn:
                do { show(target, try target.resume(saved), selected: selected) }
                catch { if let viewer { tell(error, over: viewer) } }
            case .alertThirdButtonReturn: show(target, Draft(studyKey: target.key), selected: selected)
            default: break
            }
        }
    }

    private init(_ target: ProstateReportStudy, draft: Draft, saved: Draft, kept: URL?) {
        self.target = target
        report = draft
        self.saved = saved
        self.kept = kept
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1024, height: 690),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "PI-RADS 2.1 · " + (target.study.name ?? target.study.studyInstanceUID ?? "")
        panel.minSize = NSSize(width: 840, height: 590)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        sections.target = self
        sections.action = #selector(changeSection)
        category.addItems(withTitles: ["—", "1", "2", "3", "4", "5"])
        category.target = self
        category.action = #selector(changeCategory)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 6
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = form
        form.translatesAutoresizingMaskIntoConstraints = false
        form.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        form.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        form.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        func button(_ title: String, _ action: Selector, _ button: NSButton = NSButton()) -> NSButton {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            return button
        }
        let entry = NSStackView(views: [sections, button(NSLocalizedString("New lesion", comment: ""), #selector(add)),
                                       button(NSLocalizedString("Delete lesion", comment: ""), #selector(deleteLesion), removeLesion)])
        let score = NSStackView(views: [NSTextField(labelWithString: "PI-RADS"), category, NSView()])
        let left = NSStackView(views: [entry, score, scroll])
        left.orientation = .vertical
        left.alignment = .leading
        left.widthAnchor.constraint(equalToConstant: 472).isActive = true
        scroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        preview.autoScales = true
        let panels = NSStackView(views: [left, preview])
        panels.alignment = .height
        panels.spacing = 14
        let buttons = NSStackView(views: [button(NSLocalizedString("Save draft", comment: ""), #selector(save)),
                                          NSView(), button(NSLocalizedString("Review PDF", comment: ""), #selector(review)),
                                          button(NSLocalizedString("Export reviewed PDF…", comment: ""), #selector(exportPDF), export)])
        status.preferredMaxLayoutWidth = 770
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let stack = NSStackView(views: [panels, status, buttons])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let root = panel.contentView {
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
                stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
                panels.widthAnchor.constraint(equalTo: stack.widthAnchor),
                buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
            ])
        }
        export.isEnabled = false
        display()
        panel.isDocumentEdited = hasUnsavedDraft
        if !report.lesions.isEmpty { review() }
    }

    required init?(coder: NSCoder) { nil }

    private static func message(for error: Error) -> String {
        switch error as? Draft.Review {
        case .study: return NSLocalizedString("The study changed. Reopen this draft from the original study.", comment: "")
        case .duplicate: return NSLocalizedString("Link a different ROI. Each mark can belong to only one lesion.", comment: "")
        case .missing, .edited, .invalid:
            return NSLocalizedString("Review the linked ROIs. Update edited marks and unlink missing ones.", comment: "")
        default: return error.localizedDescription
        }
    }

    private func performChecked(_ action: () throws -> Void) {
        do { try action() }
        catch {
            invalidatePreview()
            status.stringValue = Self.message(for: error)
        }
    }

    private func invalidatePreview() {
        pending = nil
        export.isEnabled = false
        preview.document = nil
        status.stringValue = ""
        window?.isDocumentEdited = saved != report
    }

    private func display() {
        sections.removeAllItems()
        sections.addItem(withTitle: NSLocalizedString("Study", comment: ""))
        for index in report.lesions.indices { sections.addItem(withTitle: lesionTitle(index)) }
        sections.selectItem(at: section.map { $0 + 1 } ?? 0)
        removeLesion.isEnabled = section != nil
        for view in form.arrangedSubviews { form.removeArrangedSubview(view); view.removeFromSuperview() }
        inputs.removeAll()
        let findings = section.map { report.lesions[$0].findings } ?? report.findings
        category.selectItem(at: findings.category ?? 0)
        for field in section == nil ? Draft.Field.study : Draft.Field.lesion {
            let title = NSTextField(labelWithString: field.title)
            title.toolTip = field.title
            title.lineBreakMode = .byTruncatingTail
            title.widthAnchor.constraint(equalToConstant: 170).isActive = true
            let input = NSTextField(string: findings.fields[field] ?? "")
            input.identifier = NSUserInterfaceItemIdentifier(field.rawValue)
            input.setAccessibilityLabel(field.title)
            input.delegate = self
            input.cell?.isScrollable = true
            input.widthAnchor.constraint(equalToConstant: 264).isActive = true
            inputs[field] = input
            form.addArrangedSubview(NSStackView(views: [title, input]))
        }
        if let section {
            images.removeAllItems()
            for (index, image) in report.lesions[section].images.enumerated() {
                images.addItem(withTitle: "\(index + 1) · " + image.caption)
            }
            for (label, popup, text, action) in [
                ("ROI", sources, NSLocalizedString("Link or update ROI", comment: ""), #selector(attach)),
                (NSLocalizedString("Images", comment: ""), images, NSLocalizedString("Unlink", comment: ""), #selector(unlink))
            ] {
                form.addArrangedSubview(NSTextField(labelWithString: label))
                popup.cell?.lineBreakMode = .byTruncatingTail
                form.addArrangedSubview(popup)
                if popup.constraints.isEmpty { popup.widthAnchor.constraint(equalToConstant: 440).isActive = true }
                let button = NSButton(title: text, target: self, action: action)
                button.isEnabled = popup === sources || popup.numberOfItems > 0
                let row = NSStackView(views: [button])
                if popup === sources {
                    row.addArrangedSubview(NSButton(title: NSLocalizedString("Refresh", comment: ""), target: self, action: #selector(reload)))
                }
                form.addArrangedSubview(row)
            }
        }
        form.scroll(.zero)
    }

    private func lesionTitle(_ index: Int) -> String { NSLocalizedString("Lesion", comment: "") + " \(index + 1)" }

    private func refresh(selected: ROI?) {
        let last = available.indices.contains(sources.indexOfSelectedItem) ? available[sources.indexOfSelectedItem].source : nil
        available = target.candidates()
        sources.removeAllItems()
        for (index, item) in available.enumerated() { sources.addItem(withTitle: "\(index + 1) · " + item.caption) }
        if let index = available.firstIndex(where: { selected != nil ? $0.roi === selected : $0.source == last }) {
            sources.selectItem(at: index)
        }
    }

    @objc private func reload() { refresh(selected: nil) }

    private func readInputs() {
        let fields = inputs.mapValues(\.stringValue).filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var findings = Draft.Findings()
        findings.fields = fields
        findings.category = category.indexOfSelectedItem > 0 ? category.indexOfSelectedItem : nil
        if let section { report.lesions[section].findings = findings }
        else { report.findings = findings }
        if pending?.report != report { invalidatePreview() }
    }

    func controlTextDidChange(_ obj: Notification) { readInputs() }
    @objc private func changeCategory() { readInputs() }

    @objc private func changeSection() {
        readInputs()
        let index = sections.indexOfSelectedItem
        section = index > 0 ? index - 1 : nil
        display()
    }

    @objc private func add() {
        readInputs()
        section = report.lesions.count
        report.lesions.append(.init())
        invalidatePreview()
        display()
    }

    @objc private func deleteLesion() {
        guard let section else { return }
        report.lesions.remove(at: section)
        self.section = nil
        invalidatePreview()
        display()
    }

    @objc private func attach() {
        readInputs()
        performChecked {
            guard let section, available.indices.contains(sources.indexOfSelectedItem) else {
                status.stringValue = NSLocalizedString("No ROI selected", comment: "")
                return
            }
            let image = try target.illustration(available[sources.indexOfSelectedItem])
            var candidate = report
            var links = candidate.lesions[section].images
            if let index = links.firstIndex(where: { $0.source == image.source }) { links[index] = image }
            else { links.append(image) }
            candidate.lesions[section].images = links
            try candidate.validate(for: target.key)
            report = candidate
            invalidatePreview()
            display()
        }
    }

    @objc private func unlink() {
        guard let section, report.lesions[section].images.indices.contains(images.indexOfSelectedItem) else { return }
        report.lesions[section].images.remove(at: images.indexOfSelectedItem)
        invalidatePreview()
        display()
    }

    @objc private func save() {
        readInputs()
        performChecked {
            try target.write(report)
            if let later { _ = try target.keep(later, replacing: nil) }
            later = nil
            saved = report
            forgetKeptDraft()
            window?.isDocumentEdited = false
            status.stringValue = NSLocalizedString("Draft saved.", comment: "")
        }
    }

    @objc private func review() {
        readInputs()
        invalidatePreview()
        performChecked {
            let aspects = try target.verify(report)
            let bytes = try makePDF(aspects: aspects)
            guard let pdf = PDFDocument(data: bytes) else { throw Draft.Review.invalid }
            preview.document = pdf
            pending = (report, aspects, bytes)
            export.isEnabled = true
        }
    }

    @objc private func exportPDF() {
        guard let window, pending != nil else { return }
        performChecked { try verifyPreview() }
        guard let pending else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "PI-RADS.pdf"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.performChecked {
                try self.verifyPreview()
                guard self.pending?.data == pending.data else { throw Draft.Review.edited }
                try pending.data.write(to: url, options: .atomic)
            }
        }
    }

    private func verifyPreview() throws {
        guard let pending, pending.report == report, try target.verify(report) == pending.aspects else {
            throw Draft.Review.edited
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !hasUnsavedDraft || saveDraft() { return true }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Discard changes to the report draft?", comment: "")
        alert.informativeText = status.stringValue
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Discard", comment: ""))
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            self.forgetKeptDraft()
            self.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        // Edited back to what the database has.
        if !hasUnsavedDraft { forgetKeptDraft() }
        Self.editors.removeValue(forKey: target.file)
    }
}

/// Quitting saves the draft, as closing the window does.
extension ProstateReportEditor: DraftEditor {
    var hasUnsavedDraft: Bool { report != saved }

    func saveDraft() -> Bool {
        save()
        return saved == report
    }

    var draftProblem: String { status.stringValue }

    /// What could not be written in the database is offered when the study is opened again.
    func keepDraftForNextLaunch() {
        do {
            kept = try target.keep(report, replacing: kept)
        } catch {
            NSLog("******** the session ends and a prostate report draft could not be kept: %@", error.localizedDescription)
        }
    }

    func forgetKeptDraft() {
        if let kept { KeptReportDrafts.process.remove(kept) }
        kept = nil
    }
}

private extension ProstateReportEditor {
    func makePDF(aspects: ProstateReportStudy.PixelAspects) throws -> Data {
        let text = NSMutableAttributedString()
        func line(_ value: String, heading: Bool = false) {
            let font = heading ? NSFont.boldSystemFont(ofSize: 14) : NSFont.systemFont(ofSize: 11)
            text.append(NSAttributedString(string: value + "\n", attributes: [.font: font]))
        }
        func fields(_ parts: [Draft.Field], of findings: Draft.Findings) {
            for part in parts {
                if let value = findings.fields[part], !value.isEmpty { line(part.title + "  " + value) }
            }
        }
        line("PI-RADS 2.1", heading: true)
        let person = [target.study.name, target.study.patientID].compactMap { $0 }.filter { !$0.isEmpty }
        if !person.isEmpty { line(person.joined(separator: " · ")) }
        if let uid = target.study.studyInstanceUID { line(NSLocalizedString("Study", comment: "") + "  " + uid) }
        line("")
        fields(Draft.Field.study.filter { $0 != .impression }, of: report.findings)
        for (index, lesion) in report.lesions.enumerated() {
            line("")
            line(lesionTitle(index), heading: true)
            fields(Draft.Field.lesion, of: lesion.findings)
            if let category = lesion.findings.category { line("PI-RADS  \(category)") }
            for image in lesion.images {
                guard let aspect = aspects[image.source], let bitmap = NSBitmapImageRep(data: image.image) else {
                    throw Draft.Review.invalid
                }
                // RTFD serializes the bitmap's own resolution. Resizing only
                // its NSImage wrapper loses the physical aspect on readback.
                bitmap.size = ReportImagePlacement.displaySize(pixelWidth: Double(bitmap.pixelsWide) * aspect,
                                                               pixelHeight: Double(bitmap.pixelsHigh),
                                                               box: CGSize(width: 184, height: 144))
                let crop = NSImage(size: bitmap.size)
                crop.addRepresentation(bitmap)
                let attachment = NSTextAttachment()
                attachment.image = crop
                line(lesionTitle(index) + " · " + image.caption)
                text.append(NSAttributedString(attachment: attachment))
                line("")
            }
        }
        line("")
        fields([.impression], of: report.findings)
        if let category = report.findings.category { line("PI-RADS  \(category)", heading: true) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("document.rtfd")
        let pdf = folder.appendingPathComponent("review.pdf")
        guard let wrapper = text.rtfdFileWrapper(from: NSRange(location: 0, length: text.length),
                                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        else { throw Draft.Review.invalid }
        try wrapper.write(to: source, options: .atomic, originalContentsURL: nil)
        try RichTextReportPDF.convert(reportPath: source.path, toPDFAtPath: pdf.path)
        return try Data(contentsOf: pdf)
    }
}
