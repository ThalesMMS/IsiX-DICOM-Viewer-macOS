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

/// A window whose controller holds text the user wrote. Closing it asks the
/// controller, but quitting closes the windows without asking them: the quit
/// looks for these controllers and settles their drafts first.
@MainActor protocol DraftEditor: AnyObject {
    var window: NSWindow? { get }
    /// Whether the draft has changes that are stored nowhere.
    var hasUnsavedDraft: Bool { get }
    /// Stores the draft where the application keeps it; false when it has no
    /// such place or could not be stored.
    func saveDraft() -> Bool
    /// Why it was not saved, for the question; empty when there is no more to say.
    var draftProblem: String { get }
    /// Nobody can be asked and the application is ending: leaves a copy that
    /// is offered later: that of RTF at the next launch, the PI-RADS one when
    /// its study is opened again.
    func keepDraftForNextLaunch()
    /// The user discarded the draft: a copy left by an earlier end of the
    /// session goes too.
    func forgetKeptDraft()
}

/// What quitting does with the drafts that are open. It runs before the
/// viewers and the database are let go, which a draft may need to be saved.
@MainActor enum UnsavedDrafts {
    /// The editors with a window, on the screen or not.
    static var open: [any DraftEditor] {
        NSApp.windows.compactMap { $0.windowController as? any DraftEditor }
    }

    /// Whether the quit may go on: every draft is saved, or the user discards
    /// those that cannot be. Without `asking` nothing holds the quit, and a
    /// draft that cannot be saved leaves its copy. Nothing is closed here: a
    /// quit refused later finds the editors as they were.
    static func allowQuit(_ editors: [any DraftEditor], asking: Bool, discards: (any DraftEditor) -> Bool) -> Bool {
        for editor in editors where editor.hasUnsavedDraft && !editor.saveDraft() {
            if !asking {
                editor.keepDraftForNextLaunch()
            } else if !discards(editor) {
                return false
            } else {
                editor.forgetKeptDraft()
            }
        }
        return true
    }

    static func allowQuit(asking: Bool) -> Bool {
        allowQuit(open, asking: asking, discards: askToDiscard)
    }

    private static func askToDiscard(_ editor: any DraftEditor) -> Bool {
        editor.window?.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Discard changes to the report draft?", comment: "")
        alert.informativeText = [editor.window?.title ?? "", editor.draftProblem].filter { !$0.isEmpty }.joined(separator: "\n\n")
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Discard", comment: ""))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// The drafts left unsaved when the session ended, in a private folder of the
/// application: those of RTF, offered at launch, and those of other editors, each
/// kind with its extension. They are copies: the report of the study stays as it is.
struct KeptReportDrafts {
    static let process = KeptReportDrafts(folder: URL.applicationSupportDirectory.appendingPathComponent("IsiX/Report Drafts", isDirectory: true))

    let folder: URL

    /// Keeps `draft`, for the study `studyUID`, in place of `previous`, an
    /// earlier copy of the same draft.
    func keep(_ draft: Data, type: String = "rtf", studyUID: String, replacing previous: URL?) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = folder.appendingPathComponent(Self.name(ofStudy: studyUID) + "_" + UUID().uuidString).appendingPathExtension(type)
        try draft.write(to: copy, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        if let previous { remove(previous) }
        return copy
    }

    /// The copies of one kind, the oldest first.
    func all(type: String = "rtf") -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == type }
            .map { (file: $0, date: (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) }
            .sorted { $0.date < $1.date }.map(\.file)
    }

    /// The study `uid` as the names of its copies have it.
    static func name(ofStudy uid: String) -> String {
        String(uid.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }.prefix(64))
    }

    static func studyUID(of copy: URL) -> String {
        copy.lastPathComponent.components(separatedBy: "_")[0]
    }

    func remove(_ copy: URL) {
        try? FileManager.default.removeItem(at: copy)
    }

    /// At launch: offers each RTF copy, to open it in the application of RTF files
    /// or to delete it. One that is not deleted is offered again next time.
    @MainActor func offer() {
        for copy in all() {
            let date = (try? copy.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("A report draft was not saved when the session ended", comment: "RTF draft kept while the Mac shut down or logged out")
            alert.informativeText = [NSLocalizedString("Study", comment: "") + " · UID " + Self.studyUID(of: copy),
                                     date.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "",
                                     NSLocalizedString("A copy was kept, and the report of the study was not changed. The copy is offered at each launch until you delete it.", comment: "RTF draft kept while the Mac shut down or logged out")]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            alert.addButton(withTitle: NSLocalizedString("Open", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Delete", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Not Now", comment: "")).keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if !NSWorkspace.shared.open(copy) { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
            case .alertSecondButtonReturn: remove(copy)
            default: break
            }
        }
    }
}
