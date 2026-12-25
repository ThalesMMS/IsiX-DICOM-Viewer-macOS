#!/usr/bin/env python3
"""Exercise the pane actions against an isolated defaults suite and a deferred file panel.

A cancelled panel and a folder that cannot keep a database (DatabaseLocationCheck,
tested in IsiXStorage) leave the location, its preferences and the open database
as they were. A change that is stored is told to the pane with the location as
it was chosen, not as a launch argument may still name it."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Preference Panes/OSIDatabasePreferencePane/OSIDatabasePreferencePanePref.swift").read_text()
actions = source[source.index("    @IBAction public func setLocation("):source.index("    @IBAction public func resetDate(")]
actions += source[source.index("    @IBAction public func setLocationURL("):source.index("    /// Bound in the xib.", source.index("    @IBAction public func setLocationURL("))]
actions = actions.replace("UserDefaults.standard", "defaults").replace("@IBAction public ", "")
actions = actions.replace("NSOpenPanel()", "panel")
fixture = r"""
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
import Foundation
let domain = "test.location." + UUID().uuidString
let defaults = UserDefaults(suiteName: domain)!
defer { defaults.removePersistentDomain(forName: domain) }
final class NSControl {
    var tag = 0
    func selectedCell() -> NSControl? { self }
    func selectCell(withTag tag: Int) { self.tag = tag }
}
final class Panel {
    enum Response { case OK, cancel }
    var canChooseFiles = true, canChooseDirectories = false
    var url: URL?
    var complete: ((Response) -> Void)?
    func begin(_ then: @escaping (Response) -> Void) { complete = then }
}
let panel = Panel()
enum SandboxFileAccess { static func remember(_ url: URL) -> Bool { true } }
enum ForeignDatabaseChoice { static func confirmedPath(forChosenPath path: String) -> String? { path } }
enum DatabaseFirstUse {
    nonisolated(unsafe) static var refused: [String] = []
    static func canKeepDatabase(inFolder folder: String) -> Bool { !refused.contains(folder) }
}
enum DatabaseLocation { static func isOwnDataDirectoryName(_ name: String) -> Bool { false } }
final class PreferencesWindowController {
    var opened = 0, modeOpened = -1
    func reopenDatabase() {
        opened += 1
        modeOpened = defaults.integer(forKey: "DEFAULT_DATABASELOCATION")
    }
}
let controller = PreferencesWindowController()
/// Documents standing in, for this launch, for a location out of reach.
enum ApplicationPreferencesSetup {
    static func endDocumentsStandIn() { defaults.setVolatileDomain(launch, forName: UserDefaults.argumentDomain) }
}
let launch = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
final class PaneWindow {
    var windowController: Any? = controller
    func makeKeyAndOrderFront(_ sender: Any) {}
}
enum Style { case warning }
func runAlertPanel(_ style: Style, _ title: String, _ description: String, _ button: String) -> Int { 0 }
struct DatabaseLocationSetting: Equatable { var mode: Int, folder: String? }
final class Pane {
    /// What offers to reopen the application is told of each change, and of nothing else.
    var changes: [DatabaseLocationSetting] = [] { didSet { precondition(changes.count == controller.opened) } }
    func locationChanged(to location: DatabaseLocationSetting) { changes.append(location) }
    var paneWindow: PaneWindow? = PaneWindow()
    var locationMatrix: NSControl? = NSControl()
    var locationPathField: Panel? = Panel()
""" + actions + r"""
}
let pane = Pane()
for mode in [0, 1] {
    let path = mode == 0 ? "" : "/tmp/previous"
    defaults.setPersistentDomain(["DEFAULT_DATABASELOCATION": mode, "DEFAULT_DATABASELOCATIONURL": path,
                                  "ICLOUD_DRIVE_SYNC_RISK_USER_IGNORED": true], forName: domain)
    let before = defaults.persistentDomain(forName: domain)! as NSDictionary
    let old = path.isEmpty ? nil : URL(fileURLWithPath: path)
    pane.locationPathField?.url = old
    pane.locationMatrix?.tag = 1
    if mode == 0 { pane.setLocation(pane.locationMatrix) } else { pane.setLocationURL(nil) }
    precondition(panel.complete != nil && controller.opened == 0)
    panel.complete!(.cancel)
    panel.complete = nil
    precondition(controller.opened == 0 && pane.locationMatrix?.tag == mode)
    precondition(pane.locationPathField?.url == old)
    precondition(before.isEqual(to: defaults.persistentDomain(forName: domain)!))
}
panel.url = URL(fileURLWithPath: "/tmp/selected")
pane.setLocationURL(nil)
panel.complete!(.OK)
precondition(controller.opened == 1 && pane.changes == [DatabaseLocationSetting(mode: 1, folder: "/tmp/selected")])
precondition(defaults.string(forKey: "DEFAULT_DATABASELOCATIONURL") == "/tmp/selected")
// A choice made while Documents stands in for a disk that is not there holds at once.
defaults.setVolatileDomain(launch.merging(["DEFAULT_DATABASELOCATION": 0]) { $1 }, forName: UserDefaults.argumentDomain)
precondition(defaults.integer(forKey: "DEFAULT_DATABASELOCATION") == 0)
pane.setLocationURL(nil)
panel.complete!(.OK)
precondition(controller.opened == 2 && controller.modeOpened == 1)
// A folder that takes no files, chosen in the panel or with the radio button.
let refusedFolder = FileManager.default.temporaryDirectory.path
DatabaseFirstUse.refused = [refusedFolder]
defaults.setVolatileDomain(launch, forName: UserDefaults.argumentDomain)
let kept = defaults.persistentDomain(forName: domain)! as NSDictionary
pane.locationPathField?.url = nil
panel.url = URL(fileURLWithPath: refusedFolder)
pane.setLocationURL(nil)
panel.complete!(.OK)
precondition(controller.opened == 2 && pane.locationPathField?.url == nil)
precondition(kept.isEqual(to: defaults.persistentDomain(forName: domain)!))
defaults.setPersistentDomain(["DEFAULT_DATABASELOCATION": 0, "DEFAULT_DATABASELOCATIONURL": refusedFolder], forName: domain)
pane.locationMatrix?.tag = 1
pane.setLocation(pane.locationMatrix)
precondition(controller.opened == 2 && pane.locationMatrix?.tag == 0 && defaults.integer(forKey: "DEFAULT_DATABASELOCATION") == 0)
DatabaseFirstUse.refused = []
pane.locationMatrix?.tag = 1
pane.setLocation(pane.locationMatrix)
precondition(controller.opened == 3 && defaults.integer(forKey: "DEFAULT_DATABASELOCATION") == 1)
precondition(pane.changes.last == DatabaseLocationSetting(mode: 1, folder: refusedFolder))
pane.locationMatrix?.tag = 0
pane.setLocation(pane.locationMatrix)
precondition(pane.changes.count == 4 && pane.changes.last == DatabaseLocationSetting(mode: 0, folder: nil))
print("PASS: both cancellations leave the database and its preferences unchanged, a confirmed change reopens once, also while Documents stands in, and a folder that takes no files changes nothing")
"""
with tempfile.TemporaryDirectory(prefix="database-pane-") as folder:
    probe = Path(folder) / "main.swift"
    probe.write_text(fixture)
    subprocess.run(["xcrun", "swift", str(probe)], check=True, timeout=60)
