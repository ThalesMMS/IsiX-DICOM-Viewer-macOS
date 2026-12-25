#!/usr/bin/env python3
"""Verify the unmounted-database-volume wait: which volume is watched, and that the alert survives."""
from pathlib import Path
import subprocess,tempfile
root=Path(__file__).resolve().parents[1]
import sys
sys.path.insert(0,str(Path(__file__).resolve().parent))
import sources
# AppController is Swift; the volume wait is ApplicationLifecycle's (ApplicationLifecycle.swift).
app=sources.class_text('AppController')
# NSPanel (N2) is Swift; the assertions read its Swift spelling.
panel=sources.source_text('NSPanel+N2')
code=[line for line in panel.splitlines() if not line.lstrip().startswith('//')]
assert not any('NSGetAlertPanel(' in line for line in code), 'the alert is built with NSGetAlertPanel again'
assert not any('autorelease' in line or 'release()' in line for line in code), 'the alert window is released again'
assert any('ModalAlertPanel.panel(' in line for line in code), 'the panel no longer comes from the Swift helper'
# The volume being waited for must survive a nil resolved path. Which volume is
# watched is DatabaseVolume.documentsVolume (IsiXStorage, its cases run by
# DatabaseVolumeTests); the launch hands it the folder the user chose and shows
# the panel of DatabaseVolumeWait.
start=app.index('    private static func waitForDatabaseVolumes(')
guard=app[start:app.index('DatabaseVolumeWait(volume:',start)]
for statement in ['DatabaseVolume.documentsVolume(resolved: dataBasePath','chosenFolder: preferences[DatabasePreferences.databaseLocationURL]',
                  '!FileManager.default.fileExists(atPath: volume)']:
    assert statement in guard, f'missing in the volume guard: {statement}'
wait=app[app.index('@MainActor struct DatabaseVolumeWait {'):]
assert 'NSPanel.alert(withTitle:' in wait[:wait.index('DatabaseVolume.step(')], 'the volume wait no longer shows the alert panel'
# A modal session returns at once when there is no event: the wait pauses between two looks.
waiting=wait[wait.index('case .wait:'):wait.index('NSApp.endModalSession(session)')]
assert 'Thread.sleep(forTimeInterval:' in waiting and 'continue' not in waiting, 'the volume wait turns without a pause, a whole core for up to ten minutes'
# In the App Store edition the access to a folder chosen in an earlier session is
# given back by a bookmark, which leads nowhere until its volume is mounted: once
# the wait ends, and before the folder of the database is looked for again.
waits=app[start:app.index('func prepareProcess()',start)]
restore='SandboxFileAccess.restore(onVolumeJustMounted: volume)'
first,second=[waits.index('.run()',waits.index('DatabaseVolumeWait(volume: volume',at)) for at in (0,waits.index('// Some databases keep their data on another volume'))]
assert waits.count(restore)==2, 'a wait for a volume no longer gives back the access to what is on it'
assert first<waits.index(restore)<waits.index('dataBasePath = DicomDatabase.baseDirPath(forMode:',first), 'the folder of the database is looked for before the access to it is given back'
assert second<waits.rindex(restore), 'the access to the data folder is given back before the wait for its volume'
# One that is still not given back is said, with what to do, and nothing of the database is touched.
hold=sources.source_text('DatabaseHold')
kept=hold[hold.index('if SandboxFileAccess.isKept(folder) {'):hold.index('switch DatabaseUseLock.take(inFolder: folder)')]
assert kept.index('isRefused = true')<kept.index('DatabaseNotice.notOpened(')<kept.index('choose its folder again')<kept.index('return'), 'a database the App Sandbox keeps is opened, or its refusal does not say what to do'
volume=(root/'Modules/IsiXStorage/Sources/DatabaseVolume.swift').read_text()
documents=volume[volume.index('public static func documentsVolume('):volume.index('public static func dataVolume(')]
for statement in ['if let resolved, !resolved.hasPrefix("/Volumes/") { return nil }','locationMode == 1 ? chosenFolder : nil',
                  '(resolved ?? "").isEmpty ? configured : resolved']:
    assert statement in documents, f'missing in the volume guard: {statement}'
