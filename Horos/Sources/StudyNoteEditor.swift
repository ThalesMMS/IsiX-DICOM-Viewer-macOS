//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import CoreData
import IsiXPreferences

// The note of a study: free text kept in the `note` attribute of the Study
// entity (model 2.6), edited in a window of its own. The «Note» item of the 2D
// viewer's toolbar and Note… in the 2D Viewer menu open it for the viewer's
// study. One editor per study: asking again brings the open one forward.

/// Reads and writes the note of a study, by key, so that it works on any
/// managed object of the Study entity.
@objc(HorosStudyNote)
public final class StudyNote: NSObject {

    @objc public static let key = "note"

    /// What is stored for `text`: nil for a note with nothing but white space
    /// in it, the text as typed otherwise.
    @objc(storedValueForText:)
    public class func storedValue(for text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// The note of `study`, or "" when it has none.
    @objc(textOfStudy:)
    public class func text(of study: NSManagedObject) -> String {
        return study.value(forKey: key) as? String ?? ""
    }

    /// Sets the note of `study` to what is stored for `text`; answers whether
    /// that changed it.
    @objc(setText:ofStudy:)
    @discardableResult
    public class func setText(_ text: String?, of study: NSManagedObject) -> Bool {
        let value = storedValue(for: text)
        if value == (study.value(forKey: key) as? String) { return false }
        study.setValue(value, forKey: key)
        return true
    }

    /// The note on one line, for a column of the database browser.
    @objc(singleLineTextOfNote:)
    public class func singleLineText(of note: String?) -> String? {
        guard let note = storedValue(for: note) else { return nil }
        return note.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

@objc(HorosStudyNoteEditor)
public final class StudyNoteEditor: NSWindowController, NSWindowDelegate {

    /// Tells the editors apart: a study, in the database it is of.
    private struct Key: Hashable {
        let database: ObjectIdentifier?
        let study: [String]
    }

    /// The open editors.
    private static var editors: [Key: StudyNoteEditor] = [:]

    /// Quitting from the application menu closes every window, which saves the
    /// notes; a quit that does not (from the Dock, at log out) saves them here.
    private static let terminationObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            // NSApplication posts it on the main thread.
            MainActor.assumeIsolated {
                quits = true
                for editor in Array(editors.values) { editor.window?.close() }
            }
        }

    /// Whether the application quits: no window can be opened again.
    private static var quits = false

    private let processGraph: ProcessGraph
    private let key: Key
    private let noted: NotedStudy
    /// The database of the study, which the editor keeps open to save into;
    /// nil when it takes no note.
    private let database: DicomDatabase?
    private let readOnly: Bool
    private let textView: NSTextView
    /// The note the editor opened with: one left as it was is not written, so
    /// that it does not undo what was written elsewhere meanwhile.
    private var openedText: String
    /// Whether nothing is left to save as the window closes: the note was
    /// saved, or cancelled.
    private var settled = false

    /// Opens the editor of `study`, or brings forward the one already open.
    @objc(showEditorForStudy:)
    @discardableResult
    public class func showEditor(for study: DicomStudy) -> StudyNoteEditor {
        showEditor(for: study, processGraph: ProcessGraph.process)
    }

    /// Opens the editor of `study` over `processGraph` (a viewer's), or brings
    /// forward the one already open.
    @discardableResult
    class func showEditor(for study: DicomStudy, processGraph: ProcessGraph) -> StudyNoteEditor {
        if let open = editors[key(of: study)] {
            open.showWindow(nil)
            return open
        }
        _ = terminationObserver
        let editor = StudyNoteEditor(study: study, processGraph: processGraph)
        editors[editor.key] = editor
        editor.showWindow(nil)
        return editor
    }

    private static func key(of study: DicomStudy) -> Key {
        Key(database: study.managedObjectContext.flatMap { DicomDatabase(for: $0) }.map(ObjectIdentifier.init), study: NotedStudy(study).identity)
    }

    private init(study: DicomStudy, processGraph: ProcessGraph) {
        self.processGraph = processGraph
        self.key = StudyNoteEditor.key(of: study)
        self.noted = NotedStudy(study)
        self.openedText = StudyNote.text(of: study)
        let database = study.managedObjectContext.flatMap { DicomDatabase(for: $0) }
        self.readOnly = database?.isReadOnly ?? true
        self.database = readOnly ? nil : database

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 300, height: 200)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 280))
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.string = openedText
        textView.isEditable = !readOnly
        textView.setAccessibilityLabel(NSLocalizedString("Study note", comment: "the text of the note editor of a study"))
        scrollView.documentView = textView
        self.textView = textView

