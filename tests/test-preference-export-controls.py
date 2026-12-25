#!/usr/bin/env python3
"""Exercise the pane actions and the photo handoff without opening a library."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
panes = root / "Preference Panes"
host = root / "Horos/Sources"
keys = (panes / "OSIHotKeysPreferencePane/OSIHotKeysPref.swift").read_text()
sharing = (panes / "OSIWebSharingPreferencePane/OSIWebSharingPreferencePanePref.swift").read_text()
photo = (host / "Photos.swift").read_text()
STAGING = "@MainActor func importShowingFailure(jpeg: Data?, temporaryDirectory: String?) {"
# Every window that sends a picture to Photos stages it the same way.
for window in ("MPRController", "CPRController", "VRController+Export", "SRController+Points"):
    action = (host / (window + ".swift")).read_text().split("func export2iPhoto(", 1)[1].split("\n    }", 1)[0]
    assert "Photos().importShowingFailure(jpeg: " in action and "write(to" not in action, window
errors = (host / "DICOMFolderExport.swift").read_text().split("static func presentError(", 1)[1]
guidance = errors.split("let guidance = ", 1)[1].split("\n", 1)[0]
assert "free space" in guidance and "Files already exported were kept" not in guidance


def body(source, start):
    return source.split(start, 1)[1].split("\n    }", 1)[0]


assert "observeUserChanges()" in body(sharing, "override func willSelect() {")
remove, = [line for line in body(sharing, "func willUnselectOnMainActor() {").splitlines()
           if "NotificationCenter.default.removeObserver" in line]
probe = r"""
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
/// The keyboard layout, for the key N alone: a dead key whose accent is the spacing tilde.
enum KeyboardLayoutKeys {
    static func withoutDeadKeys(_ event: NSEvent) -> String? { event.keyCode == 45 ? "\u{02DC}" : nil }
}
enum HotKeyMap {
    static func plainForm(_ characters: String) -> String { characters == "\u{02DC}" ? "~" : characters }
}
final class HotKeys {
    var recorded: [String] = []
    func setKey(_ value: String) { recorded.append(value) }
    func keyDown(_ theEvent: NSEvent) {
""" + body(keys, "func keyDown(_ theEvent: NSEvent) {") + r"""
    }
}
let keys = HotKeys()
for text in ["Я", "Ώ", "ش", "A\u{0301}", ""] {
    keys.keyDown(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: 0)!)
}
precondition(keys.recorded == ["я", "ώ", "ش", "á"])
// A dead key types nothing: its plain accent is the key.
keys.keyDown(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 45)!)
precondition(keys.recorded.last == "~" && keys.recorded.count == 5)

final class Sharing: NSObject {
    var notices = 0
    @objc func usernameChanged(_ notice: Notification) { notices += 1 }
    func select() {
""" + body(sharing, "func observeUserChanges() {") + r"""
    }
    func leave() {
""" + remove + r"""
    }
}
let sharing = Sharing()
func renamed() { NotificationCenter.default.post(name: .init("WebPortalUsernameChanged"), object: nil) }
sharing.select()
sharing.select()
renamed()
precondition(sharing.notices == 1)
sharing.leave()
renamed()
precondition(sharing.notices == 1)
sharing.select()
renamed()
precondition(sharing.notices == 2)
sharing.leave()

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
struct Database {
    func tempDirPath() -> String? { directory.path }
}
struct Browser {
    var database: Database? = Database()
}
let browserWindowGraph: Browser? = Browser()
enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int {
        fatalError(message)
    }
}
struct Photos {
    static var imports: Set<URL> = []
    func importShowingFailure(jpeg: Data?, temporaryDirectory: String?) {""" + body(photo, STAGING) + r"""
    }
    func importShowingFailure(_ paths: [String]) {
        precondition(paths.count == 1)
        let url = URL(fileURLWithPath: paths[0])
        precondition(url.deletingLastPathComponent().path == directory.path)
        precondition(url.pathExtension == "jpg")
        precondition((try? Data(contentsOf: url)) == Data([1, 2, 3]))
        precondition(Self.imports.insert(url).inserted)
    }
}
func export(_ bitmapData: Data?) {
    Photos().importShowingFailure(jpeg: bitmapData, temporaryDirectory: browserWindowGraph?.database?.tempDirPath())
}
Photos().importShowingFailure(jpeg: Data([1, 2, 3]), temporaryDirectory: "")
precondition(Photos.imports.isEmpty)
export(nil)
export(Data([1, 2, 3]))
export(Data([1, 2, 3]))
precondition(Photos.imports.count == 2)
precondition(Photos.imports.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
"""
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "main.swift"
    path.write_text(probe)
    subprocess.run(["xcrun", "swift", str(path), directory], check=True)
print("Unicode shortcuts, Web Sharing reselection, photo staging and export error guidance passed.")
