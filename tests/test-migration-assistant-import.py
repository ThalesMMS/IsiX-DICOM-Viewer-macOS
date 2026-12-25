#!/usr/bin/env python3
"""The "Yes" of the first launch's migration assistant is the guided import.

It handed the image folder of the former application to the import of dropped
files: every file of it came in, those of deleted studies too, and the albums,
comments and states did not, though the database that says so lies beside the
folder. The answer was stored as accepted before anything was imported.

O2HMigrationAssistant.swift is compiled as it is, on stand-ins of the guided
import (LegacyStudiesImport) and of the browser, preferences in memory and a
home folder of the test's own with "OsiriX Data" in its Documents:

- "Yes" gives the image folder to the guided import, to be copied whole should
  there be no database beside it, and only after the assistant's window closed:
  it is modal, and the dialog of the import opens then;
- the answer is stored as accepted once that import began. Cancelled there, it
  is "Ask me later", also when an earlier answer was another, and the offer is
  made again at the next launch;
- "No" and "Ask me later" are stored as they were, and import nothing.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import os
import subprocess
import tempfile

from isix_modules import module_flags

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

MAIN = r'''
import AppKit
import IsiXPreferences

public final class BrowserController: NSObject { @MainActor var window: NSWindow? }
struct PreferencesSource: Sendable {
    static let process = PreferencesSource()
    let preferences: any PreferenceStore = MemoryPreferences()
}
extension PreferenceStore { func synchronize() {} }
@MainActor enum LaunchEnd { static func keeps(_ name: String, _ show: @escaping @MainActor @Sendable () -> Void) -> Bool { false } }
extension NSWindowController { func loadWindowReadingCatalog() -> Bool { true } }

@MainActor final class LegacyStudiesImport {
    static let shared = LegacyStudiesImport()
    var requests: [(folder: String, copyingWholeFolder: Bool, windowWasOpen: Bool, answer: Int?)] = []
    var begins = true
    func importImagesFolder(_ folder: String, into browser: BrowserController, copyingWholeFolder: Bool = false,
                            started: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        requests.append((folder, copyingWholeFolder, assistantWindow?.isVisible ?? false, answer()))
        started(begins)
    }
}
var assistantWindow: NSWindow?
var failures = 0
@MainActor func check(_ condition: Bool, _ what: String) {
    print("\(condition ? "ok  " : "FAIL") \(what)")
    if !condition { failures += 1 }
}
@MainActor func answer() -> Int? { PreferencesSource.process.preferences[DatabasePreferences.o2hMigrationUserAction].flatMap { $0.isNumber ? $0.intValue : nil } }
let denied = 1, postponed = 2, accepted = 3

@MainActor func answered(_ action: (O2HMigrationAssistant) -> Void, stored: Int?) -> Int? {
    let preferences = PreferencesSource.process.preferences
    preferences.set(stored.map { .integer($0) }, for: DatabasePreferences.o2hMigrationUserAction)
    let browser = BrowserController()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let assistant = O2HMigrationAssistant(window: window)
    assistant.browserController = browser
    // As the assistant does when it shows itself: its window gives this back as it closes.
    _ = Unmanaged.passRetained(assistant)
    let closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in
        MainActor.assumeIsolated { assistant.windowWillClose(nil) }
    }
    window.orderFront(nil)
    assistantWindow = window
    LegacyStudiesImport.shared.requests = []
    action(assistant)
    check(!window.isVisible, "the assistant closed")
    check(LegacyStudiesImport.shared.requests.isEmpty, "nothing is asked while its window is still modal")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    NotificationCenter.default.removeObserver(closing)
    withExtendedLifetime(browser) {}
    return answer()
}

_ = NSApplication.shared
let images = CommandLine.arguments[1]
let yes: (O2HMigrationAssistant) -> Void = { $0.doMigrationFromOsiriX(nil) }
check(O2HMigrationAssistant.isOsiriXInstalled(), "the folder of the former application is found")
for stored in [nil, postponed, denied] {
    LegacyStudiesImport.shared.begins = true
    check(answered(yes, stored: stored) == accepted, "Yes, and the import began: accepted (before: \(stored.map(String.init) ?? "none"))")
    let requests = LegacyStudiesImport.shared.requests
    check(requests.count == 1 && URL(fileURLWithPath: requests[0].folder).resolvingSymlinksInPath().path == images, "the guided import got the image folder")
    check(requests.first?.copyingWholeFolder == true, "copied whole without a database beside it")
    check(requests.first?.windowWasOpen == false && requests.first?.answer == postponed, "after the window closed, the answer not yet accepted")
    LegacyStudiesImport.shared.begins = false
    check(answered(yes, stored: stored) == postponed, "Yes, and Cancel in the import: asked again at the next launch")
}
check(answered({ $0.doNotMigrateFromOsiriX(nil) }, stored: nil) == denied && LegacyStudiesImport.shared.requests.isEmpty, "No")
check(answered({ $0.askMeLaterToMigrateFromOsiriX(nil) }, stored: nil) == postponed && LegacyStudiesImport.shared.requests.isEmpty, "Ask me later")
check(answered({ $0.window?.close() }, stored: nil) == postponed && LegacyStudiesImport.shared.requests.isEmpty, "the window closed without an answer")
exit(failures == 0 ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-migration-assistant-') as directory:
    work = Path(directory).resolve()
    (work / 'main.swift').write_text(MAIN)
    images = work / 'home/Documents/OsiriX Data/DATABASE.noindex'
    images.mkdir(parents=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Horos', *module_flags('IsiXPreferences', work / 'modules'),
                    str(SOURCES / 'O2HMigrationAssistant.swift'), str(SOURCES / 'MainActorCallbacks.swift'), str(work / 'main.swift'),
                    '-o', str(work / 'probe')], check=True)
    subprocess.run([str(work / 'probe'), str(images)], check=True, timeout=120, env={**os.environ, 'CFFIXED_USER_HOME': str(work / 'home')})
print('PASS: the migration assistant hands the folder to the guided import, and its answer counts once that began')
