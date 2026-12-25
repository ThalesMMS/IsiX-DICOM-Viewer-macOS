#!/usr/bin/env python3
"""Quitting does not lose what was written in a report editor.

Closing the window of a report editor saves its draft or asks, but quitting
closes the windows without asking them, once the viewers and the database are
gone. UnsavedDrafts settles the drafts before that, and is run here on editors
of the test - clean, changed and saved, changed and not saved - with and
without someone to ask, and on the real editor of RTF drafts, whose copies go
to a folder of the test. No window is shown and no alert is run.

The copy the user saves from that editor is written here too: to a new file,
over an earlier copy, over the saved report of the study, by its path and by
links to it, and to a folder that cannot be written.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
sources = root / 'Horos/Sources'


def replaced(text, *pairs):
    for old, new in pairs:
        assert text.count(old) == 1, f'{old!r} is there {text.count(old)} times'
        text = text.replace(old, new)
    return text


agreement = (sources / 'BrowserQuitAgreement.swift').read_text()
allows = agreement[agreement.index('func allowsQuit('):agreement.index('func closeViewersAndDetachDatabase()')]
assert allows.count('return true') == 1 and allows.rstrip().endswith('return UnsavedDrafts.allowQuit(asking: asking)\n    }'), \
    'a quit is agreed to without the drafts, the last to be asked about'
report = (sources / 'ProstateReportEditor.swift').read_text()
conformance = report[report.index('extension ProstateReportEditor: DraftEditor {'):]
conformance = conformance[:conformance.index('\n}\n')]
assert 'var hasUnsavedDraft: Bool { report != saved }' in conformance and 'save()\n        return saved == report' in conformance, \
    'quitting does not save the PI-RADS draft as closing its window does'
assert 'KeptReportDrafts.process.offer()' in (sources / 'ApplicationLifecycle.swift').read_text(), 'no launch offers the copies'

driver = r'''
import AppKit

func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); exit(1) } }

@MainActor final class Draft: DraftEditor {
    let window: NSWindow? = nil, draftProblem = ""
    var hasUnsavedDraft: Bool
    let canBeSaved: Bool
    var saves = 0, copies = 0, forgotten = 0
    init(changed: Bool, canBeSaved: Bool) { hasUnsavedDraft = changed; self.canBeSaved = canBeSaved }
    func saveDraft() -> Bool {
        saves += 1
        if canBeSaved { hasUnsavedDraft = false }
        return canBeSaved
    }
    func keepDraftForNextLaunch() { copies += 1 }
    func forgetKeptDraft() { forgotten += 1 }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    // changed, can be saved, asking, discards: whether the quit goes on, the questions, the saves and the copies.
    let cases: [(Bool, Bool, Bool, Bool, Bool, Int, Int, Int)] = [
        (false, false, true, false, true, 0, 0, 0), (false, false, false, false, true, 0, 0, 0),
        (true, true, true, false, true, 0, 1, 0), (true, true, false, false, true, 0, 1, 0),
        (true, false, true, false, false, 1, 1, 0), (true, false, true, true, true, 1, 1, 0),
        (true, false, false, false, true, 0, 1, 1),
    ]
    for (changed, canBeSaved, asking, discards, goesOn, questions, saves, copies) in cases {
        let draft = Draft(changed: changed, canBeSaved: canBeSaved)
        var asked = 0
        let answer = UnsavedDrafts.allowQuit([draft], asking: asking) { _ in asked += 1; return discards }
        check(answer == goesOn && asked == questions && draft.saves == saves && draft.copies == copies,
              "changed \(changed), can be saved \(canBeSaved), asking \(asking), discards \(discards): \(answer), \(asked), \(draft.saves), \(draft.copies)")
        check(draft.forgotten == (asked == 1 && discards ? 1 : 0), "an earlier copy goes only when the user discards the draft")
        check(draft.hasUnsavedDraft == (changed && !canBeSaved), "a draft that is not saved stays as it was")
    }
    // A refusal is asked for once: what comes after it is left alone.
    let first = Draft(changed: true, canBeSaved: false), second = Draft(changed: true, canBeSaved: true)
    check(!UnsavedDrafts.allowQuit([first, second], asking: true) { _ in false } && second.saves == 0, "a refused quit goes no further")

    // The editor of RTF drafts, over the saved report of a study.
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let saved = folder.appendingPathComponent("report.rtf")
    let original = NSAttributedString(string: "Synthetic report")
    let bytes = original.rtf(from: NSRange(location: 0, length: original.length), documentAttributes: [:])!
    try! bytes.write(to: saved)
    let target = StudyReportDraftEditor.Target(database: ObjectIdentifier(NSApp), study: folder, series: folder, uid: "1.2.840.1/../x", report: saved.path)
    let source = target.snapshot()!
    let editor = StudyReportDraftEditor(target: target, source: source, original: source.document()!)
    @MainActor func quit(asking: Bool, discards: Bool = false) -> (goesOn: Bool, asked: Int) {
        var asked = 0
        return (UnsavedDrafts.allowQuit(UnsavedDrafts.open, asking: asking) { _ in asked += 1; return discards }, asked)
    }
    check(UnsavedDrafts.open.count == 1 && UnsavedDrafts.open[0] === editor, "the quit finds the editor by its window")
    check(quit(asking: true) == (true, 0) && quit(asking: false) == (true, 0), "an unchanged draft is not asked about")
    check(KeptReportDrafts.process.all().isEmpty, "an unchanged draft leaves no copy")

    editor.editor.insertText(" and what was typed", replacementRange: NSRange(location: original.length, length: 0))
    check(quit(asking: true) == (false, 1) && editor.editor.string.hasSuffix("typed"), "Cancel keeps the quit and the text")
    check(quit(asking: true, discards: true) == (true, 1), "Discard lets the quit go on")
    check(KeptReportDrafts.process.all().isEmpty, "a draft the user was asked about leaves no copy")

    // The end of the session, twice: the second copy takes the place of the first.
    check(quit(asking: false) == (true, 0) && quit(asking: false) == (true, 0), "the end of the session is not held")
    let copies = KeptReportDrafts.process.all()
    check(copies.count == 1 && copies[0].deletingLastPathComponent().lastPathComponent == "Report Drafts", "one copy of the draft: \(copies)")
    let text = NSAttributedString(rtf: try! Data(contentsOf: copies[0]), documentAttributes: nil)?.string
    check(text == "Synthetic report and what was typed", "the copy has the text: \(text ?? "nil")")
    check(KeptReportDrafts.studyUID(of: copies[0]) == "1.2.840.1..x", "the copy says its study")
    let permissions = try! FileManager.default.attributesOfItem(atPath: copies[0].path)[.posixPermissions] as? Int
    check(permissions == 0o600, "the copy is the user's alone")

    // Discarded at a later quit, the copy goes too; the next end of the session leaves another.
    check(quit(asking: true, discards: true) == (true, 1) && KeptReportDrafts.process.all().isEmpty, "a draft discarded leaves its copy")
    check(quit(asking: false) == (true, 0) && KeptReportDrafts.process.all().count == 1, "the end of the session leaves a copy again")

    // The copy the user saves: the panel has asked about a file that is there.
    let shelf = folder.appendingPathComponent("shelf", isDirectory: true), copy = shelf.appendingPathComponent("Report.rtf")
    try! FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: false)
    @MainActor func save(to url: URL) -> String {
        editor.writeCopy(NSAttributedString(attributedString: editor.editor.attributedString()), to: url)
        return editor.status.stringValue
    }
    func written(_ url: URL) -> String? { (try? Data(contentsOf: url)).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil)?.string } }
    let failed = "The report could not be saved. "

    // The saved report of the study is refused, whatever the way to it.
    let link = shelf.appendingPathComponent("link.rtf"), hard = shelf.appendingPathComponent("hard.rtf")
    try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: saved)
    try! FileManager.default.linkItem(at: saved, to: hard)
    for way in [saved, link, hard] {
        let answer = save(to: way)
        check(answer.hasPrefix(failed + "This file is the saved report of the study"), "\(way.lastPathComponent) is refused: \(answer)")
        check(editor.hasUnsavedDraft && (try! Data(contentsOf: saved)) == bytes, "a refused copy changes nothing")
    }

    // A folder that cannot be written: the reason is there, and the draft is still unsaved.
    try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shelf.path)
    let answer = save(to: copy)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shelf.path)
    check(answer.hasPrefix(failed) && answer.contains("permission") && editor.hasUnsavedDraft && written(copy) == nil,
          "a failure says why: \(answer)")

    check(save(to: copy).isEmpty && !editor.hasUnsavedDraft && written(copy) == "Synthetic report and what was typed", "a new file")
    editor.editor.insertText(", twice", replacementRange: NSRange(location: editor.editor.string.utf16.count, length: 0))
    check(editor.hasUnsavedDraft, "the draft changed after the copy")
    check(save(to: copy).isEmpty && !editor.hasUnsavedDraft && written(copy) == "Synthetic report and what was typed, twice",
          "the new text takes the place of the earlier copy: \(written(copy) ?? "nil")")

    // Saved as a copy by the user, it is not asked about.
    check(quit(asking: true) == (true, 0), "a draft saved in a copy is not asked about")
    check(try! Data(contentsOf: saved) == bytes, "the report of the study is as it was")
    check(KeptReportDrafts.process.all().isEmpty, "the copy left for the next launch goes when the user saves one")
    print("PASS: quitting saves the drafts it can, asks about the others and leaves a copy when nobody can answer")
}
'''
with tempfile.TemporaryDirectory(prefix='isix-quit-drafts-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(driver)
    (work / 'UnsavedDrafts.swift').write_text(replaced(
        (sources / 'UnsavedDrafts.swift').read_text(), ('URL.applicationSupportDirectory', 'URL(fileURLWithPath: CommandLine.arguments[1])')))
    (work / 'StudyReportDraftEditor.swift').write_text(replaced(
        (sources / 'StudyReportDraftEditor.swift').read_text(), ('private init(target:', 'init(target:'),
        ('private let editor = NSTextView()', 'let editor = NSTextView()'), ('private let status =', 'let status ='),
        ('private func writeCopy(', 'func writeCopy(')))
    (work / 'files').mkdir()
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'), str(work / 'UnsavedDrafts.swift'),
                    str(work / 'StudyReportDraftEditor.swift'), '-o', str(work / 'probe')], check=True)
    sys.exit(subprocess.run([str(work / 'probe'), str(work / 'files')]).returncode)