        let cancel = NSButton(title: NSLocalizedString("Cancel", comment: ""), target: nil, action: #selector(StudyNoteEditor.cancelNote(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: NSLocalizedString("Save", comment: ""), target: nil, action: #selector(StudyNoteEditor.saveNote(_:)))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        save.isEnabled = !readOnly
        for button in [cancel, save] { button.translatesAutoresizingMaskIntoConstraints = false }

        let content = NSView()
        content.addSubview(scrollView)
        content.addSubview(cancel)
        content.addSubview(save)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            save.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 12),
            save.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            save.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            cancel.centerYAnchor.constraint(equalTo: save.centerYAnchor),
            cancel.trailingAnchor.constraint(equalTo: save.leadingAnchor, constant: -8),
        ])
        window.contentView = content

        super.init(window: window)

        cancel.target = self
        save.target = self
        window.delegate = self
        window.title = StudyNoteEditor.title(for: study, readOnly: readOnly, preferences: processGraph.preferences)
        window.setFrameAutosaveName("HorosStudyNoteEditor")
        window.initialFirstResponder = textView
        if !window.setFrameUsingName("HorosStudyNoteEditor") { window.center() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static func title(for study: DicomStudy, readOnly: Bool, preferences: UserDefaults) -> String {
        let name = preferences[DatabasePreferences.hidesPatientName] ? nil : study.name
        let parts = [name, study.studyName].compactMap { $0 }.filter { !$0.isEmpty }
        var title = parts.isEmpty ? NSLocalizedString("Note", comment: "the note of a study") :
            String(format: NSLocalizedString("Note: %@", comment: "title of the note editor of a study"), parts.joined(separator: " - "))
        if readOnly { title += " " + NSLocalizedString("(read-only)", comment: "") }
        return title
    }

    // MARK: - Actions

    @objc(saveNote:)
    func saveNote(_ sender: Any?) {
        guard commit() else { return }
        settled = true
        window?.close()
    }

    @objc(cancelNote:)
    func cancelNote(_ sender: Any?) {
        settled = true
        window?.close()
    }

    /// The window closes once the note is saved; one that could not be keeps
    /// it open, with the text in it.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        settled = commit()
        return settled
    }

    public func windowWillClose(_ notification: Notification) {
        // Closed without being asked, as when the application quits.
        if !settled { commit() }
        StudyNoteEditor.editors[key] = nil
    }

    /// Stores the text in the study and saves its database, on the main thread,
    /// in the context the database has now; answers whether that is done. When
    /// it fails the text is logged and the user is told, rather than the note
    /// being lost without a word.
    @discardableResult
    private func commit() -> Bool {
        guard !readOnly else { return true }
        textView.window?.makeFirstResponder(nil) // ends an input still being composed
        let text = textView.string
        guard StudyNote.storedValue(for: text) != StudyNote.storedValue(for: openedText) else { return true }
        guard let reason = write(text) else { return true }
        failed(reason, text)
        textView.window?.makeFirstResponder(textView)
        return false
    }

    /// Writes `text` in the database; answers why it could not.
    private func write(_ text: String) -> String? {
        let unknown = NSLocalizedString("unknown error", comment: "")
        guard let database, let context = database.managedObjectContext else { return unknown }
        var target: DicomStudy?, former = "", reason: String?
        do {
            try HorosObjCException.perform {
                do { target = try self.noted.study(in: context) } catch {
                    reason = error.localizedDescription
                    return
                }
                guard let study = target else {
                    reason = NSLocalizedString("The study is no longer in the database.", comment: "")
                    return
                }
                former = StudyNote.text(of: study)
                guard StudyNote.setText(text, of: study) else { return }
                if let remote = database as? RemoteDicomDatabase {
                    let value = StudyNote.storedValue(for: text)
                    if Self.quits {
                        remote.object(study, setValue: value, forKey: StudyNote.key)
                    } else {
                        // The window closes before the server answers.
                        remote.object(study, setValue: value, forKey: StudyNote.key) { self.reopen(text, reason: $0) }
                    }
                } else {
                    var saveError: NSError?
                    if !database.save(&saveError) || saveError != nil { reason = saveError?.localizedDescription ?? unknown }
                }
            }
        } catch {
            reason = error.localizedDescription
        }
        // A note that was not saved does not stay in the study as if it were:
        // the next Save would find nothing to write.
        if reason != nil, let target { StudyNote.setText(former, of: target) }
        BrowserStudyAnnotations(processGraph: processGraph).reloadStudies()
        return reason
    }

    /// The server did not take `text`, after the window closed: the window opens
    /// again with it, and the reason. One opened for the study meanwhile is the
    /// one shown, with what was typed in it since.
    private func reopen(_ text: String, reason: String) {
        let editor = StudyNoteEditor.editors[key] ?? self
        if editor.textView.string == editor.openedText { editor.textView.string = text }
        // The note is again what it was: the next Save has the text to write.
        if let context = database?.managedObjectContext, let study = try? noted.study(in: context) { editor.openedText = StudyNote.text(of: study) }
        editor.settled = false
        StudyNoteEditor.editors[key] = editor
        editor.showWindow(nil)
        editor.failed(reason, text)
        editor.window?.makeFirstResponder(editor.textView)
    }

    private func failed(_ reason: String, _ text: String) {
        NSLog("Study note: the note could not be saved (%@): %@", reason, text)
        HorosAlertPanel.run(title: NSLocalizedString("Note", comment: "the note of a study"),
                            message: String(format: NSLocalizedString("The note could not be saved: %@", comment: ""), reason),
                            defaultButton: nil, alternateButton: nil, otherButton: nil)
    }
}

