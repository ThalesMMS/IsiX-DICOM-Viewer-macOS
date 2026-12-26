#!/usr/bin/env python3
"""The questions that take the password of a ZIP file say what it protects from.

A password encrypts with AES-256, for whose archives the recipient needs a
program that has it, or with the old cipher of the format, which public tools
open without the password. ZIPEncryptionChoice is compiled as it is and put in
sheets laid out as those of the nibs, with memory preferences: it says which
of the two it is, is remembered between the sheets, leaves the password field
and the buttons whole and where they were, and gives the keyboard to the
password. The question after a protected drag to the Finder, taken from
DatabaseFilePromiseWriter.swift, has it too, and the export of the drag encrypts
as it says. Nothing is put on the screen.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from isix_modules import module_flags  # noqa: E402

sources = root / 'Horos/Sources'
for name in ('MailExport', 'BurnerWindowController'):
    text = (sources / f'{name}.swift').read_text()
    shown = text.find('ZIPEncryptionChoice.show(in: ')
    assert 0 < shown < text.find('runModal(for: ', shown), f'{name} asks for the password without the choice'
export = (sources / 'DICOMFolderExport.swift').read_text()
assert 'strongEncryption: strongEncryption, hidingNames: true' in export, 'the export does not encrypt as chosen, or shows the names'
assert 'strongEncryption: job.strongEncryption' in (sources / 'BurnerWindowController.swift').read_text(), 'the burn does not encrypt as chosen'

drag = (sources / 'DatabaseFilePromiseWriter.swift').read_text()
question = drag[drag.index('@MainActor private final class DragPasswordAlert'):].replace('private ', '')

driver = r'''
import AppKit
import IsiXPreferences
import IsiXDatabase

@MainActor final class ExportModel: NSObject {
    @objc dynamic var passwordForExportEncryption = ""
}

struct PreferencesSource {
    static let process = PreferencesSource()
    let preferences = MemoryPreferences()
}
func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); exit(1) } }
@MainActor func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
    view.subviews.flatMap { ($0 as? View).map { [$0] } ?? views(type, in: $0) }
}

/// A sheet as the nibs have it: a label, a field and two buttons.
@MainActor func sheet(_ width: CGFloat, _ height: CGFloat) -> (NSWindow, NSSecureTextField, NSButton) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: true)
    let field = NSSecureTextField(frame: NSRect(x: 116, y: height - 50, width: width - 140, height: 22))
    let ok = NSButton(title: "OK", target: nil, action: nil)
    ok.frame = NSRect(x: width - 110, y: 7, width: 97, height: 32)
    for view in [NSTextField(labelWithString: "Password:"), field, ok] {
        view.autoresizingMask = [.maxXMargin, .minYMargin]
        window.contentView!.addSubview(view)
    }
    return (window, field, ok)
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    let preferences = PreferencesSource.process.preferences
    for (width, height) in [(554.0, 127.0), (373.0, 100.0)] {
        preferences.set(false, for: ApplicationPreferences.strongZIPEncryption)
        let (window, field, ok) = sheet(width, height)
        let places = [field, ok].map { $0.convert($0.bounds, to: nil) }
        ZIPEncryptionChoice.show(in: window)
        ZIPEncryptionChoice.show(in: window)
        let choices = views(ZIPEncryptionChoice.self, in: window.contentView!)
        check(choices.count == 1, "one choice in a sheet shown twice")
        let choice = choices[0], whole = window.contentView!
        check(whole.frame.width == width && whole.frame.height == height + choice.frame.height, "the sheet grows by the choice")
        check([field, ok].map { $0.convert($0.bounds, to: nil) } == places, "the password and the buttons stay where they were")
        check(window.initialFirstResponder === field, "the keyboard goes to the password")
        let box = choice.subviews.compactMap { $0 as? NSButton }[0], note = choice.subviews.compactMap { $0 as? NSTextField }[0]
        for strong in [false, true] {
            if (box.state == .on) != strong { box.performClick(nil) }
            check(preferences[ApplicationPreferences.strongZIPEncryption] == strong, "the choice is remembered")
            check(note.stringValue.contains(strong ? "AES-256" : "only against casual reading"), "what the choice means: \(note.stringValue)")
            check(note.sizeThatFits(NSSize(width: note.frame.width, height: .greatestFiniteMagnitude)).height <= note.frame.height, "the note is whole")
            check(!note.frame.intersects(box.frame) && choice.bounds.contains(note.frame) && choice.bounds.contains(box.frame), "nothing overlaps")
        }
        // Made in another sheet, and read when this one opens again.
        preferences.set(false, for: ApplicationPreferences.strongZIPEncryption)
        ZIPEncryptionChoice.show(in: window)
        check(box.state == .off && note.stringValue.contains("only against casual reading"), "the last choice of any sheet")
    }

    // The options of the export to a folder, over the former accessory.
    let former = NSView(frame: NSRect(x: 0, y: 0, width: 433, height: 224))
    let model = ExportModel()
    let password = NSSecureTextField(frame: NSRect(x: 133, y: 14, width: 237, height: 19))
    password.bind(.value, to: model, withKeyPath: "passwordForExportEncryption")
    former.addSubview(password)
    let reveal = PasswordRevealButton()
    reveal.field = password
    reveal.awakeFromNib()
    former.addSubview(reveal)
    let options = ExportFolderOptions(legacyView: former)
    let choice = views(ZIPEncryptionChoice.self, in: options)[0]
    let split = views(NSButton.self, in: options).first { $0.title == "One ZIP file per patient" }!
    check(choice.frame.maxY <= split.frame.minY && split.frame.maxY <= former.frame.minY &&
          [choice, split, former].allSatisfy { options.bounds.contains($0.frame) }, "ZIP controls fit below the password")
    for view in options.subviews where view !== choice && view !== former && view !== split {
        check(view.frame.minY >= former.frame.maxY, "nothing covers the former controls")
    }
    let aes = views(NSButton.self, in: choice)[0], explanation = views(NSTextField.self, in: choice)[0]
    check(!aes.isEnabled && !split.isEnabled && options.packaging == .folders, "there is no choice without a ZIP file")
    preferences.set(true, for: ApplicationPreferences.encryptsExport)
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
    check(split.isEnabled && options.oneZIPPerPatient && options.packaging == .zip, "one ZIP per patient by default")
    split.performClick(nil)
    check(!options.oneZIPPerPatient && options.packaging == .zip, "combine the selection without changing protection")
    check(ExportFolderOptions(legacyView: NSView(frame: former.frame)).oneZIPPerPatient, "the next export defaults to separate archives")
    // Choose can be clicked while a one-character password is still in the
    // field editor and the bound value has not been updated.
    let window = NSWindow(contentRect: options.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = options
    check(window.makeFirstResponder(password), "edit the ZIP password")
    let editor = password.currentEditor() as! NSTextView
    editor.insertText("a", replacementRange: NSRange(location: 0, length: 0))
    check(model.passwordForExportEncryption.isEmpty, "the test must exercise a pending edit")
    check(options.packaging == .protectedZIP(password: "a", strongEncryption: false), "use the pending edit")
    check(!options.oneZIPPerPatient, "typing a password keeps the grouping")
    window.makeFirstResponder(nil)
    check(options.packaging == .protectedZIP(password: "a", strongEncryption: false), "preserve the committed edit")
    model.passwordForExportEncryption = ""
    for strong in [true, false] {
        preferences.set(strong, for: ApplicationPreferences.strongZIPEncryption)
        for show in [false, true] {
            if show { reveal.performClick(nil) }
            let edited = former.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden }!
            check((edited !== password) == show, "the password field follows the eye button")
            for typed in ["", " test ", ""] {
                edited.stringValue = typed
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: edited)
                if typed.isEmpty {
                    check(options.packaging == .zip && !aes.isEnabled && aes.state == .off, "empty password produces a plain ZIP")
                    check(explanation.stringValue.contains("will not be encrypted"), "the user sees the ZIP will be unencrypted")
                } else {
                    check(options.packaging == .protectedZIP(password: typed, strongEncryption: strong), "protect the exact password")
                    check(aes.isEnabled && (aes.state == .on) == strong, "restore the remembered cipher")
                }
            }
            if show { reveal.performClick(nil) }
        }
    }
    password.unbind(.value)
    check(options.packaging == nil, "a missing binding must never authorize an unprotected ZIP")
    // The question after a drag to the Finder.
    for strong in [false, true] {
        preferences.set(strong, for: ApplicationPreferences.strongZIPEncryption)
        let question = DragPasswordAlert(), accessory = question.alert.accessoryView!
        let choice = views(ZIPEncryptionChoice.self, in: accessory)[0], field = views(NSSecureTextField.self, in: accessory)[0]
        let box = choice.subviews.compactMap { $0 as? NSButton }[0], note = choice.subviews.compactMap { $0 as? NSTextField }[0]
        check((box.state == .on) == strong && box.title.contains("AES-256") && note.stringValue.contains(strong ? "AES-256" : "only against casual reading"),
              "the drag says which protection its ZIP file has: \(box.state) \(note.stringValue)")
        check(accessory.bounds.contains(field.frame) && accessory.bounds.contains(choice.frame.insetBy(dx: 20, dy: 0)) && !field.frame.intersects(choice.frame), "the question of the drag overlaps")
        check(question.alert.window.initialFirstResponder === field && question.alert.buttons.count == 3 && !question.alert.buttons[0].isEnabled, "the keyboard goes to the password of the drag")
        field.stringValue = "typed"
        question.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        check(question.alert.buttons[0].isEnabled, "a password typed exports the drag")
    }
    print("PASS: the three sheets, and the question of a drag, say what the password protects from, remember the choice and keep their layout")
}
'''
with tempfile.TemporaryDirectory(prefix='isix-zip-choice-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(driver)
    (work / 'question.swift').write_text('import AppKit\nimport IsiXPreferences\n'
                                         'enum DatabaseDragDecisions { enum Protection { case password(String), unprotected, cancelled } }\n' + question)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(work / 'main.swift'), str(work / 'question.swift'),
                    str(sources / 'ZIPEncryptionChoice.swift'), str(sources / 'ExportFolderOptions.swift'), str(sources / 'PasswordRevealButton.swift'),
                    *module_flags('IsiXPreferences', work / 'modules'), *module_flags('IsiXDatabase', work / 'modules'),
                    '-o', str(work / 'probe')], check=True)
    sys.exit(subprocess.run([str(work / 'probe')]).returncode)