assert 'components.count >= 3' in volume, 'the volume is no longer the first three path components'
source=r'''
import AppKit
// The code under test is the main actor's.
MainActor.assumeIsolated {
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
var window: NSWindow!
autoreleasepool {
    window = ModalAlertPanel.panel(title: "Horos Data", message: "The volume is not available.",
                                   defaultButton: "Quit", alternateButton: "Continue",
                                   icon: nil, endsSheet: false)
}
// The old helper released a window its alert still owned; the alert's dealloc then
// messaged freed memory when the pool drained. Touching it here is that test.
precondition(window.title.isEmpty || !window.title.isEmpty)
precondition(window.contentView != nil)
let buttons = window.contentView!.subviews.compactMap { $0 as? NSButton }
    + (window.contentView!.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSButton })
precondition(buttons.count >= 2, "the alert must carry both buttons, found \(buttons.count)")
let tags = Set(buttons.map(\.tag))
precondition(tags.contains(ModalAlertPanel.defaultButtonResponse), "default button must answer 1")
precondition(tags.contains(ModalAlertPanel.alternateButtonResponse), "alternate button must answer 0")
let titles = Set(buttons.map(\.title))
precondition(titles.contains("Quit") && titles.contains("Continue"))
// A panel with no alternate button is still well formed.
let single = ModalAlertPanel.panel(title: "t", message: "m", defaultButton: "OK",
                                   alternateButton: nil, icon: nil, endsSheet: false)
precondition(single.contentView != nil)
autoreleasepool { }
precondition(window.contentView != nil, "the alert window must outlive the pool it was made in")
// The session shows the window as it is: the whole message, and nothing but the two buttons, in each language.
for language in CommandLine.arguments.dropFirst() {
    let words = NSDictionary(contentsOf: URL(fileURLWithPath: language)) as! [String: String]
    for (key, message) in words where key.hasPrefix("IsiX DICOM Viewer is configured to use the database") {
        let text = String(format: message, "/Volumes/A disk with a long name/Folder of exams" as NSString)
        let quit = words["Quit"]!, goesOn = words["Continue"]!
        let window = ModalAlertPanel.panel(title: "IsiX Data", message: text, defaultButton: quit, alternateButton: goesOn, icon: nil, endsSheet: false)
        var views = [window.contentView!], buttons: [NSButton] = [], shown = ""
        while let view = views.popLast() {
            if view.isHidden { continue }
            views += view.subviews
            var needed = NSSize.zero
            if let button = view as? NSButton {
                buttons.append(button)
                needed = button.intrinsicContentSize
            } else if let field = view as? NSTextField {
                shown += field.stringValue
                needed = field.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.bounds.width, height: 10_000))
            } else if let view = view as? NSTextView {
                shown += view.string
                continue
            } else { continue }
            precondition(needed.width <= view.bounds.width + 1 && needed.height <= view.bounds.height + 1,
                         "\(language): \(view.className) is cut: \(view.bounds.size) for \(needed)")
        }
        precondition(shown.contains(text), "\(language): the message is not whole: \(shown)")
        precondition(Set(buttons.map(\.title)) == [quit, goesOn] && buttons.count == 2, "\(language): the alert shows \(buttons.map(\.title))")
        precondition(window.frame.height <= 800, "\(language): the alert is \(window.frame.height) points high")
        for button in buttons { precondition(button.target != nil && button.tag == (button.title == quit ? 1 : 0), "\(language): a button does not answer") }
    }
}
print("PASS: the alert window survives its autorelease pool, both buttons answer 1 and 0, and the volume guard reads the configured path")
}
'''
catalogs=sorted((root/'Horos/Resources').glob('*.lproj/Localizable.strings'))
assert len(catalogs)==12, 'the languages of the application are not 12'
assert 'defaultButton: NSLocalizedString("Quit"' in wait and 'alternateButton: NSLocalizedString("Continue"' in wait, 'the buttons of the volume wait are not translated'
with tempfile.TemporaryDirectory(prefix='horos-volume-wait-') as tmp:
    p=Path(tmp);(p/'main.swift').write_text(source)
    subprocess.run(['xcrun','swiftc',str(root/'Horos/Sources/ModalAlertPanel.swift'),str(root/'Horos/Sources/IdentityToken.swift'),str(p/'main.swift'),'-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test'),*map(str,catalogs)],check=True)