/// Which study a note is of. The object of the study does not outlive the
/// context it came from, and a database changes contexts: when it is shown
/// again, when its index is rebuilt and, a shared one, at each update, whose
/// index is a new file where not even the object identifier is of use.
@MainActor private struct NotedStudy {
    private let studyInstanceUID: String?
    private let patientUID: String?
    private let row: NSManagedObjectID

    init(_ study: DicomStudy) {
        studyInstanceUID = study.studyInstanceUID
        patientUID = study.patientUID
        row = study.objectID
    }

    /// The same for the same study in every context of its database.
    var identity: [String] {
        guard let studyInstanceUID, !studyInstanceUID.isEmpty else { return [row.uriRepresentation().absoluteString] }
        return [studyInstanceUID, patientUID ?? ""]
    }

    /// The study in `context`; nil when it is no longer there. A database can
    /// keep two studies of one UID, of different patients, and the note goes
    /// to no other patient.
    func study(in context: NSManagedObjectContext) throws -> DicomStudy? {
        let request = NSFetchRequest<DicomStudy>(entityName: "Study")
        request.predicate = studyInstanceUID.map { NSPredicate(format: "studyInstanceUID == %@", $0) } ?? NSPredicate(format: "studyInstanceUID == nil")
        let found = try context.fetch(request)
        if let same = found.first(where: { $0.objectID == row }) { return same }
        guard let studyInstanceUID, !studyInstanceUID.isEmpty else { return nil }
        return found.first { $0.patientUID == patientUID }
    }
}

public extension ViewerController {

    /// Opens the note editor of the study shown in this viewer.
    @objc(showStudyNoteEditor:)
    func showStudyNoteEditor(_ sender: Any?) {
        guard let study = self.currentStudy() else { return }
        StudyNoteEditor.showEditor(for: study, processGraph: sessionGraph.processGraph)
    }
}
